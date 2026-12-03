import Foundation
import Combine

enum ShadingMode: String, CaseIterable, Identifiable, Codable {
    case wireframe = "Wire"
    case solid = "Solid"
    case material = "Material"

    var id: String { rawValue }
}

enum MatCapPreset: Int, CaseIterable, Identifiable, Codable {
    case matteClay = 0
    case studioSilver = 1
    case obsidian = 2
    case zebraCheck = 3

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .matteClay: return "Matte Clay"
        case .studioSilver: return "Studio Silver"
        case .obsidian: return "Obsidian"
        case .zebraCheck: return "Zebra Check"
        }
    }
}

enum OrbitStyle: String, CaseIterable, Identifiable, Codable {
    case turntable = "Turntable (Z-Up)"
    case trackball = "Trackball"

    var id: String { rawValue }
}

enum PencilAction: String, CaseIterable, Identifiable, Codable {
    case cycleShading = "Cycle Shading"
    case toggleWireframe = "Toggle Wireframe"
    case resetView = "Reset View"
    case toggleScene = "Toggle Scene Card"

    var id: String { rawValue }
}

enum AxisOrbPosition: String, CaseIterable, Identifiable, Codable {
    case bottomLeft = "Bottom-Left"
    case topRight = "Top-Right"
    case hidden = "Hidden"

    var id: String { rawValue }
}

enum SettingsTab: String, CaseIterable, Identifiable {
    case memory = "Memory & RAM"
    case render = "Render"
    case controls = "Controls"
    case file = "File"

    var id: String { rawValue }
}

final class ViewerSettings: ObservableObject {
    // MARK: - 1. Memory & RAM
    @Published var ramProfileSelection: RAMProfileSelection = .auto
    @Published var strictGeometryOnlyOnLargeFiles: Bool = true
    @Published var maxTextureResolution: Int = 1024
    @Published var autoEvictTexturesOnWarning: Bool = true
    @Published var streamCacheLimitMB: Double = 512

    // MARK: - 2. Render & Shading
    @Published var shadingMode: ShadingMode = .material
    @Published var matCapPreset: MatCapPreset = .studioSilver
    @Published var environmentIntensity: Double = 1.0
    @Published var wireframeOverlay: Bool = false
    @Published var wireframeOpacity: Double = 0.45
    @Published var backfaceCulling: Bool = false
    @Published var autoComputeSplitNormals: Bool = true
    @Published var showGridAndAxes: Bool = true

    // MARK: - 3. Controls & Apple Pencil
    @Published var orbitStyle: OrbitStyle = .turntable
    @Published var orbitSensitivity: Double = 1.0
    @Published var invertZoom: Bool = false
    @Published var pencilSelectOnly: Bool = false
    @Published var pencilDoubleTapAction: PencilAction = .cycleShading
    @Published var axisOrbPosition: AxisOrbPosition = .bottomLeft

    // MARK: - 4. File & Parser
    @Published var respectViewportVisibility: Bool = true
    @Published var fastFanTriangulation: Bool = false

    var effectiveTier: RAMTier {
        RAMTierManager.shared.activeTier(for: ramProfileSelection)
    }

    init() {
        applyDefaults(for: RAMTierManager.shared.detectedTier)
    }

    func applyDefaults(for tier: RAMTier) {
        switch tier {
        case .fourGB:
            maxTextureResolution = 1024
            strictGeometryOnlyOnLargeFiles = true
            autoEvictTexturesOnWarning = true
            shadingMode = .solid
            streamCacheLimitMB = 512
        case .overFourGB:
            maxTextureResolution = RAMTierManager.shared.physicalMemoryGB >= 12.0 ? 4096 : 2048
            strictGeometryOnlyOnLargeFiles = false
            autoEvictTexturesOnWarning = true
            shadingMode = .material
            streamCacheLimitMB = 1024
        }
    }

    func cycleShadingMode() {
        switch shadingMode {
        case .wireframe: shadingMode = .solid
        case .solid: shadingMode = .material
        case .material: shadingMode = .wireframe
        }
    }
}
