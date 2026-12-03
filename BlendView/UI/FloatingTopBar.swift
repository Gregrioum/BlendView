import SwiftUI

struct FloatingTopBar: View {
    let scene: ParsedBlendScene
    let fps: Int
    @Binding var showSceneCard: Bool
    @Binding var showSettings: Bool
    var onOpenFilePicker: () -> Void
    var onSelectCamera: (CameraAsset) -> Void

    var body: some View {
        HStack(spacing: 12) {
            // Top-Left: Monotoned Glass File Pill
            HStack(spacing: 12) {
                Button(action: onOpenFilePicker) {
                    Image(systemName: "folder")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 36, height: 36)
                        .background(Circle().fill(Color.white.opacity(0.11)))
                        .overlay(Circle().stroke(Color.white.opacity(0.16), lineWidth: 1))
                }
                .buttonStyle(.plain)

                VStack(alignment: .leading, spacing: 2) {
                    Text(scene.metadata.fileName)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundColor(BlendTheme.textPrimary)
                        .lineLimit(1)

                    HStack(spacing: 6) {
                        Circle()
                            .fill(BlendTheme.accent)
                            .frame(width: 6, height: 6)
                        Text("Blender \(scene.metadata.blenderVersion) · \(formatTris(scene.totalTriangles)) Tris · \(fps) fps")
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundColor(BlendTheme.textMuted)
                            .monospacedDigit()
                    }
                }
            }
            .padding(.leading, 8)
            .padding(.trailing, 18)
            .frame(height: 52)
            .glassSurface(cornerRadius: 26)

            Spacer()

            // Top-Right: Floating Actions Pill
            HStack(spacing: 6) {
                if !scene.cameras.isEmpty {
                    Menu {
                        ForEach(scene.cameras) { cam in
                            Button(cam.name) {
                                onSelectCamera(cam)
                            }
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "video")
                                .font(.system(size: 13, weight: .medium))
                            Text(scene.cameras.first?.name ?? "Cam")
                                .font(.system(size: 13, weight: .medium))
                                .lineLimit(1)
                        }
                        .foregroundColor(BlendTheme.textSecondary)
                        .padding(.horizontal, 12)
                        .frame(height: 38)
                        .background(Capsule().fill(Color.white.opacity(0.06)))
                    }
                }

                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        showSceneCard.toggle()
                        if showSceneCard { showSettings = false }
                    }
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "square.3.layers.3d")
                            .font(.system(size: 13, weight: .semibold))
                        Text("Scene")
                            .font(.system(size: 13, weight: .semibold))
                    }
                    .foregroundColor(showSceneCard ? .white : BlendTheme.textSecondary)
                    .padding(.horizontal, 13)
                    .frame(height: 38)
                    .background(
                        Capsule().fill(showSceneCard ? BlendTheme.accent : Color.white.opacity(0.06))
                    )
                }
                .buttonStyle(.plain)

                Button {
                    withAnimation(.spring(response: 0.28, dampingFraction: 0.82)) {
                        showSettings.toggle()
                        if showSettings { showSceneCard = false }
                    }
                } label: {
                    ZStack(alignment: .topTrailing) {
                        Image(systemName: "slider.horizontal.3")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundColor(showSettings ? .white : BlendTheme.textSecondary)
                            .frame(width: 38, height: 38)
                            .background(
                                Circle().fill(showSettings ? BlendTheme.accent : Color.white.opacity(0.06))
                            )

                        if !scene.unappliedModifiers.isEmpty || scene.metadata.cappedByRAMTier {
                            Circle()
                                .fill(BlendTheme.accent)
                                .frame(width: 8, height: 8)
                                .overlay(Circle().stroke(Color.black.opacity(0.8), lineWidth: 1.5))
                                .offset(x: -2, y: 2)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 8)
            .frame(height: 52)
            .glassSurface(cornerRadius: 26)
        }
    }

    private func formatTris(_ count: Int) -> String {
        if count >= 1_000_000 {
            return String(format: "%.2fM", Double(count) / 1_000_000.0)
        } else if count >= 1_000 {
            return String(format: "%.1fK", Double(count) / 1_000.0)
        }
        return "\(count)"
    }
}
