import Foundation
import simd

/// Compact 24-byte GPU vertex layout optimized for Apple Silicon (A15 -> M4).
/// Uses Float3 position + 4x Float16 (half4) normal + 2x Float16 (half2) UV.
struct PackedVertex {
    var px: Float
    var py: Float
    var pz: Float
    var nx: UInt16
    var ny: UInt16
    var nz: UInt16
    var nw: UInt16
    var u: UInt16
    var v: UInt16

    init(position: SIMD3<Float>, normal: SIMD3<Float>, uv: SIMD2<Float> = .zero) {
        self.px = position.x
        self.py = position.y
        self.pz = position.z
        self.nx = Float16(normal.x).bitPattern
        self.ny = Float16(normal.y).bitPattern
        self.nz = Float16(normal.z).bitPattern
        self.nw = Float16(1.0).bitPattern
        self.u  = Float16(uv.x).bitPattern
        self.v  = Float16(uv.y).bitPattern
    }
}

struct MaterialAsset: Identifiable {
    let id: UUID = UUID()
    let name: String
    var baseColor: SIMD4<Float>
    var metallic: Float
    var roughness: Float
    var emissive: SIMD3<Float>
    var packedTextureData: Data?
}

struct MeshAsset: Identifiable {
    let id: UUID = UUID()
    let sourcePointer: UInt64
    let name: String
    let vertices: [PackedVertex]
    let indices: [UInt32]
    let boundsMin: SIMD3<Float>
    let boundsMax: SIMD3<Float>
    let defaultMaterialIndex: Int

    var triangleCount: Int { indices.count / 3 }
    var vertexCount: Int { vertices.count }
    var uses16BitIndices: Bool { vertices.count <= Int(UInt16.max) }
}

enum SceneObjectKind: String {
    case mesh = "Mesh"
    case camera = "Camera"
    case light = "Light"
    case empty = "Empty"
}

struct ModifierDiagnostic: Identifiable, Hashable {
    let id = UUID()
    let objectName: String
    let modifierName: String
    let modifierType: String
}

struct SceneObjectNode: Identifiable {
    let id: UUID = UUID()
    let name: String
    let collectionName: String
    let kind: SceneObjectKind
    let transform: simd_float4x4
    let meshAssetIndex: Int?
    let materialIndex: Int
    var isVisible: Bool
    let modifiers: [ModifierDiagnostic]
    let location: SIMD3<Float>
    let rotationEulerDeg: SIMD3<Float>
    let scale: SIMD3<Float>
}

struct CameraAsset: Identifiable {
    let id: UUID = UUID()
    let name: String
    let position: SIMD3<Float>
    let target: SIMD3<Float>
    let fovDegrees: Float
}

struct BlendFileMetadata {
    let fileName: String
    let fileSizeBytes: Int64
    let blenderVersion: String
    let compressionKind: String
    let pointerSize: Int
    let isLargeFormat50: Bool
    let cappedByRAMTier: Bool
    let texturesSkippedFor4GB: Bool
}

struct ParsedBlendScene {
    let metadata: BlendFileMetadata
    let meshes: [MeshAsset]
    let materials: [MaterialAsset]
    var objects: [SceneObjectNode]
    let cameras: [CameraAsset]
    let unappliedModifiers: [ModifierDiagnostic]
    let embeddedThumbnailRGBA: (width: Int, height: Int, data: Data)?
    let sceneBoundsMin: SIMD3<Float>
    let sceneBoundsMax: SIMD3<Float>

    var totalTriangles: Int {
        objects.reduce(0) { acc, obj in
            guard obj.isVisible, let idx = obj.meshAssetIndex, idx < meshes.count else { return acc }
            return acc + meshes[idx].triangleCount
        }
    }

    var totalVertices: Int {
        objects.reduce(0) { acc, obj in
            guard obj.isVisible, let idx = obj.meshAssetIndex, idx < meshes.count else { return acc }
            return acc + meshes[idx].vertexCount
        }
    }

    var sceneCenter: SIMD3<Float> {
        (sceneBoundsMin + sceneBoundsMax) * 0.5
    }

    var sceneRadius: Float {
        max(0.5, simd_length(sceneBoundsMax - sceneBoundsMin) * 0.5)
    }
}
