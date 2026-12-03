import SwiftUI
import MetalKit
import UIKit

struct MetalViewportView: UIViewRepresentable {
    @ObservedObject var renderer: MetalRenderer
    @ObservedObject var settings: ViewerSettings
    var onToggleZenMode: () -> Void
    var onPencilAction: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(renderer: renderer, settings: settings, onToggleZenMode: onToggleZenMode, onPencilAction: onPencilAction)
    }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView(frame: .zero, device: renderer.device)
        view.colorPixelFormat = .bgra8Unorm
        view.depthStencilPixelFormat = .depth32Float
        view.sampleCount = settings.effectiveTier.defaultMSAA
        view.preferredFramesPerSecond = settings.effectiveTier.defaultFPS
        view.clearColor = MTLClearColor(red: 0.06, green: 0.06, blue: 0.065, alpha: 1.0)
        view.delegate = renderer
        view.isMultipleTouchEnabled = true

        let coord = context.coordinator

        // 1-finger Orbit
        let orbitPan = UIPanGestureRecognizer(target: coord, action: #selector(Coordinator.handleOrbit(_:)))
        orbitPan.minimumNumberOfTouches = 1
        orbitPan.maximumNumberOfTouches = 1
        view.addGestureRecognizer(orbitPan)

        // 2-finger Pan
        let twoFingerPan = UIPanGestureRecognizer(target: coord, action: #selector(Coordinator.handlePan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.delegate = coord
        view.addGestureRecognizer(twoFingerPan)

        // 2-finger Pinch Zoom
        let pinch = UIPinchGestureRecognizer(target: coord, action: #selector(Coordinator.handlePinch(_:)))
        pinch.delegate = coord
        view.addGestureRecognizer(pinch)

        // Double-Tap -> Frame Entire Scene
        let doubleTap = UITapGestureRecognizer(target: coord, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        view.addGestureRecognizer(doubleTap)

        // 3-finger Tap -> Toggle UI Zen Mode
        let threeFingerTap = UITapGestureRecognizer(target: coord, action: #selector(Coordinator.handleZenTap(_:)))
        threeFingerTap.numberOfTouchesRequired = 3
        view.addGestureRecognizer(threeFingerTap)

        // Apple Pencil double-tap interaction
        let pencilInteraction = UIPencilInteraction()
        pencilInteraction.delegate = coord
        view.addInteraction(pencilInteraction)

        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        let targetFPS = settings.effectiveTier.defaultFPS
        if uiView.preferredFramesPerSecond != targetFPS {
            uiView.preferredFramesPerSecond = targetFPS
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate, UIPencilInteractionDelegate {
        let renderer: MetalRenderer
        let settings: ViewerSettings
        let onToggleZenMode: () -> Void
        let onPencilAction: () -> Void

        private var lastOrbitLoc: CGPoint = .zero
        private var lastPanLoc: CGPoint = .zero
        private var lastPinchScale: CGFloat = 1.0

        init(
            renderer: MetalRenderer,
            settings: ViewerSettings,
            onToggleZenMode: @escaping () -> Void,
            onPencilAction: @escaping () -> Void
        ) {
            self.renderer = renderer
            self.settings = settings
            self.onToggleZenMode = onToggleZenMode
            self.onPencilAction = onPencilAction
        }

        @objc func handleOrbit(_ gr: UIPanGestureRecognizer) {
            let loc = gr.location(in: gr.view)
            switch gr.state {
            case .began:
                lastOrbitLoc = loc
            case .changed:
                let dx = Float(loc.x - lastOrbitLoc.x)
                let dy = Float(loc.y - lastOrbitLoc.y)
                lastOrbitLoc = loc
                renderer.orbit(deltaX: dx, deltaY: dy)
            default:
                break
            }
        }

        @objc func handlePan(_ gr: UIPanGestureRecognizer) {
            let loc = gr.location(in: gr.view)
            switch gr.state {
            case .began:
                lastPanLoc = loc
            case .changed:
                let dx = Float(loc.x - lastPanLoc.x)
                let dy = Float(loc.y - lastPanLoc.y)
                lastPanLoc = loc
                renderer.pan(deltaX: dx, deltaY: dy)
            default:
                break
            }
        }

        @objc func handlePinch(_ gr: UIPinchGestureRecognizer) {
            switch gr.state {
            case .began:
                lastPinchScale = 1.0
            case .changed:
                let delta = Float(gr.scale / max(0.01, lastPinchScale))
                lastPinchScale = gr.scale
                renderer.zoom(scale: delta)
            default:
                break
            }
        }

        @objc func handleDoubleTap(_ gr: UITapGestureRecognizer) {
            renderer.frameEntireScene()
        }

        @objc func handleZenTap(_ gr: UITapGestureRecognizer) {
            onToggleZenMode()
        }

        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
            // Allow simultaneous 2-finger pan + pinch zoom
            return (gestureRecognizer is UIPinchGestureRecognizer && otherGestureRecognizer is UIPanGestureRecognizer) ||
                   (gestureRecognizer is UIPanGestureRecognizer && otherGestureRecognizer is UIPinchGestureRecognizer)
        }

        func pencilInteractionDidTap(_ interaction: UIPencilInteraction) {
            DispatchQueue.main.async {
                self.onPencilAction()
            }
        }
    }
}
