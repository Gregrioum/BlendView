import SwiftUI
import UniformTypeIdentifiers
import Combine

extension UTType {
    static let blendFile = UTType(filenameExtension: "blend") ?? .data
}

struct ContentView: View {
    @Binding var incomingFileURL: URL?

    @StateObject private var settings: ViewerSettings
    @StateObject private var ramManager = RAMTierManager.shared
    @StateObject private var renderer: MetalRenderer

    @State private var scene: ParsedBlendScene
    @State private var activeFileURL: URL?
    @State private var selectedObjectID: UUID?

    @State private var showSceneCard: Bool = false
    @State private var showSettings: Bool = false
    @State private var showFileImporter: Bool = false
    @State private var isZenMode: Bool = false
    @State private var isLoading: Bool = false
    @State private var errorMessage: String?

    init(incomingFileURL: Binding<URL?>) {
        self._incomingFileURL = incomingFileURL
        let initialSettings = ViewerSettings()
        let demoScene = BlendSceneExtractor.makeBuiltInStudioScene()
        self._settings = StateObject(wrappedValue: initialSettings)
        self._scene = State(initialValue: demoScene)
        self._renderer = StateObject(wrappedValue: MetalRenderer(scene: demoScene, settings: initialSettings)!)
    }

    var body: some View {
        ZStack {
            // 1. Full-Bleed Edge-to-Edge Metal 3 Viewport
            MetalViewportView(
                renderer: renderer,
                settings: settings,
                onToggleZenMode: {
                    withAnimation(.easeInOut(duration: 0.22)) {
                        isZenMode.toggle()
                    }
                },
                onPencilAction: performPencilAction
            )
            .ignoresSafeArea()

            // 2. Monotoned Glassmorphism + Blender Orange Floating Chrome
            if !isZenMode {
                VStack(spacing: 0) {
                    // Top Bar (hidden only when live settings popover is open on compact screens)
                    if !showSettings {
                        FloatingTopBar(
                            scene: scene,
                            fps: renderer.currentFPS,
                            showSceneCard: $showSceneCard,
                            showSettings: $showSettings,
                            onOpenFilePicker: { showFileImporter = true },
                            onSelectCamera: { cam in renderer.applyCamera(cam) }
                        )
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                        .transition(.move(edge: .top).combined(with: .opacity))
                    } else {
                        // Live Viewport Preview Indicator on Top-Left while Settings sheet is open
                        HStack {
                            HStack(spacing: 8) {
                                Circle()
                                    .fill(BlendTheme.accent)
                                    .frame(width: 8, height: 8)
                                Text("Live Viewport Preview · Touch left side to orbit")
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .foregroundColor(BlendTheme.textPrimary)
                            }
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .glassSurface(cornerRadius: 20)
                            Spacer()
                        }
                        .padding(.horizontal, 20)
                        .padding(.top, 12)
                    }

                    // Middle Area: Floating Scene Popover or Live Settings Popover
                    HStack(alignment: .top) {
                        Spacer()
                        if showSceneCard {
                            ScenePopoverCard(
                                scene: $scene,
                                selectedObjectID: $selectedObjectID,
                                ramManager: ramManager,
                                settings: settings
                            )
                            .padding(.trailing, 20)
                            .padding(.top, 12)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                        } else if showSettings {
                            SettingsPopoverSheet(
                                settings: settings,
                                ramManager: ramManager,
                                scene: scene,
                                onClearCache: { BlendDecompressor.clearCache() },
                                onReloadRequested: {
                                    if let url = activeFileURL {
                                        loadBlendFile(url: url)
                                    }
                                },
                                onClose: {
                                    withAnimation(.spring(response: 0.28, dampingFraction: 0.85)) {
                                        showSettings = false
                                    }
                                }
                            )
                            .padding(.trailing, 20)
                            .padding(.top, 10)
                            .padding(.bottom, 16)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                        }
                    }

                    Spacer()

                    // Bottom Floating Controls (Axis Orb + Shading Dock)
                    if !showSettings {
                        ZStack {
                            HStack {
                                if settings.axisOrbPosition == .bottomLeft {
                                    AxisGizmoView(
                                        yaw: renderer.cameraYaw,
                                        pitch: renderer.cameraPitch,
                                        onSnapAxis: { renderer.snapToAxis($0) }
                                    )
                                }
                                Spacer()
                                if settings.axisOrbPosition == .topRight {
                                    AxisGizmoView(
                                        yaw: renderer.cameraYaw,
                                        pitch: renderer.cameraPitch,
                                        onSnapAxis: { renderer.snapToAxis($0) }
                                    )
                                }
                            }

                            FloatingBottomDock(
                                settings: settings,
                                onResetView: { renderer.frameEntireScene() }
                            )
                        }
                        .padding(.horizontal, 22)
                        .padding(.bottom, 18)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                }
            } else {
                // Minimal Zen Mode Exit Pill
                VStack {
                    Spacer()
                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) { isZenMode = false }
                    } label: {
                        Text("3-Finger Tap or Tap Here to Exit Zen Mode")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(BlendTheme.textSecondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 8)
                            .glassSurface(cornerRadius: 18)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 18)
                }
            }

            // 3. Loading Overlay Pill
            if isLoading {
                HStack(spacing: 12) {
                    ProgressView()
                        .tint(BlendTheme.accent)
                    Text("Streaming & Parsing .blend SDNA...")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .glassSurface(cornerRadius: 22, elevated: true)
            }

            // 4. Memory Pressure or Error Toast Banner
            if let notice = errorMessage ?? ramManager.pressureNotice {
                VStack {
                    HStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundColor(BlendTheme.accent)
                        Text(notice)
                            .font(.system(size: 12.5, weight: .medium))
                            .foregroundColor(.white)
                        Button {
                            errorMessage = nil
                            ramManager.pressureNotice = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundColor(BlendTheme.textMuted)
                                .padding(6)
                        }
                        .buttonStyle(.plain)
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassSurface(cornerRadius: 18, elevated: true)
                    .padding(.top, 76)
                    Spacer()
                }
            }
        }
        .preferredColorScheme(.dark)
        .fileImporter(
            isPresented: $showFileImporter,
            allowedContentTypes: [.blendFile, .data],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                if let url = urls.first {
                    loadBlendFile(url: url)
                }
            case .failure(let err):
                errorMessage = err.localizedDescription
            }
        }
        .onChange(of: incomingFileURL) { newURL in
            if let url = newURL {
                loadBlendFile(url: url)
                incomingFileURL = nil
            }
        }
        .onChange(of: selectedObjectID) { newID in
            renderer.selectedObjectID = newID
        }
        .onChange(of: scene.objects.map(\.isVisible)) { _ in
            renderer.scene = scene
        }
        .onReceive(ramManager.memoryWarningPublisher) { _ in
            renderer.evictTexturesForMemoryWarning()
        }
    }

    private func loadBlendFile(url: URL) {
        activeFileURL = url
        isLoading = true
        errorMessage = nil

        let cfg = BlendSceneExtractor.ExtractionConfig(
            ramTier: settings.effectiveTier,
            strictGeometryOnlyOnLargeFiles: settings.strictGeometryOnlyOnLargeFiles,
            respectViewportVisibility: settings.respectViewportVisibility,
            fastFanTriangulation: settings.fastFanTriangulation,
            streamCacheLimitMB: Int(settings.streamCacheLimitMB)
        )

        DispatchQueue.global(qos: .userInitiated).async {
            do {
                let parsed = try BlendSceneExtractor.loadBlend(from: url, config: cfg)
                DispatchQueue.main.async {
                    self.scene = parsed
                    self.selectedObjectID = nil
                    self.renderer.uploadSceneToGPU(parsed)
                    self.renderer.frameEntireScene()
                    self.isLoading = false
                    if parsed.metadata.cappedByRAMTier {
                        self.errorMessage = "Large scene capped at \(cfg.ramTier.maxTriangles / 1_000_000)M tris for \(cfg.ramTier.displayName) stability."
                    } else if parsed.metadata.texturesSkippedFor4GB {
                        self.errorMessage = "4 GB Tier Safety: Packed textures skipped on large file. Showing geometry."
                    }
                }
            } catch {
                DispatchQueue.main.async {
                    self.isLoading = false
                    self.errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func performPencilAction() {
        switch settings.pencilDoubleTapAction {
        case .cycleShading:
            settings.cycleShadingMode()
        case .toggleWireframe:
            settings.wireframeOverlay.toggle()
        case .resetView:
            renderer.frameEntireScene()
        case .toggleScene:
            withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                showSceneCard.toggle()
                if showSceneCard { showSettings = false }
            }
        }
    }
}
