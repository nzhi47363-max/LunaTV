import SwiftUI
import AVFoundation
import Metal
import MetalKit
import CoreVideo

/// 跨平台 Apple Metal 原生 AI 超分渲染器（内置 Anime4K-v3.2-Upscale-CNN-x2-(M) 8 层卷积神经网络）
/// 零拷贝从硬件解码器读取 CVPixelBuffer -> Metal Compute 8 层 CNN 推理 -> 2 倍超分渲染到 MTKView。
final class MetalEnhancerRenderer: NSObject, MTKViewDelegate {
    private let device: MTLDevice
    private let commandQueue: MTLCommandQueue
    private var textureCache: CVMetalTextureCache?

    private let layerPipelines: [MTLComputePipelineState]
    private let overlayPipeline: MTLComputePipelineState
    private let renderPipeline: MTLRenderPipelineState

    // 中间特征图缓存（分辨率变化时自动重建）
    private var cachedWidth: Int = 0
    private var cachedHeight: Int = 0
    private var featTextures: [MTLTexture] = []
    private var outputTexture: MTLTexture?

    weak var videoOutput: AVPlayerItemVideoOutput?
    var mode: EnhanceMode = .balanced

    init?(mtkView: MTKView) {
        guard let dev = MTLCreateSystemDefaultDevice(),
              let queue = dev.makeCommandQueue() else {
            return nil
        }

        let library: MTLLibrary
        do {
            library = try dev.makeLibrary(source: Anime4KCNNModel.metalSource, options: nil)
        } catch {
            print("Failed to compile Anime4K Metal CNN library: \(error)")
            return nil
        }

        do {
            var pipes: [MTLComputePipelineState] = []
            for i in 0..<8 {
                guard let fn = library.makeFunction(name: "cnn_layer\(i)") else {
                    print("Missing Metal function cnn_layer\(i)")
                    return nil
                }
                pipes.append(try dev.makeComputePipelineState(function: fn))
            }
            guard let overlayFn = library.makeFunction(name: "cnn_upscale_overlay"),
                  let vertFn = library.makeFunction(name: "fullscreen_vert"),
                  let fragFn = library.makeFunction(name: "fullscreen_frag") else {
                return nil
            }
            self.layerPipelines = pipes
            self.overlayPipeline = try dev.makeComputePipelineState(function: overlayFn)

            let rDesc = MTLRenderPipelineDescriptor()
            rDesc.vertexFunction = vertFn
            rDesc.fragmentFunction = fragFn
            rDesc.colorAttachments[0].pixelFormat = .bgra8Unorm
            self.renderPipeline = try dev.makeRenderPipelineState(descriptor: rDesc)
        } catch {
            print("Failed to create Metal CNN pipelines: \(error)")
            return nil
        }

        self.device = dev
        self.commandQueue = queue
        super.init()

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, dev, nil, &cache)
        self.textureCache = cache

        mtkView.device = dev
        mtkView.framebufferOnly = true
        mtkView.colorPixelFormat = .bgra8Unorm
        mtkView.preferredFramesPerSecond = 60
        mtkView.enableSetNeedsDisplay = false
        mtkView.isPaused = false
        mtkView.delegate = self
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    private func ensureTextures(width: Int, height: Int) -> Bool {
        if cachedWidth == width && cachedHeight == height && featTextures.count == 8 && outputTexture != nil {
            return true
        }
        let featDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: width,
            height: height,
            mipmapped: false
        )
        featDesc.usage = [.shaderRead, .shaderWrite]
        featDesc.storageMode = .private

        var feats: [MTLTexture] = []
        for _ in 0..<8 {
            guard let t = device.makeTexture(descriptor: featDesc) else { return false }
            feats.append(t)
        }

        let outW = min(width * 2, 3840)
        let outH = min(height * 2, 2160)
        let outDesc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .rgba16Float,
            width: outW,
            height: outH,
            mipmapped: false
        )
        outDesc.usage = [.shaderRead, .shaderWrite]
        outDesc.storageMode = .private
        guard let outTex = device.makeTexture(descriptor: outDesc) else { return false }

        featTextures = feats
        outputTexture = outTex
        cachedWidth = width
        cachedHeight = height
        return true
    }

    func draw(in view: MTKView) {
        guard let output = videoOutput,
              let cache = textureCache,
              let drawable = view.currentDrawable,
              let renderPassDesc = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer() else {
            return
        }

        let itemTime = output.itemTime(forHostTime: CACurrentMediaTime())
        guard output.hasNewPixelBuffer(forItemTime: itemTime),
              let pixelBuffer = output.copyPixelBuffer(forItemTime: itemTime, itemTimeForDisplay: nil) else {
            return
        }

        let w = CVPixelBufferGetWidth(pixelBuffer)
        let h = CVPixelBufferGetHeight(pixelBuffer)
        guard w > 0, h > 0 else { return }

        var cvTex: CVMetalTexture?
        let status = CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault,
            cache,
            pixelBuffer,
            nil,
            .bgra8Unorm,
            w,
            h,
            0,
            &cvTex
        )
        guard status == kCVReturnSuccess,
              let unwrappedCvTex = cvTex,
              let inputTexture = CVMetalTextureGetTexture(unwrappedCvTex) else {
            return
        }

        var displayTexture: MTLTexture = inputTexture

        if mode != .off && ensureTextures(width: w, height: h), let outTex = outputTexture {
            if let compute = commandBuffer.makeComputeCommandEncoder() {
                let tg = MTLSize(width: 8, height: 8, depth: 1)
                let gridBase = MTLSize(width: (w + 7) / 8, height: (h + 7) / 8, depth: 1)

                // Layer 0: MAIN -> feat[0]
                compute.setComputePipelineState(layerPipelines[0])
                compute.setTexture(inputTexture, index: 0)
                compute.setTexture(featTextures[0], index: 1)
                compute.dispatchThreadgroups(gridBase, threadsPerThreadgroup: tg)

                // Layers 1..6: feat[i-1] -> feat[i]
                for i in 1..<7 {
                    compute.setComputePipelineState(layerPipelines[i])
                    compute.setTexture(featTextures[i - 1], index: 0)
                    compute.setTexture(featTextures[i], index: 1)
                    compute.dispatchThreadgroups(gridBase, threadsPerThreadgroup: tg)
                }

                // Layer 7: concat(feat[0..6]) -> feat[7]
                compute.setComputePipelineState(layerPipelines[7])
                for i in 0..<7 {
                    compute.setTexture(featTextures[i], index: i)
                }
                compute.setTexture(featTextures[7], index: 7)
                compute.dispatchThreadgroups(gridBase, threadsPerThreadgroup: tg)

                // Pass 8: DepthToSpace 2x + Residual Overlay -> outTex
                var strength: Float = (mode == .strong) ? 1.35 : 1.0
                let gridOut = MTLSize(width: (outTex.width + 7) / 8, height: (outTex.height + 7) / 8, depth: 1)
                compute.setComputePipelineState(overlayPipeline)
                compute.setTexture(inputTexture, index: 0)
                compute.setTexture(featTextures[7], index: 1)
                compute.setTexture(outTex, index: 2)
                compute.setBytes(&strength, length: MemoryLayout<Float>.size, index: 0)
                compute.dispatchThreadgroups(gridOut, threadsPerThreadgroup: tg)

                compute.endEncoding()
                displayTexture = outTex
            }
        }

        // Compute aspect-fit rect in normalized UV space
        let dw = max(Float(view.drawableSize.width), 1)
        let dh = max(Float(view.drawableSize.height), 1)
        let videoAspect = Float(displayTexture.width) / max(Float(displayTexture.height), 1)
        let viewAspect = dw / dh
        var rect: SIMD4<Float>
        if viewAspect > videoAspect {
            let rw = videoAspect / viewAspect
            rect = SIMD4<Float>((1 - rw) * 0.5, 0, rw, 1)
        } else {
            let rh = viewAspect / videoAspect
            rect = SIMD4<Float>(0, (1 - rh) * 0.5, 1, rh)
        }

        if let render = commandBuffer.makeRenderCommandEncoder(descriptor: renderPassDesc) {
            render.setRenderPipelineState(renderPipeline)
            render.setFragmentTexture(displayTexture, index: 0)
            render.setFragmentBytes(&rect, length: MemoryLayout<SIMD4<Float>>.size, index: 0)
            render.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 6)
            render.endEncoding()
        }

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

#if os(macOS)
struct MetalEnhancedPlayerView: NSViewRepresentable {
    let videoOutput: AVPlayerItemVideoOutput?
    let mode: EnhanceMode

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> MTKView {
        let view = MTKView()
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.coordinator.renderer = MetalEnhancerRenderer(mtkView: view)
        context.coordinator.renderer?.videoOutput = videoOutput
        context.coordinator.renderer?.mode = mode
        return view
    }

    func updateNSView(_ nsView: MTKView, context: Context) {
        context.coordinator.renderer?.videoOutput = videoOutput
        context.coordinator.renderer?.mode = mode
    }

    final class Coordinator {
        var renderer: MetalEnhancerRenderer?
    }
}
#else
struct MetalEnhancedPlayerView: UIViewRepresentable {
    let videoOutput: AVPlayerItemVideoOutput?
    let mode: EnhanceMode

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> MTKView {
        let view = MTKView()
        view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
        context.coordinator.renderer = MetalEnhancerRenderer(mtkView: view)
        context.coordinator.renderer?.videoOutput = videoOutput
        context.coordinator.renderer?.mode = mode
        return view
    }

    func updateUIView(_ uiView: MTKView, context: Context) {
        context.coordinator.renderer?.videoOutput = videoOutput
        context.coordinator.renderer?.mode = mode
    }

    final class Coordinator {
        var renderer: MetalEnhancerRenderer?
    }
}
#endif
