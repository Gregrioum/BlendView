import SwiftUI
import simd

/// Interactive frosted monochrome + Blender Logo Orange 3D Axis Orb.
/// Rotates live with camera yaw/pitch; tap X, Y, or Z to snap cardinal viewpoints.
struct AxisGizmoView: View {
    let yaw: Float
    let pitch: Float
    var onSnapAxis: (String) -> Void

    private struct AxisEndpoint: Identifiable {
        let id: String
        let x: CGFloat
        let y: CGFloat
        let depth: Float
        let fill: Color
        let textColor: Color
    }

    var body: some View {
        let points = projectedAxes().sorted { $0.depth > $1.depth }
        ZStack {
            // Spokes
            Canvas { ctx, size in
                let c = CGPoint(x: size.width / 2, y: size.height / 2)
                for pt in points {
                    var path = Path()
                    path.move(to: c)
                    path.addLine(to: CGPoint(x: c.x + pt.x, y: c.y + pt.y))
                    ctx.stroke(path, with: .color(pt.fill.opacity(0.7)), lineWidth: 2)
                }
            }

            // Interactive Axis Nodes
            ForEach(points) { pt in
                Button {
                    onSnapAxis(pt.id)
                } label: {
                    Text(pt.id)
                        .font(.system(size: 10, weight: .heavy))
                        .foregroundColor(pt.textColor)
                        .frame(width: 20, height: 20)
                        .background(Circle().fill(pt.fill))
                        .shadow(color: Color.black.opacity(0.4), radius: 3)
                }
                .buttonStyle(.plain)
                .offset(x: pt.x, y: pt.y)
            }
        }
        .frame(width: 84, height: 84)
        .glassSurface(cornerRadius: 42)
    }

    private func projectedAxes() -> [AxisEndpoint] {
        let radius: Float = 26.0
        let cosY = cos(yaw), sinY = sin(yaw)
        let cosP = cos(pitch), sinP = sin(pitch)

        func project(_ v: SIMD3<Float>) -> (CGFloat, CGFloat, Float) {
            // Same view basis as MetalRenderer lookAt (Z-up)
            let forward = SIMD3<Float>(cos(pitch) * cos(yaw), cos(pitch) * sin(yaw), sin(pitch))
            let right = SIMD3<Float>(-sinY, cosY, 0)
            let up = SIMD3<Float>(-cosY * sinP, -sinY * sinP, cosP)
            let px = simd_dot(v, right) * radius
            let py = -simd_dot(v, up) * radius
            let depth = -simd_dot(v, forward)
            return (CGFloat(px), CGFloat(py), depth)
        }

        let xP = project(SIMD3<Float>(1, 0, 0))
        let yP = project(SIMD3<Float>(0, 1, 0))
        let zP = project(SIMD3<Float>(0, 0, 1))

        return [
            AxisEndpoint(id: "X", x: xP.0, y: xP.1, depth: xP.2, fill: BlendTheme.accent, textColor: .white),
            AxisEndpoint(id: "Y", x: yP.0, y: yP.1, depth: yP.2, fill: Color(white: 0.48), textColor: .white),
            AxisEndpoint(id: "Z", x: zP.0, y: zP.1, depth: zP.2, fill: .white, textColor: Color(white: 0.08))
        ]
    }
}
