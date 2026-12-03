import SwiftUI

struct ScenePopoverCard: View {
    @Binding var scene: ParsedBlendScene
    @Binding var selectedObjectID: UUID?
    @ObservedObject var ramManager: RAMTierManager
    @ObservedObject var settings: ViewerSettings

    var body: some View {
        let tier = settings.effectiveTier
        let capMB = ramManager.dynamicSafeCapMB(for: tier)

        VStack(alignment: .leading, spacing: 12) {
            // Header
            HStack {
                Text("Scene Objects")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Text("\(scene.objects.count) items")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(BlendTheme.textMuted)
            }
            .padding(.bottom, 6)
            .overlay(
                Rectangle().fill(Color.white.opacity(0.11)).frame(height: 1),
                alignment: .bottom
            )

            // Scrollable Object List
            ScrollView {
                LazyVStack(spacing: 4) {
                    ForEach(scene.objects.indices, id: \.self) { idx in
                        let obj = scene.objects[idx]
                        let isSelected = (selectedObjectID == obj.id)

                        HStack(spacing: 10) {
                            Image(systemName: iconName(for: obj.kind))
                                .font(.system(size: 11.5, weight: .semibold))
                                .foregroundColor(isSelected ? BlendTheme.accent : BlendTheme.textSecondary)
                                .frame(width: 24, height: 24)
                                .background(
                                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                                        .fill(isSelected ? BlendTheme.accentSoft : Color.white.opacity(0.08))
                                )

                            VStack(alignment: .leading, spacing: 1) {
                                Text(obj.name)
                                    .font(.system(size: 13, weight: isSelected ? .semibold : .regular))
                                    .foregroundColor(isSelected ? .white : BlendTheme.textSecondary)
                                    .lineLimit(1)
                                Text(obj.collectionName)
                                    .font(.system(size: 10.5))
                                    .foregroundColor(BlendTheme.textMuted)
                                    .lineLimit(1)
                            }

                            Spacer()

                            Button {
                                scene.objects[idx].isVisible.toggle()
                            } label: {
                                Image(systemName: obj.isVisible ? "eye" : "eye.slash")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(obj.isVisible ? (isSelected ? .white : BlendTheme.textSecondary) : BlendTheme.textMuted.opacity(0.5))
                                    .frame(width: 28, height: 28)
                            }
                            .buttonStyle(.plain)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 7)
                        .background(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(isSelected ? Color.white.opacity(0.14) : Color.clear)
                        )
                        .overlay(
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .stroke(isSelected ? BlendTheme.accent.opacity(0.75) : Color.clear, lineWidth: 1)
                        )
                        .contentShape(Rectangle())
                        .onTapGesture {
                            selectedObjectID = (selectedObjectID == obj.id) ? nil : obj.id
                        }
                    }
                }
            }
            .frame(maxHeight: 260)

            // Unapplied Modifiers Notice
            if !scene.unappliedModifiers.isEmpty {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .font(.system(size: 12))
                        .foregroundColor(BlendTheme.accent)
                        .padding(.top, 2)

                    let preview = scene.unappliedModifiers.prefix(3).map { $0.modifierType }.joined(separator: ", ")
                    Text("**Base Mesh Mode:** \(scene.unappliedModifiers.count) unapplied modifiers (\(preview)) detected.")
                        .font(.system(size: 11.5))
                        .foregroundColor(BlendTheme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(BlendTheme.accentSoft.opacity(0.6))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(BlendTheme.accent.opacity(0.45), lineWidth: 1)
                )
            }

            // Live RAM Guard Footer
            HStack {
                Text("RAM Guard (\(tier.shortBadge))")
                    .font(.system(size: 11.5, weight: .medium))
                    .foregroundColor(BlendTheme.textMuted)
                Spacer()
                Text("\(ramManager.usedMemoryMB) MB / \(String(format: "%.1f", Double(capMB) / 1024.0)) GB")
                    .font(.system(size: 11, weight: .semibold))
                    .monospacedDigit()
                    .foregroundColor(.white)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                    .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
            }
            .padding(.top, 8)
            .overlay(
                Rectangle().fill(Color.white.opacity(0.11)).frame(height: 1),
                alignment: .top
            )
        }
        .padding(16)
        .frame(width: 308)
        .glassSurface(cornerRadius: 22)
    }

    private func iconName(for kind: SceneObjectKind) -> String {
        switch kind {
        case .mesh: return "cube"
        case .camera: return "video"
        case .light: return "sun.max"
        case .empty: return "plus.viewfinder"
        }
    }
}
