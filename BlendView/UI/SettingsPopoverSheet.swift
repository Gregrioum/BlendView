import SwiftUI

/// Live-preview right-side floating glass Settings popover.
/// Keeps the left half of the Metal 3 viewport live and interactive while adjusting settings.
struct SettingsPopoverSheet: View {
    @ObservedObject var settings: ViewerSettings
    @ObservedObject var ramManager: RAMTierManager
    let scene: ParsedBlendScene
    var onClearCache: () -> Void
    var onReloadRequested: () -> Void
    var onClose: () -> Void

    @State private var activeTab: SettingsTab = .memory
    @State private var cacheSizeMB: Double = BlendDecompressor.currentCacheSizeMB()

    var body: some View {
        VStack(spacing: 14) {
            // Header
            HStack {
                Text("Viewer Settings")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundColor(.white)
                Spacer()
                Button(action: onClose) {
                    Text("Done")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 7)
                        .background(Capsule().fill(BlendTheme.accent))
                }
                .buttonStyle(.plain)
            }

            // 4 Pill Tabs
            HStack(spacing: 4) {
                ForEach(SettingsTab.allCases) { tab in
                    Button {
                        withAnimation(.easeInOut(duration: 0.16)) {
                            activeTab = tab
                        }
                    } label: {
                        Text(tab.rawValue)
                            .font(.system(size: 12.5, weight: .semibold))
                            .foregroundColor(activeTab == tab ? .white : BlendTheme.textMuted)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 8)
                            .background(
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(activeTab == tab ? Color.white.opacity(0.16) : Color.clear)
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(4)
            .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.black.opacity(0.36)))

            // Tab Body
            ScrollView {
                VStack(spacing: 14) {
                    switch activeTab {
                    case .memory:
                        memoryTabContent
                    case .render:
                        renderTabContent
                    case .controls:
                        controlsTabContent
                    case .file:
                        fileTabContent
                    }
                }
                .padding(.bottom, 12)
            }
        }
        .padding(20)
        .frame(maxWidth: 480)
        .glassSurface(cornerRadius: 26, elevated: true)
        .tint(BlendTheme.accent)
        .onAppear {
            cacheSizeMB = BlendDecompressor.currentCacheSizeMB()
        }
    }

    // MARK: - Tab 1: Memory & RAM (Explicit <= 4 GB vs > 4 GB Tiers)

    private var memoryTabContent: some View {
        let activeTier = settings.effectiveTier
        let capMB = ramManager.dynamicSafeCapMB(for: activeTier)
        let ratio = min(1.0, Double(ramManager.usedMemoryMB) / Double(max(1, capMB)))

        return VStack(spacing: 14) {
            settingsGroup("RAM-Based Limitation Profile (Detected: \(String(format: "%.1f", ramManager.physicalMemoryGB)) GB)") {
                HStack(spacing: 10) {
                    ramTierCard(
                        tier: .fourGB,
                        isSelected: activeTier == .fourGB,
                        badge: activeTier == .fourGB ? "ACTIVE" : "4 GB",
                        bullets: [
                            "Safe Cap: 1.8 GB (Jetsam guard)",
                            "Geometry: ≤ 1.5M tris · FP16/u16",
                            "Textures: Off >250MB or ≤ 1024px",
                            "Shading: Solid / MatCap default"
                        ]
                    )
                    ramTierCard(
                        tier: .overFourGB,
                        isSelected: activeTier == .overFourGB,
                        badge: activeTier == .overFourGB ? "ACTIVE" : "6–16 GB",
                        bullets: [
                            "Safe Cap: 4.5–10+ GB dynamic",
                            "Geometry: Up to 12M tris",
                            "Textures: 2048–4096px PBR",
                            "MSAA 4× · 120 Hz ProMotion"
                        ]
                    )
                }

                // Live Memory Footprint Bar
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Active GPU + mmap Parser Footprint")
                            .font(.system(size: 12))
                            .foregroundColor(BlendTheme.textSecondary)
                        Spacer()
                        Text("\(ramManager.usedMemoryMB) MB / \(capMB) MB Cap")
                            .font(.system(size: 12, weight: .bold))
                            .monospacedDigit()
                            .foregroundColor(.white)
                    }
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.black.opacity(0.45))
                            Capsule()
                                .fill(
                                    LinearGradient(
                                        colors: ratio > 0.78
                                            ? [BlendTheme.accent, Color.red]
                                            : [Color.white.opacity(0.55), BlendTheme.accent],
                                        startPoint: .leading,
                                        endPoint: .trailing
                                    )
                                )
                                .frame(width: max(12, geo.size.width * ratio))
                        }
                    }
                    .frame(height: 8)
                }
                .padding(.top, 6)

                Divider().overlay(Color.white.opacity(0.08))

                Toggle(isOn: $settings.strictGeometryOnlyOnLargeFiles) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Strict Geometry-Only Mode (4 GB Safety)")
                            .font(.system(size: 13))
                            .foregroundColor(.white)
                        Text("Skip packed image decoding on files > \(activeTier.geometryOnlyThresholdMB) MB")
                            .font(.system(size: 11))
                            .foregroundColor(BlendTheme.textMuted)
                    }
                }

                Divider().overlay(Color.white.opacity(0.08))

                Toggle(isOn: $settings.autoEvictTexturesOnWarning) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Auto-Evict Textures on Memory Warning")
                            .font(.system(size: 13))
                            .foregroundColor(.white)
                        Text("Fallback to Solid MatCap before iPadOS Jetsam termination")
                            .font(.system(size: 11))
                            .foregroundColor(BlendTheme.textMuted)
                    }
                }

                Divider().overlay(Color.white.opacity(0.08))

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Max Packed Texture Resolution")
                            .font(.system(size: 13))
                            .foregroundColor(.white)
                        Text("Downscales embedded 4K/8K textures on load")
                            .font(.system(size: 11))
                            .foregroundColor(BlendTheme.textMuted)
                    }
                    Spacer()
                    Picker("", selection: $settings.maxTextureResolution) {
                        Text("Off").tag(0)
                        Text("512 px").tag(512)
                        Text("1024 px").tag(1024)
                        Text("2048 px").tag(2048)
                        Text("4096 px").tag(4096)
                    }
                    .pickerStyle(.menu)
                    .foregroundColor(BlendTheme.accent)
                }
            }
        }
    }

    private func ramTierCard(tier: RAMTier, isSelected: Bool, badge: String, bullets: [String]) -> some View {
        Button {
            settings.ramProfileSelection = (tier == .fourGB) ? .fourGB : .overFourGB
            settings.applyDefaults(for: tier)
            onReloadRequested()
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(tier.displayName)
                        .font(.system(size: 13, weight: .bold))
                        .foregroundColor(.white)
                    Spacer()
                    Text(badge)
                        .font(.system(size: 9.5, weight: .bold))
                        .foregroundColor(isSelected ? .white : BlendTheme.textMuted)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill(isSelected ? BlendTheme.accent : Color.white.opacity(0.12)))
                }
                VStack(alignment: .leading, spacing: 3) {
                    ForEach(bullets, id: \.self) { line in
                        Text("· \(line)")
                            .font(.system(size: 10.8))
                            .foregroundColor(BlendTheme.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(isSelected ? Color.white.opacity(0.12) : Color.white.opacity(0.04))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(isSelected ? BlendTheme.accent : Color.white.opacity(0.10), lineWidth: isSelected ? 1.5 : 1)
            )
        }
        .buttonStyle(.plain)
    }

    // MARK: - Tab 2: Render & Monochrome MatCaps

    private var renderTabContent: some View {
        VStack(spacing: 14) {
            settingsGroup("Monochrome Studio MatCap") {
                HStack(spacing: 14) {
                    ForEach(MatCapPreset.allCases) { preset in
                        let selected = (settings.matCapPreset == preset)
                        Button {
                            settings.matCapPreset = preset
                            settings.shadingMode = .solid
                        } label: {
                            VStack(spacing: 6) {
                                matCapSphere(preset: preset)
                                    .frame(width: 52, height: 52)
                                    .overlay(
                                        Circle().stroke(selected ? BlendTheme.accent : Color.white.opacity(0.18), lineWidth: selected ? 2.5 : 1)
                                    )
                                    .shadow(color: selected ? BlendTheme.accent.opacity(0.42) : .clear, radius: 8)
                                Text(preset.title)
                                    .font(.system(size: 11, weight: selected ? .bold : .regular))
                                    .foregroundColor(selected ? .white : BlendTheme.textMuted)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.plain)
                    }
                }

                Divider().overlay(Color.white.opacity(0.08))

                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("Studio Lighting Intensity")
                            .font(.system(size: 13))
                            .foregroundColor(.white)
                        Spacer()
                        Text("\(Int(settings.environmentIntensity * 100))%")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(BlendTheme.accent)
                    }
                    Slider(value: $settings.environmentIntensity, in: 0.3...1.8)
                }

                Divider().overlay(Color.white.opacity(0.08))

                Toggle(isOn: $settings.wireframeOverlay) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Wireframe Overlay")
                            .font(.system(size: 13))
                            .foregroundColor(.white)
                        Text("Inspect topology over Solid or Material Preview")
                            .font(.system(size: 11))
                            .foregroundColor(BlendTheme.textMuted)
                    }
                }

                Divider().overlay(Color.white.opacity(0.08))

                Toggle(isOn: $settings.backfaceCulling) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Backface Culling")
                            .font(.system(size: 13))
                            .foregroundColor(.white)
                        Text("Hide inward-facing polygons to spot flipped normals")
                            .font(.system(size: 11))
                            .foregroundColor(BlendTheme.textMuted)
                    }
                }

                Divider().overlay(Color.white.opacity(0.08))

                Toggle(isOn: $settings.showGridAndAxes) {
                    Text("Floor Grid & World Axes")
                        .font(.system(size: 13))
                        .foregroundColor(.white)
                }
            }
        }
    }

    private func matCapSphere(preset: MatCapPreset) -> some View {
        let colors: [Color] = {
            switch preset {
            case .matteClay:    return [Color(white: 0.85), Color(white: 0.45), Color(white: 0.16)]
            case .studioSilver: return [.white, Color(white: 0.62), Color(white: 0.10)]
            case .obsidian:     return [Color(white: 0.78), Color(white: 0.22), Color(white: 0.04)]
            case .zebraCheck:   return [.white, Color(white: 0.14), .white, Color(white: 0.14)]
            }
        }()
        return Group {
            if preset == .zebraCheck {
                Circle()
                    .fill(
                        LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing)
                    )
            } else {
                Circle()
                    .fill(
                        RadialGradient(colors: colors, center: UnitPoint(x: 0.32, y: 0.28), startRadius: 2, endRadius: 30)
                    )
            }
        }
    }

    // MARK: - Tab 3: Controls & Apple Pencil

    private var controlsTabContent: some View {
        settingsGroup("Touch & Apple Pencil") {
            HStack {
                Text("Orbit Style")
                    .font(.system(size: 13))
                    .foregroundColor(.white)
                Spacer()
                Picker("", selection: $settings.orbitStyle) {
                    ForEach(OrbitStyle.allCases) { style in
                        Text(style.rawValue).tag(style)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 220)
            }

            Divider().overlay(Color.white.opacity(0.08))

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text("Orbit Sensitivity")
                        .font(.system(size: 13))
                        .foregroundColor(.white)
                    Spacer()
                    Text(String(format: "%.1f×", settings.orbitSensitivity))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundColor(BlendTheme.accent)
                }
                Slider(value: $settings.orbitSensitivity, in: 0.5...2.2)
            }

            Divider().overlay(Color.white.opacity(0.08))

            Toggle("Invert Pinch Zoom", isOn: $settings.invertZoom)
                .font(.system(size: 13))
                .foregroundColor(.white)

            Divider().overlay(Color.white.opacity(0.08))

            HStack {
                Text("Apple Pencil Double-Tap")
                    .font(.system(size: 13))
                    .foregroundColor(.white)
                Spacer()
                Picker("", selection: $settings.pencilDoubleTapAction) {
                    ForEach(PencilAction.allCases) { act in
                        Text(act.rawValue).tag(act)
                    }
                }
                .pickerStyle(.menu)
            }

            Divider().overlay(Color.white.opacity(0.08))

            HStack {
                Text("Axis Orb Position")
                    .font(.system(size: 13))
                    .foregroundColor(.white)
                Spacer()
                Picker("", selection: $settings.axisOrbPosition) {
                    ForEach(AxisOrbPosition.allCases) { pos in
                        Text(pos.rawValue).tag(pos)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 240)
            }

            Divider().overlay(Color.white.opacity(0.08))

            Text("Gestures: 1-finger orbit · 2-finger pan/zoom · Double-tap frame scene · 3-finger tap Zen Mode")
                .font(.system(size: 11))
                .foregroundColor(BlendTheme.textMuted)
        }
    }

    // MARK: - Tab 4: File, Parser & Diagnostics

    private var fileTabContent: some View {
        VStack(spacing: 14) {
            settingsGroup("Scene Diagnostics") {
                diagRow("File", scene.metadata.fileName)
                diagRow("Blender Version", "Blender \(scene.metadata.blenderVersion)\(scene.metadata.isLargeFormat50 ? " (5.0 Large)" : "")")
                diagRow("Compression", scene.metadata.compressionKind)
                diagRow("Geometry", "\(scene.totalTriangles) tris · \(scene.totalVertices) verts")
                diagRow("Materials / Meshes", "\(scene.materials.count) mats · \(scene.meshes.count) shared meshes")

                if !scene.unappliedModifiers.isEmpty {
                    Divider().overlay(Color.white.opacity(0.08))
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(BlendTheme.accent)
                            Text("\(scene.unappliedModifiers.count) Unapplied Modifiers (Base Mesh Displayed)")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundColor(.white)
                        }
                        ForEach(scene.unappliedModifiers.prefix(6)) { mod in
                            Text("· \(mod.objectName): \(mod.modifierName) (\(mod.modifierType))")
                                .font(.system(size: 11))
                                .foregroundColor(BlendTheme.textMuted)
                        }
                    }
                }
            }

            settingsGroup("Parser & Disk Stream Cache (mmap)") {
                Toggle("Respect Blender Viewport Visibility", isOn: $settings.respectViewportVisibility)
                    .font(.system(size: 13))
                    .foregroundColor(.white)

                Divider().overlay(Color.white.opacity(0.08))

                Toggle("Fast Fan N-Gon Triangulation", isOn: $settings.fastFanTriangulation)
                    .font(.system(size: 13))
                    .foregroundColor(.white)

                Divider().overlay(Color.white.opacity(0.08))

                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Decompressed Stream Cache")
                            .font(.system(size: 13))
                            .foregroundColor(.white)
                        Text(String(format: "%.1f MB used on disk", cacheSizeMB))
                            .font(.system(size: 11))
                            .foregroundColor(BlendTheme.textMuted)
                    }
                    Spacer()
                    Button {
                        onClearCache()
                        cacheSizeMB = BlendDecompressor.currentCacheSizeMB()
                    } label: {
                        Text("Clear Cache")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundColor(.white)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Capsule().fill(Color.white.opacity(0.12)))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func diagRow(_ label: String, _ value: String) -> some View {
        HStack {
            Text(label)
                .font(.system(size: 12.5))
                .foregroundColor(BlendTheme.textMuted)
            Spacer()
            Text(value)
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.white)
        }
    }

    private func settingsGroup<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 11) {
            Text(title.uppercased())
                .font(.system(size: 10.5, weight: .bold))
                .tracking(0.6)
                .foregroundColor(BlendTheme.textMuted)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(BlendTheme.groupFill)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(BlendTheme.groupBorder, lineWidth: 1)
        )
    }
}
