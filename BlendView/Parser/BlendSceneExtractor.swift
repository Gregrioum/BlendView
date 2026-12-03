import Foundation
import simd

/// Extracts 3D scenes, meshes (Blender 2.8-3.x legacy + 4.0-5.0 CustomData attributes),
/// materials, packed images, unapplied modifiers, cameras, and TEST thumbnails from `.blend` files.
/// Strictly enforces `<= 4 GB RAM` vs `> 4 GB RAM` budgets during extraction.
enum BlendSceneExtractor {

    struct ExtractionConfig {
        let ramTier: RAMTier
        let strictGeometryOnlyOnLargeFiles: Bool
        let respectViewportVisibility: Bool
        let fastFanTriangulation: Bool
        let streamCacheLimitMB: Int
    }

    static func loadBlend(from url: URL, config: ExtractionConfig) throws -> ParsedBlendScene {
        let prepared = try BlendDecompressor.prepareMappedBlend(at: url, maxCacheMB: config.streamCacheLimitMB)
        let reader = try BlendFileReader(data: prepared.mappedData)

        let fileSizeMB = Int(prepared.sourceFileSizeBytes / (1024 * 1024))
        let skipTextures = (config.ramTier == .fourGB && config.strictGeometryOnlyOnLargeFiles && fileSizeMB >= config.ramTier.geometryOnlyThresholdMB)

        // 1. Extract embedded TEST preview thumbnail (if present)
        let thumbnail = extractEmbeddedThumbnail(reader: reader)

        // 2. Extract Materials & Packed Images
        var materials: [MaterialAsset] = [
            MaterialAsset(
                name: "Default_Clay",
                baseColor: SIMD4<Float>(0.78, 0.78, 0.80, 1.0),
                metallic: 0.12,
                roughness: 0.45,
                emissive: .zero,
                packedTextureData: nil
            )
        ]
        var materialIndexByPtr: [UInt64: Int] = [:]
        let packedImagesByPtr = skipTextures ? [:] : extractPackedImages(reader: reader)

        for maBlock in reader.blocksByCode["MA"] ?? [] {
            let rawName = reader.readCString(base: maBlock.dataOffset, structName: "Material", path: ["id", "name"]) ?? "Material"
            let cleanName = stripIDPrefix(rawName)
            let r = reader.readFloat(base: maBlock.dataOffset, structName: "Material", path: ["r"]) ?? 0.78
            let g = reader.readFloat(base: maBlock.dataOffset, structName: "Material", path: ["g"]) ?? 0.78
            let b = reader.readFloat(base: maBlock.dataOffset, structName: "Material", path: ["b"]) ?? 0.80
            let metallic = reader.readFloat(base: maBlock.dataOffset, structName: "Material", path: ["metallic"]) ?? 0.1
            let roughness = reader.readFloat(base: maBlock.dataOffset, structName: "Material", path: ["roughness"]) ?? 0.45

            // Attempt to discover a linked packed Image via bNodeTree if present
            var texData: Data? = nil
            if !skipTextures {
                let nodeTreePtr = reader.readPointer(base: maBlock.dataOffset, structName: "Material", path: ["nodetree"])
                if nodeTreePtr != 0, let foundImgPtr = findFirstImagePointerInNodeTree(reader: reader, nodeTreePtr: nodeTreePtr) {
                    texData = packedImagesByPtr[foundImgPtr]
                }
            }

            let mat = MaterialAsset(
                name: cleanName,
                baseColor: SIMD4<Float>(clamp01(r), clamp01(g), clamp01(b), 1.0),
                metallic: clamp01(metallic),
                roughness: max(0.06, clamp01(roughness)),
                emissive: .zero,
                packedTextureData: texData
            )
            materialIndexByPtr[maBlock.oldPointer] = materials.count
            materials.append(mat)
        }

        // 3. Extract Collection membership map (Object ptr -> Collection name)
        let collectionMap = buildCollectionMembershipMap(reader: reader)

        // 4. Extract Objects & Shared Mesh Assets (with RAM Tier Triangle Guard)
        var meshes: [MeshAsset] = []
        var meshIndexByPtr: [UInt64: Int] = [:]
        var objects: [SceneObjectNode] = []
        var cameras: [CameraAsset] = []
        var allModifiers: [ModifierDiagnostic] = []

        var accumulatedTriangles = 0
        var cappedByRAM = false
        var sceneMin = SIMD3<Float>(repeating: Float.greatestFiniteMagnitude)
        var sceneMax = SIMD3<Float>(repeating: -Float.greatestFiniteMagnitude)

        for obBlock in reader.blocksByCode["OB"] ?? [] {
            let rawName = reader.readCString(base: obBlock.dataOffset, structName: "Object", path: ["id", "name"]) ?? "Object"
            let objName = stripIDPrefix(rawName)
            let obType = reader.readInt16(base: obBlock.dataOffset, structName: "Object", path: ["type"]) ?? 0
            let dataPtr = reader.readPointer(base: obBlock.dataOffset, structName: "Object", path: ["data"])

            // Visibility flag (OB_HIDE_VIEWPORT = 1 << 0 in visibility_flag / restrictflag)
            let restrictFlag = reader.readUInt8(base: obBlock.dataOffset, structName: "Object", path: ["visibility_flag"])
                ?? reader.readUInt8(base: obBlock.dataOffset, structName: "Object", path: ["restrictflag"])
                ?? 0
            let isViewportVisible = (restrictFlag & 1) == 0

            // Transform matrix (`obmat[4][4]` in Blender is stored column-major -> matches simd_float4x4)
            let matArr = reader.readFloatArray(base: obBlock.dataOffset, structName: "Object", path: ["obmat"], count: 16)
            let transform = makeMatrix4x4(from: matArr)
            let locArr = reader.readFloatArray(base: obBlock.dataOffset, structName: "Object", path: ["loc"], count: 3) ?? [0, 0, 0]
            let rotArr = reader.readFloatArray(base: obBlock.dataOffset, structName: "Object", path: ["rot"], count: 3) ?? [0, 0, 0]
            let sclArr = reader.readFloatArray(base: obBlock.dataOffset, structName: "Object", path: ["scale"], count: 3)
                ?? reader.readFloatArray(base: obBlock.dataOffset, structName: "Object", path: ["size"], count: 3)
                ?? [1, 1, 1]

            let location = SIMD3<Float>(locArr[0], locArr[1], locArr[2])
            let rotDeg = SIMD3<Float>(rotArr[0], rotArr[1], rotArr[2]) * (180.0 / .pi)
            let scale = SIMD3<Float>(sclArr[0], sclArr[1], sclArr[2])

            let collName = collectionMap[obBlock.oldPointer] ?? "Scene Collection"
            let mods = extractObjectModifiers(reader: reader, obBlock: obBlock, objectName: objName)
            allModifiers.append(contentsOf: mods)

            // Resolve Object Material override or Mesh default material
            var objMatIndex = 0
            let matArrayPtr = reader.readPointer(base: obBlock.dataOffset, structName: "Object", path: ["mat"])
            if matArrayPtr != 0, let matSlotBlock = reader.blocksByPointer[matArrayPtr] {
                let firstMatPtr = (reader.pointerSize == 8)
                    ? BlendFileReader.readU64(data: reader.data, offset: matSlotBlock.dataOffset, le: reader.isLittleEndian)
                    : UInt64(BlendFileReader.readU32(data: reader.data, offset: matSlotBlock.dataOffset, le: reader.isLittleEndian))
                if let resolved = materialIndexByPtr[firstMatPtr] {
                    objMatIndex = resolved
                }
            }

            switch obType {
            case 1: // OB_MESH
                var meshIdx: Int? = nil
                if dataPtr != 0 {
                    if let cached = meshIndexByPtr[dataPtr] {
                        meshIdx = cached
                    } else if let meBlock = reader.blocksByPointer[dataPtr] {
                        if accumulatedTriangles < config.ramTier.maxTriangles {
                            let remainingBudget = config.ramTier.maxTriangles - accumulatedTriangles
                            if let meshAsset = extractMesh(
                                reader: reader,
                                meBlock: meBlock,
                                materialIndexByPtr: materialIndexByPtr,
                                fastFan: config.fastFanTriangulation,
                                maxTriangles: remainingBudget
                            ) {
                                accumulatedTriangles += meshAsset.triangleCount
                                let idx = meshes.count
                                meshes.append(meshAsset)
                                meshIndexByPtr[dataPtr] = idx
                                meshIdx = idx
                            }
                        } else {
                            cappedByRAM = true
                        }
                    }
                }

                if let idx = meshIdx {
                    let m = meshes[idx]
                    if objMatIndex == 0 { objMatIndex = m.defaultMaterialIndex }
                    // Expand scene bounds using transformed bounding box corners
                    let corners = boundingBoxCorners(min: m.boundsMin, max: m.boundsMax)
                    for c in corners {
                        let world = transform * SIMD4<Float>(c.x, c.y, c.z, 1.0)
                        let w3 = SIMD3<Float>(world.x, world.y, world.z)
                        sceneMin = simd_min(sceneMin, w3)
                        sceneMax = simd_max(sceneMax, w3)
                    }
                }

                let node = SceneObjectNode(
                    name: objName,
                    collectionName: collName,
                    kind: .mesh,
                    transform: transform,
                    meshAssetIndex: meshIdx,
                    materialIndex: objMatIndex,
                    isVisible: config.respectViewportVisibility ? isViewportVisible : true,
                    modifiers: mods,
                    location: location,
                    rotationEulerDeg: rotDeg,
                    scale: scale
                )
                objects.append(node)

            case 11: // OB_CAMERA
                let pos = SIMD3<Float>(transform.columns.3.x, transform.columns.3.y, transform.columns.3.z)
                // Blender cameras look down local -Z
                let forward4 = transform * SIMD4<Float>(0, 0, -1, 0)
                let forward = simd_normalize(SIMD3<Float>(forward4.x, forward4.y, forward4.z))
                let cam = CameraAsset(
                    name: objName,
                    position: pos,
                    target: pos + forward * 4.0,
                    fovDegrees: 42.0
                )
                cameras.append(cam)
                objects.append(SceneObjectNode(
                    name: objName,
                    collectionName: collName,
                    kind: .camera,
                    transform: transform,
                    meshAssetIndex: nil,
                    materialIndex: 0,
                    isVisible: isViewportVisible,
                    modifiers: [],
                    location: location,
                    rotationEulerDeg: rotDeg,
                    scale: scale
                ))

            case 10: // OB_LAMP / Light
                objects.append(SceneObjectNode(
                    name: objName,
                    collectionName: collName,
                    kind: .light,
                    transform: transform,
                    meshAssetIndex: nil,
                    materialIndex: 0,
                    isVisible: isViewportVisible,
                    modifiers: [],
                    location: location,
                    rotationEulerDeg: rotDeg,
                    scale: scale
                ))

            default:
                break
            }
        }

        if sceneMin.x > sceneMax.x {
            sceneMin = SIMD3<Float>(-1.5, -1.5, -1.5)
            sceneMax = SIMD3<Float>(1.5, 1.5, 1.5)
        }

        let meta = BlendFileMetadata(
            fileName: url.lastPathComponent,
            fileSizeBytes: prepared.sourceFileSizeBytes,
            blenderVersion: reader.blenderVersion,
            compressionKind: prepared.compression.rawValue,
            pointerSize: reader.pointerSize,
            isLargeFormat50: reader.isLargeFormat50,
            cappedByRAMTier: cappedByRAM,
            texturesSkippedFor4GB: skipTextures
        )

        return ParsedBlendScene(
            metadata: meta,
            meshes: meshes,
            materials: materials,
            objects: objects,
            cameras: cameras,
            unappliedModifiers: allModifiers,
            embeddedThumbnailRGBA: thumbnail,
            sceneBoundsMin: sceneMin,
            sceneBoundsMax: sceneMax
        )
    }

    // MARK: - Mesh Extraction (Blender 2.8-3.x Legacy + 4.0-5.0 CustomData)

    private static func extractMesh(
        reader: BlendFileReader,
        meBlock: BlendBlock,
        materialIndexByPtr: [UInt64: Int],
        fastFan: Bool,
        maxTriangles: Int
    ) -> MeshAsset? {
        let rawName = reader.readCString(base: meBlock.dataOffset, structName: "Mesh", path: ["id", "name"]) ?? "Mesh"
        let meshName = stripIDPrefix(rawName)

        let totVert = Int(reader.readInt32(base: meBlock.dataOffset, structName: "Mesh", path: ["totvert"]) ?? 0)
        let totPoly = Int(reader.readInt32(base: meBlock.dataOffset, structName: "Mesh", path: ["totpoly"])
            ?? reader.readInt32(base: meBlock.dataOffset, structName: "Mesh", path: ["faces_num"])
            ?? 0)
        let totLoop = Int(reader.readInt32(base: meBlock.dataOffset, structName: "Mesh", path: ["totloop"])
            ?? reader.readInt32(base: meBlock.dataOffset, structName: "Mesh", path: ["corners_num"])
            ?? 0)

        guard totVert > 0 else { return nil }

        // Resolve default mesh material
        var defaultMatIdx = 0
        let matPtr = reader.readPointer(base: meBlock.dataOffset, structName: "Mesh", path: ["mat"])
        if matPtr != 0, let matSlotBlock = reader.blocksByPointer[matPtr] {
            let firstMatPtr = (reader.pointerSize == 8)
                ? BlendFileReader.readU64(data: reader.data, offset: matSlotBlock.dataOffset, le: reader.isLittleEndian)
                : UInt64(BlendFileReader.readU32(data: reader.data, offset: matSlotBlock.dataOffset, le: reader.isLittleEndian))
            if let resolved = materialIndexByPtr[firstMatPtr] {
                defaultMatIdx = resolved
            }
        }

        // 1) Read Vertex Positions:
        //    Try Blender 4.0+ CustomData `vdata` layer named "position" (CD_PROP_FLOAT3 = 48),
        //    then fall back to legacy `Mesh.mvert` (`MVert.co`).
        var positions: [SIMD3<Float>] = []
        if let posBlock = findCustomDataLayerBlock(reader: reader, meshBase: meBlock.dataOffset, customDataField: "vdata", targetName: "position", targetType: 48) {
            positions = readVec3Array(data: reader.data, offset: posBlock.dataOffset, count: totVert, le: reader.isLittleEndian)
        } else {
            let mvertPtr = reader.readPointer(base: meBlock.dataOffset, structName: "Mesh", path: ["mvert"])
            if mvertPtr != 0, let mvBlock = reader.blocksByPointer[mvertPtr],
               let mvStruct = reader.structsByName["MVert"],
               let coField = mvStruct.fieldsByName["co"] {
                positions.reserveCapacity(totVert)
                let count = min(totVert, mvBlock.size / max(1, mvStruct.size))
                for i in 0..<count {
                    let off = mvBlock.dataOffset + i * mvStruct.size + coField.offset
                    let x = BlendFileReader.readF32(data: reader.data, offset: off, le: reader.isLittleEndian)
                    let y = BlendFileReader.readF32(data: reader.data, offset: off + 4, le: reader.isLittleEndian)
                    let z = BlendFileReader.readF32(data: reader.data, offset: off + 8, le: reader.isLittleEndian)
                    positions.append(SIMD3<Float>(x, y, z))
                }
            }
        }

        guard !positions.isEmpty else { return nil }

        // 2) Read Loop Vertex Indices (`.corner_vert` CustomData or legacy `mloop` -> `MLoop.v`)
        var cornerVerts: [Int] = []
        if let cvBlock = findCustomDataLayerBlock(reader: reader, meshBase: meBlock.dataOffset, customDataField: "ldata", targetName: ".corner_vert", targetType: 11) {
            cornerVerts.reserveCapacity(totLoop)
            let count = min(totLoop, cvBlock.size / 4)
            for i in 0..<count {
                cornerVerts.append(Int(BlendFileReader.readI32(data: reader.data, offset: cvBlock.dataOffset + i * 4, le: reader.isLittleEndian)))
            }
        } else {
            let mloopPtr = reader.readPointer(base: meBlock.dataOffset, structName: "Mesh", path: ["mloop"])
            if mloopPtr != 0, let mlBlock = reader.blocksByPointer[mloopPtr],
               let mlStruct = reader.structsByName["MLoop"],
               let vField = mlStruct.fieldsByName["v"] {
                cornerVerts.reserveCapacity(totLoop)
                let count = min(totLoop, mlBlock.size / max(1, mlStruct.size))
                for i in 0..<count {
                    let off = mlBlock.dataOffset + i * mlStruct.size + vField.offset
                    cornerVerts.append(Int(BlendFileReader.readU32(data: reader.data, offset: off, le: reader.isLittleEndian)))
                }
            }
        }

        // 3) Read optional UV Map from `ldata` (CD_PROP_FLOAT2 = 49 or CD_MLOOPUV = 16)
        var loopUVs: [SIMD2<Float>]? = nil
        if let uvBlock = findCustomDataLayerBlock(reader: reader, meshBase: meBlock.dataOffset, customDataField: "ldata", targetName: nil, targetType: 49)
            ?? findCustomDataLayerBlock(reader: reader, meshBase: meBlock.dataOffset, customDataField: "ldata", targetName: nil, targetType: 16) {
            var uvs: [SIMD2<Float>] = []
            let stride = (uvBlock.size >= totLoop * 12 && totLoop > 0 && reader.structsByName["MLoopUV"] != nil)
                ? (reader.structsByName["MLoopUV"]!.size)
                : 8
            let count = min(totLoop, uvBlock.size / max(8, stride))
            uvs.reserveCapacity(count)
            for i in 0..<count {
                let off = uvBlock.dataOffset + i * stride
                let u = BlendFileReader.readF32(data: reader.data, offset: off, le: reader.isLittleEndian)
                let v = BlendFileReader.readF32(data: reader.data, offset: off + 4, le: reader.isLittleEndian)
                uvs.append(SIMD2<Float>(u, 1.0 - v))
            }
            loopUVs = uvs
        }

        // 4) Read Polygons / Faces:
        //    Blender 3.6+/4.x/5.0 uses `face_offset_indices` (Int32 array of length totPoly + 1).
        //    Legacy Blender 2.8-3.5 uses `mpoly` (`MPoly.loopstart`, `MPoly.totloop`).
        var triIndices: [UInt32] = []
        triIndices.reserveCapacity(min(maxTriangles * 3, max(totPoly * 6, 12)))

        let faceOffPtr: UInt64 = {
            let p4 = reader.readPointer(base: meBlock.dataOffset, structName: "Mesh", path: ["face_offset_indices"])
            return p4 != 0 ? p4 : reader.readPointer(base: meBlock.dataOffset, structName: "Mesh", path: ["poly_offset_indices"])
        }()
        if faceOffPtr != 0, let foBlock = reader.blocksByPointer[faceOffPtr], !cornerVerts.isEmpty {
            let polyCount = min(totPoly, max(0, (foBlock.size / 4) - 1))
            for p in 0..<polyCount {
                if triIndices.count / 3 >= maxTriangles { break }
                let start = Int(BlendFileReader.readI32(data: reader.data, offset: foBlock.dataOffset + p * 4, le: reader.isLittleEndian))
                let end = Int(BlendFileReader.readI32(data: reader.data, offset: foBlock.dataOffset + (p + 1) * 4, le: reader.isLittleEndian))
                appendPolygonTriangles(
                    start: start,
                    count: end - start,
                    cornerVerts: cornerVerts,
                    positions: positions,
                    fastFan: fastFan,
                    into: &triIndices
                )
            }
        } else {
            let mpolyPtr = reader.readPointer(base: meBlock.dataOffset, structName: "Mesh", path: ["mpoly"])
            if mpolyPtr != 0, let mpBlock = reader.blocksByPointer[mpolyPtr],
               let mpStruct = reader.structsByName["MPoly"],
               let startField = mpStruct.fieldsByName["loopstart"],
               let totField = mpStruct.fieldsByName["totloop"],
               !cornerVerts.isEmpty {
                let polyCount = min(totPoly, mpBlock.size / max(1, mpStruct.size))
                for p in 0..<polyCount {
                    if triIndices.count / 3 >= maxTriangles { break }
                    let base = mpBlock.dataOffset + p * mpStruct.size
                    let start = Int(BlendFileReader.readI32(data: reader.data, offset: base + startField.offset, le: reader.isLittleEndian))
                    let count = Int(BlendFileReader.readI32(data: reader.data, offset: base + totField.offset, le: reader.isLittleEndian))
                    appendPolygonTriangles(
                        start: start,
                        count: count,
                        cornerVerts: cornerVerts,
                        positions: positions,
                        fastFan: fastFan,
                        into: &triIndices
                    )
                }
            }
        }

        guard triIndices.count >= 3 else { return nil }

        // 5) Compute smooth vertex normals + bounding box
        var smoothNormals = [SIMD3<Float>](repeating: .zero, count: positions.count)
        var uvPerVert = [SIMD2<Float>](repeating: .zero, count: positions.count)

        if let uvs = loopUVs {
            let n = min(uvs.count, cornerVerts.count)
            for i in 0..<n {
                let vi = cornerVerts[i]
                if vi >= 0 && vi < uvPerVert.count {
                    uvPerVert[vi] = uvs[i]
                }
            }
        }

        var i = 0
        while i + 2 < triIndices.count {
            let a = Int(triIndices[i])
            let b = Int(triIndices[i + 1])
            let c = Int(triIndices[i + 2])
            let e1 = positions[b] - positions[a]
            let e2 = positions[c] - positions[a]
            let fn = simd_cross(e1, e2)
            smoothNormals[a] += fn
            smoothNormals[b] += fn
            smoothNormals[c] += fn
            i += 3
        }

        var bMin = SIMD3<Float>(repeating: Float.greatestFiniteMagnitude)
        var bMax = SIMD3<Float>(repeating: -Float.greatestFiniteMagnitude)
        var packedVerts: [PackedVertex] = []
        packedVerts.reserveCapacity(positions.count)

        for vi in 0..<positions.count {
            let p = positions[vi]
            bMin = simd_min(bMin, p)
            bMax = simd_max(bMax, p)
            let rawN = smoothNormals[vi]
            let len = simd_length(rawN)
            let n = len > 1e-6 ? (rawN / len) : SIMD3<Float>(0, 0, 1)
            packedVerts.append(PackedVertex(position: p, normal: n, uv: uvPerVert[vi]))
        }

        return MeshAsset(
            sourcePointer: meBlock.oldPointer,
            name: meshName,
            vertices: packedVerts,
            indices: triIndices,
            boundsMin: bMin,
            boundsMax: bMax,
            defaultMaterialIndex: defaultMatIdx
        )
    }

    private static func findCustomDataLayerBlock(
        reader: BlendFileReader,
        meshBase: Int,
        customDataField: String,
        targetName: String?,
        targetType: Int32
    ) -> BlendBlock? {
        guard let totLayer = reader.readInt32(base: meshBase, structName: "Mesh", path: [customDataField, "totlayer"]),
              totLayer > 0 else { return nil }
        let layersPtr = reader.readPointer(base: meshBase, structName: "Mesh", path: [customDataField, "layers"])
        guard layersPtr != 0,
              let layersBlock = reader.blocksByPointer[layersPtr],
              let layerStruct = reader.structsByName["CustomDataLayer"] else { return nil }

        let count = min(Int(totLayer), layersBlock.size / max(1, layerStruct.size))
        for i in 0..<count {
            let base = layersBlock.dataOffset + i * layerStruct.size
            let layerType = reader.readInt32(base: base, structName: "CustomDataLayer", path: ["type"]) ?? -1
            if layerType != targetType { continue }
            if let expected = targetName {
                let name = reader.readCString(base: base, structName: "CustomDataLayer", path: ["name"]) ?? ""
                if name != expected { continue }
            }
            let dataPtr = reader.readPointer(base: base, structName: "CustomDataLayer", path: ["data"])
            if dataPtr != 0, let dataBlock = reader.blocksByPointer[dataPtr] {
                return dataBlock
            }
        }
        return nil
    }

    private static func appendPolygonTriangles(
        start: Int,
        count: Int,
        cornerVerts: [Int],
        positions: [SIMD3<Float>],
        fastFan: Bool,
        into indices: inout [UInt32]
    ) {
        guard count >= 3, start >= 0, start + count <= cornerVerts.count else { return }

        if count == 3 {
            let v0 = cornerVerts[start], v1 = cornerVerts[start + 1], v2 = cornerVerts[start + 2]
            if v0 >= 0 && v1 >= 0 && v2 >= 0 && v0 < positions.count && v1 < positions.count && v2 < positions.count {
                indices.append(UInt32(v0)); indices.append(UInt32(v1)); indices.append(UInt32(v2))
            }
            return
        }

        if count == 4 || fastFan {
            let v0 = cornerVerts[start]
            guard v0 >= 0 && v0 < positions.count else { return }
            for k in 1..<(count - 1) {
                let v1 = cornerVerts[start + k]
                let v2 = cornerVerts[start + k + 1]
                if v1 >= 0 && v2 >= 0 && v1 < positions.count && v2 < positions.count {
                    indices.append(UInt32(v0)); indices.append(UInt32(v1)); indices.append(UInt32(v2))
                }
            }
            return
        }

        // Ear-clipping triangulation for n-gons (projected onto polygon best-fit plane)
        var poly: [Int] = []
        poly.reserveCapacity(count)
        for k in 0..<count {
            let vi = cornerVerts[start + k]
            if vi >= 0 && vi < positions.count { poly.append(vi) }
        }
        guard poly.count >= 3 else { return }

        // Newell normal
        var n = SIMD3<Float>.zero
        for k in 0..<poly.count {
            let cur = positions[poly[k]]
            let nxt = positions[poly[(k + 1) % poly.count]]
            n.x += (cur.y - nxt.y) * (cur.z + nxt.z)
            n.y += (cur.z - nxt.z) * (cur.x + nxt.x)
            n.z += (cur.x - nxt.x) * (cur.y + nxt.y)
        }
        let nLen = simd_length(n)
        if nLen < 1e-7 {
            // Degenerate -> fan fallback
            for k in 1..<(poly.count - 1) {
                indices.append(UInt32(poly[0])); indices.append(UInt32(poly[k])); indices.append(UInt32(poly[k + 1]))
            }
            return
        }
        n /= nLen

        var guardIter = poly.count * 2
        while poly.count > 3 && guardIter > 0 {
            guardIter -= 1
            var clipped = false
            for k in 0..<poly.count {
                let prev = poly[(k + poly.count - 1) % poly.count]
                let curr = poly[k]
                let next = poly[(k + 1) % poly.count]
                let a = positions[prev], b = positions[curr], c = positions[next]
                if simd_dot(simd_cross(b - a, c - a), n) > 1e-7 {
                    indices.append(UInt32(prev)); indices.append(UInt32(curr)); indices.append(UInt32(next))
                    poly.remove(at: k)
                    clipped = true
                    break
                }
            }
            if !clipped { break }
        }
        if poly.count >= 3 {
            for k in 1..<(poly.count - 1) {
                indices.append(UInt32(poly[0])); indices.append(UInt32(poly[k])); indices.append(UInt32(poly[k + 1]))
            }
        }
    }

    // MARK: - Helpers: Modifiers, Collections, Packed Images, Thumbnails

    private static func extractObjectModifiers(reader: BlendFileReader, obBlock: BlendBlock, objectName: String) -> [ModifierDiagnostic] {
        var result: [ModifierDiagnostic] = []
        var modPtr = reader.readPointer(base: obBlock.dataOffset, structName: "Object", path: ["modifiers", "first"])
        var safety = 0
        while modPtr != 0 && safety < 32 {
            safety += 1
            guard let modBlock = reader.blocksByPointer[modPtr] else { break }
            let modName = reader.readCString(base: modBlock.dataOffset, structName: "ModifierData", path: ["name"]) ?? "Modifier"
            let structName = reader.dnaStruct(for: modBlock)?.name ?? "Modifier"
            let friendly = structName.replacingOccurrences(of: "ModifierData", with: "")
            result.append(ModifierDiagnostic(objectName: objectName, modifierName: modName, modifierType: friendly))
            modPtr = reader.readPointer(base: modBlock.dataOffset, structName: "ModifierData", path: ["next"])
        }
        return result
    }

    private static func buildCollectionMembershipMap(reader: BlendFileReader) -> [UInt64: String] {
        var map: [UInt64: String] = [:]
        for grBlock in reader.blocksByCode["GR"] ?? [] {
            let rawName = reader.readCString(base: grBlock.dataOffset, structName: "Collection", path: ["id", "name"]) ?? "Collection"
            let collName = stripIDPrefix(rawName)
            var itemPtr = reader.readPointer(base: grBlock.dataOffset, structName: "Collection", path: ["gobject", "first"])
            var safety = 0
            while itemPtr != 0 && safety < 2000 {
                safety += 1
                guard let itemBlock = reader.blocksByPointer[itemPtr] else { break }
                let obPtr = reader.readPointer(base: itemBlock.dataOffset, structName: "CollectionObject", path: ["ob"])
                if obPtr != 0 { map[obPtr] = collName }
                itemPtr = reader.readPointer(base: itemBlock.dataOffset, structName: "CollectionObject", path: ["next"])
            }
        }
        return map
    }

    private static func extractPackedImages(reader: BlendFileReader) -> [UInt64: Data] {
        var map: [UInt64: Data] = [:]
        for imBlock in reader.blocksByCode["IM"] ?? [] {
            var packedPtr = reader.readPointer(base: imBlock.dataOffset, structName: "Image", path: ["packedfile"])
            if packedPtr == 0 {
                let firstItem = reader.readPointer(base: imBlock.dataOffset, structName: "Image", path: ["packedfiles", "first"])
                if firstItem != 0, let itemBlock = reader.blocksByPointer[firstItem] {
                    packedPtr = reader.readPointer(base: itemBlock.dataOffset, structName: "ImagePackedFile", path: ["packedfile"])
                }
            }
            guard packedPtr != 0, let pfBlock = reader.blocksByPointer[packedPtr] else { continue }
            let byteSize = Int(reader.readInt32(base: pfBlock.dataOffset, structName: "PackedFile", path: ["size"]) ?? 0)
            let dataPtr = reader.readPointer(base: pfBlock.dataOffset, structName: "PackedFile", path: ["data"])
            if byteSize > 0 && byteSize <= 32 * 1024 * 1024, dataPtr != 0, let rawBlock = reader.blocksByPointer[dataPtr] {
                let end = min(rawBlock.dataOffset + byteSize, reader.data.count)
                if end > rawBlock.dataOffset {
                    map[imBlock.oldPointer] = Data(reader.data[rawBlock.dataOffset..<end])
                }
            }
        }
        return map
    }

    private static func findFirstImagePointerInNodeTree(reader: BlendFileReader, nodeTreePtr: UInt64) -> UInt64? {
        guard let ntBlock = reader.blocksByPointer[nodeTreePtr] else { return nil }
        var nodePtr = reader.readPointer(base: ntBlock.dataOffset, structName: "bNodeTree", path: ["nodes", "first"])
        var safety = 0
        while nodePtr != 0 && safety < 128 {
            safety += 1
            guard let nodeBlock = reader.blocksByPointer[nodePtr] else { break }
            let idPtr = reader.readPointer(base: nodeBlock.dataOffset, structName: "bNode", path: ["id"])
            if idPtr != 0, let target = reader.blocksByPointer[idPtr], target.code == "IM" {
                return idPtr
            }
            nodePtr = reader.readPointer(base: nodeBlock.dataOffset, structName: "bNode", path: ["next"])
        }
        return nil
    }

    private static func extractEmbeddedThumbnail(reader: BlendFileReader) -> (Int, Int, Data)? {
        guard let testBlock = reader.blocksByCode["TEST"]?.first, testBlock.size >= 16 else { return nil }
        let w = Int(BlendFileReader.readI32(data: reader.data, offset: testBlock.dataOffset, le: reader.isLittleEndian))
        let h = Int(BlendFileReader.readI32(data: reader.data, offset: testBlock.dataOffset + 4, le: reader.isLittleEndian))
        guard w > 0, h > 0, w <= 1024, h <= 1024, testBlock.size >= 8 + w * h * 4 else { return nil }
        let rgba = Data(reader.data[(testBlock.dataOffset + 8)..<(testBlock.dataOffset + 8 + w * h * 4)])
        return (w, h, rgba)
    }

    private static func readVec3Array(data: Data, offset: Int, count: Int, le: Bool) -> [SIMD3<Float>] {
        let safeCount = min(count, max(0, (data.count - offset) / 12))
        var out: [SIMD3<Float>] = []
        out.reserveCapacity(safeCount)
        for i in 0..<safeCount {
            let o = offset + i * 12
            let x = BlendFileReader.readF32(data: data, offset: o, le: le)
            let y = BlendFileReader.readF32(data: data, offset: o + 4, le: le)
            let z = BlendFileReader.readF32(data: data, offset: o + 8, le: le)
            out.append(SIMD3<Float>(x, y, z))
        }
        return out
    }

    private static func stripIDPrefix(_ raw: String) -> String {
        if raw.count > 2 {
            return String(raw.dropFirst(2))
        }
        return raw.isEmpty ? "Unnamed" : raw
    }

    private static func clamp01(_ v: Float) -> Float {
        min(1.0, max(0.0, v))
    }

    private static func makeMatrix4x4(from arr: [Float]?) -> simd_float4x4 {
        guard let a = arr, a.count == 16 else { return matrix_identity_float4x4 }
        return simd_float4x4(
            SIMD4<Float>(a[0], a[1], a[2], a[3]),
            SIMD4<Float>(a[4], a[5], a[6], a[7]),
            SIMD4<Float>(a[8], a[9], a[10], a[11]),
            SIMD4<Float>(a[12], a[13], a[14], a[15])
        )
    }

    private static func boundingBoxCorners(min lo: SIMD3<Float>, max hi: SIMD3<Float>) -> [SIMD3<Float>] {
        [
            SIMD3(lo.x, lo.y, lo.z), SIMD3(hi.x, lo.y, lo.z),
            SIMD3(lo.x, hi.y, lo.z), SIMD3(hi.x, hi.y, lo.z),
            SIMD3(lo.x, lo.y, hi.z), SIMD3(hi.x, lo.y, hi.z),
            SIMD3(lo.x, hi.y, hi.z), SIMD3(hi.x, hi.y, hi.z)
        ]
    }

    // MARK: - Built-In Studio Demo Scene (Ready Immediately on Launch!)

    static func makeBuiltInStudioScene() -> ParsedBlendScene {
        let knotMesh = buildParametricMesh(
            name: "Gyro_Knot_Core",
            uSteps: 160,
            vSteps: 28,
            materialIndex: 0
        ) { u, v in
            let pu = 2.0 * u
            let qu = 3.0 * u
            let r: Float = 0.62 + 0.25 * cos(qu)
            let x = r * cos(pu)
            let y = r * sin(pu)
            let z = 0.32 * sin(qu) + 0.14

            let du: Float = 0.002
            let pu2 = 2.0 * (u + du)
            let qu2 = 3.0 * (u + du)
            let r2: Float = 0.62 + 0.25 * cos(qu2)
            let T = simd_normalize(SIMD3<Float>(r2 * cos(pu2) - x, r2 * sin(pu2) - y, 0.32 * sin(qu2) + 0.14 - z))
            let radial = simd_normalize(SIMD3<Float>(x, y, z - 0.14))
            let N = simd_normalize(radial - simd_dot(radial, T) * T)
            let B = simd_cross(T, N)
            let tubeR: Float = 0.175 + 0.015 * cos(v * 6.0)
            return SIMD3<Float>(x, y, z) + tubeR * (cos(v) * N + sin(v) * B)
        }

        let gimbalMesh = buildParametricMesh(
            name: "Outer_Gimbal_Ring",
            uSteps: 96,
            vSteps: 20,
            materialIndex: 1
        ) { u, v in
            let R: Float = 1.26, r: Float = 0.065
            let x0 = (R + r * cos(v)) * cos(u)
            let y0 = (R + r * cos(v)) * sin(u)
            let z0 = r * sin(v) * 1.45
            let a: Float = 0.48, b: Float = 0.32
            let y1 = y0 * cos(a) - z0 * sin(a)
            let z1 = y0 * sin(a) + z0 * cos(a)
            let x2 = x0 * cos(b) + z1 * sin(b)
            let z2 = -x0 * sin(b) + z1 * cos(b) + 0.12
            return SIMD3<Float>(x2, y1, z2)
        }

        let orbMesh = buildParametricMesh(
            name: "Blender_Core_Orb",
            uSteps: 48,
            vSteps: 28,
            materialIndex: 2
        ) { u, v in
            let theta = v * 0.5
            let R: Float = 0.33
            return SIMD3<Float>(R * sin(theta) * cos(u), R * sin(theta) * sin(u), R * cos(theta) + 0.14)
        }

        let pedestalMesh = buildParametricMesh(
            name: "Pedestal_Ring",
            uSteps: 72,
            vSteps: 14,
            materialIndex: 3
        ) { u, v in
            let R: Float = 0.84, r: Float = 0.042
            return SIMD3<Float>((R + r * cos(v)) * cos(u), (R + r * cos(v)) * sin(u), -0.96 + r * sin(v) * 0.7)
        }

        let materials = [
            MaterialAsset(name: "Brushed_Silver_PBR", baseColor: SIMD4(0.84, 0.84, 0.86, 1), metallic: 0.85, roughness: 0.22, emissive: .zero, packedTextureData: nil),
            MaterialAsset(name: "Anodized_Obsidian", baseColor: SIMD4(0.20, 0.20, 0.22, 1), metallic: 0.78, roughness: 0.30, emissive: .zero, packedTextureData: nil),
            MaterialAsset(name: "Blender_Orange_Core", baseColor: SIMD4(0.92, 0.46, 0.00, 1), metallic: 0.25, roughness: 0.18, emissive: SIMD3(0.22, 0.08, 0.0), packedTextureData: nil),
            MaterialAsset(name: "Matte_Steel", baseColor: SIMD4(0.42, 0.42, 0.44, 1), metallic: 0.70, roughness: 0.36, emissive: .zero, packedTextureData: nil)
        ]

        let sampleMods = [
            ModifierDiagnostic(objectName: "Gyro_Knot_Core", modifierName: "Subdivision", modifierType: "Subsurf"),
            ModifierDiagnostic(objectName: "Gyro_Knot_Core", modifierName: "WeightedNormal", modifierType: "WeightedNormal")
        ]

        let objects = [
            SceneObjectNode(name: "Gyro_Knot_Core", collectionName: "Hero_Asset", kind: .mesh, transform: matrix_identity_float4x4, meshAssetIndex: 0, materialIndex: 0, isVisible: true, modifiers: sampleMods, location: SIMD3(0, 0, 0.14), rotationEulerDeg: .zero, scale: SIMD3(1, 1, 1)),
            SceneObjectNode(name: "Outer_Gimbal_Ring", collectionName: "Hero_Asset", kind: .mesh, transform: matrix_identity_float4x4, meshAssetIndex: 1, materialIndex: 1, isVisible: true, modifiers: [], location: SIMD3(0, 0, 0.12), rotationEulerDeg: SIMD3(27.5, 18.3, 0), scale: SIMD3(1, 1, 1)),
            SceneObjectNode(name: "Blender_Core_Orb", collectionName: "Hero_Asset", kind: .mesh, transform: matrix_identity_float4x4, meshAssetIndex: 2, materialIndex: 2, isVisible: true, modifiers: [], location: SIMD3(0, 0, 0.14), rotationEulerDeg: .zero, scale: SIMD3(1, 1, 1)),
            SceneObjectNode(name: "Pedestal_Ring", collectionName: "Hero_Asset", kind: .mesh, transform: matrix_identity_float4x4, meshAssetIndex: 3, materialIndex: 3, isVisible: true, modifiers: [], location: SIMD3(0, 0, -0.96), rotationEulerDeg: .zero, scale: SIMD3(1, 1, 1)),
            SceneObjectNode(name: "Studio_Cam_01", collectionName: "Studio_Rig", kind: .camera, transform: matrix_identity_float4x4, meshAssetIndex: nil, materialIndex: 0, isVisible: true, modifiers: [], location: SIMD3(3.2, -3.5, 1.8), rotationEulerDeg: SIMD3(68, 0, 42), scale: SIMD3(1, 1, 1))
        ]

        let cameras = [
            CameraAsset(name: "Studio_Cam_01", position: SIMD3(3.0, -3.4, 1.6), target: SIMD3(0, 0, 0.05), fovDegrees: 40)
        ]

        let meta = BlendFileMetadata(
            fileName: "studio_gyro_demo.blend",
            fileSizeBytes: 1_420_000,
            blenderVersion: "4.3",
            compressionKind: "Built-In Demo",
            pointerSize: 8,
            isLargeFormat50: false,
            cappedByRAMTier: false,
            texturesSkippedFor4GB: false
        )

        return ParsedBlendScene(
            metadata: meta,
            meshes: [knotMesh, gimbalMesh, orbMesh, pedestalMesh],
            materials: materials,
            objects: objects,
            cameras: cameras,
            unappliedModifiers: sampleMods,
            embeddedThumbnailRGBA: nil,
            sceneBoundsMin: SIMD3(-1.35, -1.35, -1.0),
            sceneBoundsMax: SIMD3(1.35, 1.35, 1.0)
        )
    }

    private static func buildParametricMesh(
        name: String,
        uSteps: Int,
        vSteps: Int,
        materialIndex: Int,
        surface: (Float, Float) -> SIMD3<Float>
    ) -> MeshAsset {
        var grid = Array(repeating: Array(repeating: SIMD3<Float>.zero, count: vSteps + 1), count: uSteps + 1)
        for iu in 0...uSteps {
            let u = (Float(iu) / Float(uSteps)) * .pi * 2.0
            for iv in 0...vSteps {
                let v = (Float(iv) / Float(vSteps)) * .pi * 2.0
                grid[iu][iv] = surface(u, v)
            }
        }

        var verts: [PackedVertex] = []
        verts.reserveCapacity((uSteps + 1) * (vSteps + 1))
        var bMin = SIMD3<Float>(repeating: Float.greatestFiniteMagnitude)
        var bMax = SIMD3<Float>(repeating: -Float.greatestFiniteMagnitude)

        for iu in 0...uSteps {
            for iv in 0...vSteps {
                let p0 = grid[iu][iv]
                let pu = grid[(iu + 1) % uSteps][iv]
                let pv = grid[iu][(iv + 1) % vSteps]
                let rawN = simd_cross(pu - p0, pv - p0)
                let len = simd_length(rawN)
                let n = len > 1e-6 ? (rawN / len) : SIMD3<Float>(0, 0, 1)
                let uv = SIMD2<Float>(Float(iu) / Float(uSteps), Float(iv) / Float(vSteps))
                verts.append(PackedVertex(position: p0, normal: n, uv: uv))
                bMin = simd_min(bMin, p0)
                bMax = simd_max(bMax, p0)
            }
        }

        var indices: [UInt32] = []
        indices.reserveCapacity(uSteps * vSteps * 6)
        let rowStride = vSteps + 1
        for iu in 0..<uSteps {
            for iv in 0..<vSteps {
                let a = UInt32(iu * rowStride + iv)
                let b = UInt32((iu + 1) * rowStride + iv)
                let c = UInt32((iu + 1) * rowStride + (iv + 1))
                let d = UInt32(iu * rowStride + (iv + 1))
                indices.append(a); indices.append(b); indices.append(c)
                indices.append(a); indices.append(c); indices.append(d)
            }
        }

        return MeshAsset(
            sourcePointer: UInt64(name.hashValue & 0x7FFF_FFFF),
            name: name,
            vertices: verts,
            indices: indices,
            boundsMin: bMin,
            boundsMax: bMax,
            defaultMaterialIndex: materialIndex
        )
    }
}
