import Foundation
import Metal
import MetalKit
import QuartzCore
import ImageIO
import simd

struct FrameUniforms {
    var viewProjMatrix: simd_float4x4
    var cameraPos: SIMD4<Float>
    var renderFlags: SIMD4<Float>
}

struct ObjectUniforms {
    var modelMatrix: simd_float4x4
    var normalMatrix: simd_float4x4
    var baseColor: SIMD4<Float>
    var pbrParams: SIMD4<Float>
    var emissive: SIMD4<Float>
}

struct GridVertex {
    var pos: SIMD3<Float>
    var color: SIMD4<Float>
}

struct GPUMeshBuffer {
    let vertexBuffer: MTLBuffer
    let indexBuffer: MTLBuffer
    let indexType: MTLIndexType
    let indexCount: Int
}

final class MetalRenderer: NSObject, MTKViewDelegate, ObservableObject {
    let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private let backdropPipeline: MTLRenderPipelineState
    private let gridPipeline: MTLRenderPipelineState
    private let meshPipeline: MTLRenderPipelineState
    private let wireOverlayPipeline: MTLRenderPipelineState
    private let depthState: MTLDepthStencilState
    private let depthNoWriteState: MTLDepthStencilState
    private let textureSampler: MTLSamplerState
    private let fallbackTexture: MTLTexture

    private var gridBuffer: MTLBuffer?
    private var gridVertexCount: Int = 0
    private var gpuMeshes: [GPUMeshBuffer?] = []
    private var materialTextures: [Int: MTLTexture] = [:]

    // Camera state (Z-up Blender coordinate system)
    @Published var cameraYaw: Float = -0.62
    @Published var cameraPitch: Float = 0.34
    @Published var cameraDistance: Float = 4.6
    @Published var cameraTarget: SIMD3<Float> = SIMD3<Float>(0, 0, 0.05)
    @Published var currentFPS: Int = 60

    var scene: ParsedBlendScene
    var settings: ViewerSettings
    var selectedObjectID: UUID?

    private var frameCount: Int = 0
    private var lastFPSCheck: CFTimeInterval = CACurrentMediaTime()

    init?(scene: ParsedBlendScene, settings: ViewerSettings) {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue(),
              let library = dev.makeDefaultLibrary() else {
            return nil
        }

        self.device = dev
        self.commandQueue = queue
        self.scene = scene
        self.settings = settings

        // Vertex descriptor matching PackedVertex (24 bytes stride)
        let vDesc = MTLVertexDescriptor()
        vDesc.attributes[0].format = .float3
        vDesc.attributes[0].offset = 0
        vDesc.attributes[0].bufferIndex = 0
        vDesc.attributes[1].format = .half4
        vDesc.attributes[1].offset = 12
        vDesc.attributes[1].bufferIndex = 0
        vDesc.attributes[2].format = .half2
        vDesc.attributes[2].offset = 20
        vDesc.attributes[2].bufferIndex = 0
        vDesc.layouts[0].stride = MemoryLayout<PackedVertex>.stride
        vDesc.layouts[0].stepRate = 1
        vDesc.layouts[0].stepFunction = .perVertex

        let sampleCount = settings.effectiveTier.defaultMSAA

        // 1. Backdrop Pipeline
        let bgDesc = MTLRenderPipelineDescriptor()
        bgDesc.vertexFunction = library.makeFunction(name: "backdropVertex")
        bgDesc.fragmentFunction = library.makeFunction(name: "backdropFragment")
        bgDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        bgDesc.depthAttachmentPixelFormat = .depth32Float
        bgDesc.rasterSampleCount = sampleCount

        // 2. Grid Pipeline
        let gridDesc = MTLRenderPipelineDescriptor()
        gridDesc.vertexFunction = library.makeFunction(name: "gridVertex")
        gridDesc.fragmentFunction = library.makeFunction(name: "gridFragment")
        gridDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        gridDesc.colorAttachments[0].isBlendingEnabled = true
        gridDesc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        gridDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        gridDesc.depthAttachmentPixelFormat = .depth32Float
        gridDesc.rasterSampleCount = sampleCount

        // 3. Main Mesh Pipeline
        let meshDesc = MTLRenderPipelineDescriptor()
        meshDesc.vertexFunction = library.makeFunction(name: "meshVertex")
        meshDesc.fragmentFunction = library.makeFunction(name: "meshFragment")
        meshDesc.vertexDescriptor = vDesc
        meshDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        meshDesc.depthAttachmentPixelFormat = .depth32Float
        meshDesc.rasterSampleCount = sampleCount

        // 4. Wireframe Overlay Pipeline
        let wireDesc = MTLRenderPipelineDescriptor()
        wireDesc.vertexFunction = library.makeFunction(name: "meshVertex")
        wireDesc.fragmentFunction = library.makeFunction(name: "wireOverlayFragment")
        wireDesc.vertexDescriptor = vDesc
        wireDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
        wireDesc.colorAttachments[0].isBlendingEnabled = true
        wireDesc.colorAttachments[0].sourceRGBBlendFactor = .sourceAlpha
        wireDesc.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        wireDesc.depthAttachmentPixelFormat = .depth32Float
        wireDesc.rasterSampleCount = sampleCount

        do {
            self.backdropPipeline = try dev.makeRenderPipelineState(descriptor: bgDesc)
            self.gridPipeline = try dev.makeRenderPipelineState(descriptor: gridDesc)
            self.meshPipeline = try dev.makeRenderPipelineState(descriptor: meshDesc)
            self.wireOverlayPipeline = try dev.makeRenderPipelineState(descriptor: wireDesc)
        } catch {
            return nil
        }

        let dsDesc = MTLDepthStencilDescriptor()
        dsDesc.depthCompareFunction = .lessEqual
        dsDesc.isDepthWriteEnabled = true
        self.depthState = dev.makeDepthStencilState(descriptor: dsDesc)!

        let dsNoWrite = MTLDepthStencilDescriptor()
        dsNoWrite.depthCompareFunction = .always
        dsNoWrite.isDepthWriteEnabled = false
        self.depthNoWriteState = dev.makeDepthStencilState(descriptor: dsNoWrite)!

        let sampDesc = MTLSamplerDescriptor()
        sampDesc.minFilter = .linear
        sampDesc.magFilter = .linear
        sampDesc.mipFilter = .linear
        sampDesc.sAddressMode = .repeat
        sampDesc.tAddressMode = .repeat
        self.textureSampler = dev.makeSamplerState(descriptor: sampDesc)!

        // 1x1 white fallback texture
        let texDesc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm, width: 1, height: 1, mipmapped: false)
        let tex = dev.makeTexture(descriptor: texDesc)!
        var white: [UInt8] = [255, 255, 255, 255]
        tex.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &white, bytesPerRow: 4)
        self.fallbackTexture = tex

        super.init()
        buildFloorGrid(floorZ: -1.05)
        uploadSceneToGPU(scene)
        frameEntireScene()
    }

    // MARK: - GPU Upload & Memory Management

    func uploadSceneToGPU(_ newScene: ParsedBlendScene) {
        self.scene = newScene
        self.gpuMeshes.removeAll()
        self.materialTextures.removeAll()

        for mesh in newScene.meshes {
            guard !mesh.vertices.isEmpty, !mesh.indices.isEmpty else {
                gpuMeshes.append(nil)
                continue
            }
            let vSize = mesh.vertices.count * MemoryLayout<PackedVertex>.stride
            guard let vBuf = device.makeBuffer(bytes: mesh.vertices, length: vSize, options: .storageModeShared) else {
                gpuMeshes.append(nil)
                continue
            }

            // Use compact 16-bit index buffers whenever vertex count <= 65,535
            if mesh.uses16BitIndices {
                let idx16 = mesh.indices.map { UInt16($0) }
                let iSize = idx16.count * MemoryLayout<UInt16>.stride
                if let iBuf = device.makeBuffer(bytes: idx16, length: iSize, options: .storageModeShared) {
                    gpuMeshes.append(GPUMeshBuffer(vertexBuffer: vBuf, indexBuffer: iBuf, indexType: .uint16, indexCount: idx16.count))
                } else {
                    gpuMeshes.append(nil)
                }
            } else {
                let iSize = mesh.indices.count * MemoryLayout<UInt32>.stride
                if let iBuf = device.makeBuffer(bytes: mesh.indices, length: iSize, options: .storageModeShared) {
                    gpuMeshes.append(GPUMeshBuffer(vertexBuffer: vBuf, indexBuffer: iBuf, indexType: .uint32, indexCount: mesh.indices.count))
                } else {
                    gpuMeshes.append(nil)
                }
            }
        }

        // Decode packed textures respecting RAM tier max texture cap
        let maxDim = settings.maxTextureResolution
        if maxDim > 0 {
            for (idx, mat) in newScene.materials.enumerated() {
                if let rawData = mat.packedTextureData,
                   let mtlTex = decodeDownscaledTexture(data: rawData, maxPixelDimension: maxDim) {
                    materialTextures[idx] = mtlTex
                }
            }
        }

        buildFloorGrid(floorZ: min(-1.05, newScene.sceneBoundsMin.z - 0.05))
        RAMTierManager.shared.refreshMetrics()
    }

    func evictTexturesForMemoryWarning() {
        materialTextures.removeAll()
        if settings.autoEvictTexturesOnWarning {
            settings.shadingMode = .solid
        }
        RAMTierManager.shared.refreshMetrics()
    }

    private func decodeDownscaledTexture(data: Data, maxPixelDimension: Int) -> MTLTexture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelDimension,
            kCGImageSourceCreateThumbnailWithTransform: true
        ]
        guard let cgImg = CGImageSourceCreateThumbnailAtIndex(source, 0, opts as CFDictionary) else { return nil }
        let loader = MTKTextureLoader(device: device)
        return try? loader.newTexture(cgImage: cgImg, options: [
            .SRGB: false,
            .generateMipmaps: true,
            .textureStorageMode: MTLStorageMode.private.rawValue
        ])
    }

    private func buildFloorGrid(floorZ: Float) {
        var verts: [GridVertex] = []
        let range = 10
        let step: Float = 0.65
        let minorCol = SIMD4<Float>(1.0, 1.0, 1.0, 0.075)
        let axisCol  = SIMD4<Float>(1.0, 1.0, 1.0, 0.24)
        let xAccent  = SIMD4<Float>(0.918, 0.463, 0.0, 0.55) // Subtle Blender orange X axis

        for i in -range...range {
            let coord = Float(i) * step
            let half = Float(range) * step
            // Parallel to Y
            let colY = (i == 0) ? axisCol : minorCol
            verts.append(GridVertex(pos: SIMD3(coord, -half, floorZ), color: colY))
            verts.append(GridVertex(pos: SIMD3(coord,  half, floorZ), color: colY))
            // Parallel to X
            let colX = (i == 0) ? xAccent : minorCol
            verts.append(GridVertex(pos: SIMD3(-half, coord, floorZ), color: colX))
            verts.append(GridVertex(pos: SIMD3( half, coord, floorZ), color: colX))
        }

        gridVertexCount = verts.count
        gridBuffer = device.makeBuffer(
            bytes: verts,
            length: verts.count * MemoryLayout<GridVertex>.stride,
            options: .storageModeShared
        )
    }

    // MARK: - Camera Controls

    func frameEntireScene() {
        cameraTarget = scene.sceneCenter
        cameraDistance = max(1.8, scene.sceneRadius * 2.85)
        cameraYaw = -0.62
        cameraPitch = 0.34
    }

    func applyCamera(_ cam: CameraAsset) {
        cameraTarget = cam.target
        let diff = cam.position - cam.target
        cameraDistance = max(0.8, simd_length(diff))
        cameraYaw = atan2(diff.y, diff.x)
        let horiz = max(0.001, hypot(diff.x, diff.y))
        cameraPitch = atan2(diff.z, horiz)
    }

    func snapToAxis(_ axis: String) {
        switch axis {
        case "X": cameraYaw = 0; cameraPitch = 0.02
        case "Y": cameraYaw = -.pi / 2; cameraPitch = 0.02
        case "Z": cameraYaw = 0; cameraPitch = 1.48
        default: frameEntireScene()
        }
    }

    func orbit(deltaX: Float, deltaY: Float) {
        let sens = Float(settings.orbitSensitivity) * 0.0075
        cameraYaw -= deltaX * sens
        cameraPitch += deltaY * sens
        if settings.orbitStyle == .turntable {
            cameraPitch = max(-1.48, min(1.48, cameraPitch))
        }
    }

    func pan(deltaX: Float, deltaY: Float) {
        let speed = cameraDistance * 0.0018
        let right = SIMD3<Float>(-sin(cameraYaw), cos(cameraYaw), 0)
        let up = SIMD3<Float>(
            -cos(cameraYaw) * sin(cameraPitch),
            -sin(cameraYaw) * sin(cameraPitch),
            cos(cameraPitch)
        )
        cameraTarget -= right * (deltaX * speed)
        cameraTarget += up * (deltaY * speed)
    }

    func zoom(scale: Float) {
        let factor = settings.invertZoom ? scale : (1.0 / max(0.05, scale))
        cameraDistance = max(0.4, min(120.0, cameraDistance * factor))
    }

    private func computeCameraPosition() -> SIMD3<Float> {
        let x = cameraDistance * cos(cameraPitch) * cos(cameraYaw)
        let y = cameraDistance * cos(cameraPitch) * sin(cameraYaw)
        let z = cameraDistance * sin(cameraPitch)
        return cameraTarget + SIMD3<Float>(x, y, z)
    }

    // MARK: - MTKViewDelegate

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    func draw(in view: MTKView) {
        // Track FPS
        frameCount += 1
        let now = CACurrentMediaTime()
        if now - lastFPSCheck >= 0.75 {
            let fps = Int(round(Double(frameCount) / (now - lastFPSCheck)))
            frameCount = 0
            lastFPSCheck = now
            DispatchQueue.main.async { [weak self] in
                self?.currentFPS = fps
            }
        }

        guard let rpd = view.currentRenderPassDescriptor,
              let drawable = view.currentDrawable,
              let cmdBuf = commandQueue.makeCommandBuffer(),
              let encoder = cmdBuf.makeRenderCommandEncoder(descriptor: rpd) else {
            return
        }

        let aspect = Float(max(1.0, view.drawableSize.width) / max(1.0, view.drawableSize.height))
        let eye = computeCameraPosition()
        let viewMat = Self.lookAt(eye: eye, target: cameraTarget, up: SIMD3<Float>(0, 0, 1))
        let projMat = Self.perspective(fovY: 42.0 * .pi / 180.0, aspect: aspect, nearZ: 0.05, farZ: 300.0)

        let modeFloat: Float = {
            switch settings.shadingMode {
            case .wireframe: return 0.0
            case .solid: return 1.0
            case .material: return 2.0
            }
        }()

        var frameUniforms = FrameUniforms(
            viewProjMatrix: projMat * viewMat,
            cameraPos: SIMD4<Float>(eye.x, eye.y, eye.z, Float(settings.environmentIntensity)),
            renderFlags: SIMD4<Float>(modeFloat, Float(settings.matCapPreset.rawValue), Float(settings.wireframeOpacity), Float(now))
        )

        // 1. Neutral Monochrome Studio Backdrop
        encoder.setRenderPipelineState(backdropPipeline)
        encoder.setDepthStencilState(depthNoWriteState)
        encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)

        // 2. Floor Grid
        encoder.setDepthStencilState(depthState)
        if settings.showGridAndAxes, let gBuf = gridBuffer, gridVertexCount > 0 {
            encoder.setRenderPipelineState(gridPipeline)
            encoder.setVertexBuffer(gBuf, offset: 0, index: 0)
            encoder.setVertexBytes(&frameUniforms, length: MemoryLayout<FrameUniforms>.stride, index: 1)
            encoder.drawPrimitives(type: .line, vertexStart: 0, vertexCount: gridVertexCount)
        }

        // 3. Draw Scene Objects
        encoder.setCullMode(settings.backfaceCulling ? .back : .none)
        encoder.setFrontFacing(.counterClockwise)
        encoder.setRenderPipelineState(meshPipeline)
        encoder.setTriangleFillMode(settings.shadingMode == .wireframe ? .lines : .fill)
        encoder.setVertexBytes(&frameUniforms, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        encoder.setFragmentBytes(&frameUniforms, length: MemoryLayout<FrameUniforms>.stride, index: 1)
        encoder.setFragmentSamplerState(textureSampler, index: 0)

        for obj in scene.objects {
            guard obj.isVisible,
                  let meshIdx = obj.meshAssetIndex,
                  meshIdx < gpuMeshes.count,
                  let gpuMesh = gpuMeshes[meshIdx] else { continue }

            let mat = obj.materialIndex < scene.materials.count ? scene.materials[obj.materialIndex] : scene.materials[0]
            let tex = materialTextures[obj.materialIndex]
            let isSelected: Float = (selectedObjectID == obj.id) ? 1.0 : 0.0

            let normalMat = obj.transform.inverse.transpose
            var objUniforms = ObjectUniforms(
                modelMatrix: obj.transform,
                normalMatrix: normalMat,
                baseColor: mat.baseColor,
                pbrParams: SIMD4<Float>(mat.metallic, mat.roughness, tex != nil ? 1.0 : 0.0, isSelected),
                emissive: SIMD4<Float>(mat.emissive.x, mat.emissive.y, mat.emissive.z, 0)
            )

            encoder.setVertexBuffer(gpuMesh.vertexBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&objUniforms, length: MemoryLayout<ObjectUniforms>.stride, index: 2)
            encoder.setFragmentBytes(&objUniforms, length: MemoryLayout<ObjectUniforms>.stride, index: 2)
            encoder.setFragmentTexture(tex ?? fallbackTexture, index: 0)

            encoder.drawIndexedPrimitives(
                type: .triangle,
                indexCount: gpuMesh.indexCount,
                indexType: gpuMesh.indexType,
                indexBuffer: gpuMesh.indexBuffer,
                indexBufferOffset: 0
            )
        }

        // 4. Optional Wireframe Overlay Pass (when in Solid or Material mode)
        if settings.wireframeOverlay && settings.shadingMode != .wireframe {
            encoder.setRenderPipelineState(wireOverlayPipeline)
            encoder.setTriangleFillMode(.lines)
            encoder.setDepthBias(-1.5, slopeScale: -1.5, clamp: 0)
            for obj in scene.objects {
                guard obj.isVisible,
                      let meshIdx = obj.meshAssetIndex,
                      meshIdx < gpuMeshes.count,
                      let gpuMesh = gpuMeshes[meshIdx] else { continue }
                let isSelected: Float = (selectedObjectID == obj.id) ? 1.0 : 0.0
                var objUniforms = ObjectUniforms(
                    modelMatrix: obj.transform,
                    normalMatrix: obj.transform.inverse.transpose,
                    baseColor: .one,
                    pbrParams: SIMD4<Float>(0, 0, 0, isSelected),
                    emissive: .zero
                )
                encoder.setVertexBuffer(gpuMesh.vertexBuffer, offset: 0, index: 0)
                encoder.setVertexBytes(&objUniforms, length: MemoryLayout<ObjectUniforms>.stride, index: 2)
                encoder.setFragmentBytes(&objUniforms, length: MemoryLayout<ObjectUniforms>.stride, index: 2)
                encoder.drawIndexedPrimitives(
                    type: .triangle,
                    indexCount: gpuMesh.indexCount,
                    indexType: gpuMesh.indexType,
                    indexBuffer: gpuMesh.indexBuffer,
                    indexBufferOffset: 0
                )
            }
            encoder.setDepthBias(0, slopeScale: 0, clamp: 0)
        }

        encoder.endEncoding()
        cmdBuf.present(drawable)
        cmdBuf.commit()
    }

    // MARK: - Matrix Math

    static func lookAt(eye: SIMD3<Float>, target: SIMD3<Float>, up: SIMD3<Float>) -> simd_float4x4 {
        let z = simd_normalize(eye - target)
        let x = simd_normalize(simd_cross(up, z))
        let y = simd_cross(z, x)
        return simd_float4x4(
            SIMD4<Float>(x.x, y.x, z.x, 0),
            SIMD4<Float>(x.y, y.y, z.y, 0),
            SIMD4<Float>(x.z, y.z, z.z, 0),
            SIMD4<Float>(-simd_dot(x, eye), -simd_dot(y, eye), -simd_dot(z, eye), 1)
        )
    }

    static func perspective(fovY: Float, aspect: Float, nearZ: Float, farZ: Float) -> simd_float4x4 {
        let yScale = 1.0 / tan(fovY * 0.5)
        let xScale = yScale / aspect
        let zRange = farZ - nearZ
        let zScale = -(farZ) / zRange
        let wzScale = -(farZ * nearZ) / zRange
        return simd_float4x4(
            SIMD4<Float>(xScale, 0, 0, 0),
            SIMD4<Float>(0, yScale, 0, 0),
            SIMD4<Float>(0, 0, zScale, -1),
            SIMD4<Float>(0, 0, wzScale, 0)
        )
    }
}
