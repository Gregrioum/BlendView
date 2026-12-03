import SwiftUI

struct FloatingBottomDock: View {
    @ObservedObject var settings: ViewerSettings
    var onResetView: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            // Segmented Shading Mode Control (Active Pill = Blender Logo Orange #EA7600)
            HStack(spacing: 3) {
                ForEach(ShadingMode.allCases) { mode in
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            settings.shadingMode = mode
                        }
                    } label: {
                        Text(mode.rawValue)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundColor(settings.shadingMode == mode ? .white : BlendTheme.textMuted)
                            .padding(.horizontal, 16)
                            .frame(height: 38)
                            .background(
                                Capsule().fill(settings.shadingMode == mode ? BlendTheme.accent : Color.clear)
                            )
                            .shadow(
                                color: settings.shadingMode == mode ? BlendTheme.accent.opacity(0.38) : .clear,
                                radius: 10, x: 0, y: 4
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(3)
            .background(Capsule().fill(Color.black.opacity(0.35)))

            Rectangle()
                .fill(Color.white.opacity(0.14))
                .frame(width: 1, height: 24)

            // Cycle MatCap Quick Chip
            Button {
                let all = MatCapPreset.allCases
                let nextIdx = (settings.matCapPreset.rawValue + 1) % all.count
                settings.matCapPreset = all[nextIdx]
                settings.shadingMode = .solid
            } label: {
                Text(settings.matCapPreset.title)
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(BlendTheme.textPrimary)
                    .padding(.horizontal, 13)
                    .frame(height: 38)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 1))
            }
            .buttonStyle(.plain)

            // Grid Toggle Chip
            Button {
                settings.showGridAndAxes.toggle()
            } label: {
                Text("Grid")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(settings.showGridAndAxes ? .white : BlendTheme.textMuted)
                    .padding(.horizontal, 13)
                    .frame(height: 38)
                    .background(
                        Capsule().fill(settings.showGridAndAxes ? BlendTheme.accentSoft : Color.white.opacity(0.06))
                    )
                    .overlay(
                        Capsule().stroke(
                            settings.showGridAndAxes ? BlendTheme.accent.opacity(0.65) : Color.white.opacity(0.08),
                            lineWidth: 1
                        )
                    )
            }
            .buttonStyle(.plain)

            // Reset View Chip
            Button(action: onResetView) {
                Text("Reset View")
                    .font(.system(size: 12.5, weight: .medium))
                    .foregroundColor(BlendTheme.textPrimary)
                    .padding(.horizontal, 13)
                    .frame(height: 38)
                    .background(Capsule().fill(Color.white.opacity(0.08)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.10), lineWidth: 1))
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 10)
        .frame(height: 58)
        .glassSurface(cornerRadius: 29)
    }
}
