import Metal
import QuartzCore
import simd
import UIKit

/// Metal 3D 物理曲面翻页着色器的 Uniform 内存布局（与 `PageCurlShaders.metal` 中 `PageCurlUniforms` 严格对齐）。
struct MetalPageCurlUniforms {
    var viewportSize: SIMD2<Float>
    var axisOrigin: SIMD2<Float>
    var axisNormal: SIMD2<Float>
    var radius: Float
    var fraction: Float
    var isDarkPaper: Float
    var padding: Float
    var paperBackColor: SIMD4<Float>
}

/// 纯几何计算器：根据翻页进度 `fraction` 与手指纵向锚点 `anchorY` 生成物理卷页柱面轴线与曲率参数。
enum MetalPageCurlGeometry {
    static func makeUniforms(
        pageSize: CGSize,
        fraction rawFraction: CGFloat,
        anchorY rawAnchorY: CGFloat,
        paperBackColor: SIMD4<Float>,
        isDarkPaper: Bool
    ) -> MetalPageCurlUniforms {
        let width = max(pageSize.width, 1)
        let height = max(pageSize.height, 1)
        let fraction = min(max(rawFraction, 0), 1)
        let anchorY = min(max(rawAnchorY, 0.08), 0.92)

        // Dynamic cylinder radius grows smoothly mid-turn and tapers cleanly at start/end.
        let arcLift = sin(fraction * .pi)
        let baseRadius = min(max(width * 0.10, 26), 54)
        let radius = max(10, baseRadius * (0.35 + 0.75 * arcLift))
        let piR = .pi * radius

        // Fold axis travels across the entire page including the cylinder wrap allowance
        // so fraction == 0 keeps the front page completely flat and fraction == 1 fully clears it.
        let travelStart = width + radius * 0.25
        let travelEnd = -(piR + radius * 0.65)
        let foldX = travelStart + (travelEnd - travelStart) * fraction

        // Corner-tracked conical peel tilt: dragging near top/bottom tilts axis up to ~16° mid-turn.
        let normalizedOffsetY = anchorY - 0.5
        let maxTiltRadians: CGFloat = 0.28 // ~16 deg
        let tilt = normalizedOffsetY * maxTiltRadians * arcLift

        // axisNormal points from the uncurled front side toward the revealed next-page side (+X tilted by `tilt`).
        let nx = cos(tilt)
        let ny = sin(tilt)

        return MetalPageCurlUniforms(
            viewportSize: SIMD2<Float>(Float(width), Float(height)),
            axisOrigin: SIMD2<Float>(Float(foldX), Float(height * anchorY)),
            axisNormal: SIMD2<Float>(Float(nx), Float(ny)),
            radius: Float(radius),
            fraction: Float(fraction),
            isDarkPaper: isDarkPaper ? 1.0 : 0.0,
            padding: 0,
            paperBackColor: paperBackColor
        )
    }
}

/// 全局共享的 Metal 翻页渲染管线状态（按需懒加载，避免每次翻页重复编译管线）。
@MainActor
final class MetalPageCurlPipeline {
    private static var cached: MetalPageCurlPipeline?
    private static var didAttemptCreate = false

    static var isAvailable: Bool {
        !ProcessInfo.processInfo.isLowPowerModeEnabled && current() != nil
    }

    static func current() -> MetalPageCurlPipeline? {
        guard !ProcessInfo.processInfo.isLowPowerModeEnabled else { return nil }
        if let cached { return cached }
        guard !didAttemptCreate else { return nil }
        didAttemptCreate = true
        let created = MetalPageCurlPipeline()
        cached = created
        return created
    }

    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let pipelineState: MTLRenderPipelineState

    private init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue() else {
            return nil
        }

        let library: MTLLibrary?
        if let defaultLib = device.makeDefaultLibrary(),
           defaultLib.makeFunction(name: "pageCurlVertex") != nil,
           defaultLib.makeFunction(name: "pageCurlFragment") != nil {
            library = defaultLib
        } else {
            library = nil
        }

        guard let library,
              let vertexFn = library.makeFunction(name: "pageCurlVertex"),
              let fragmentFn = library.makeFunction(name: "pageCurlFragment") else {
            return nil
        }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertexFn
        descriptor.fragmentFunction = fragmentFn
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm

        guard let state = try? device.makeRenderPipelineState(descriptor: descriptor) else {
            return nil
        }

        self.device = device
        self.commandQueue = commandQueue
        self.pipelineState = state
    }
}

/// 基于 `CAMetalLayer` 的真 3D 物理曲面翻页执行器（仅在翻页期间按帧渲染，静止时 0 GPU 占用，结束即刻释放纹理）。
@MainActor
final class MetalPageCurlRig: ReaderPageCurlRigProtocol {
    private let pipeline: MetalPageCurlPipeline
    private let hostView: UIView
    private let metalLayer: CAMetalLayer
    private var frontTexture: MTLTexture?
    private var underTexture: MTLTexture?
    private let pageSize: CGSize
    private let isDarkPaper: Bool
    private let paperBackColor: SIMD4<Float>
    private(set) var currentAnchorY: CGFloat = 0.5

    init?(in cover: UIView, frontPage: UIImageView, underPage: UIImageView, paperColor: UIColor) {
        guard let pipeline = MetalPageCurlPipeline.current(),
              let frontImage = frontPage.image,
              let underImage = underPage.image,
              cover.bounds.width > 1,
              cover.bounds.height > 1 else {
            return nil
        }

        let scale = min(max(cover.window?.screen.scale ?? UIScreen.main.scale, 1), 3)
        guard let frontTex = Self.makeTexture(from: frontImage, device: pipeline.device),
              let underTex = Self.makeTexture(from: underImage, device: pipeline.device) else {
            return nil
        }

        self.pipeline = pipeline
        self.frontTexture = frontTex
        self.underTexture = underTex
        self.pageSize = cover.bounds.size

        let resolvedPaper = paperColor.resolvedColor(with: cover.traitCollection)
        var r: CGFloat = 1, g: CGFloat = 1, b: CGFloat = 1, a: CGFloat = 1
        resolvedPaper.getRed(&r, green: &g, blue: &b, alpha: &a)
        let dark = (0.2126 * r + 0.7152 * g + 0.0722 * b) < 0.38
        self.isDarkPaper = dark
        if dark {
            let lift: CGFloat = 0.11
            self.paperBackColor = SIMD4<Float>(
                Float(r + (1 - r) * lift),
                Float(g + (1 - g) * lift),
                Float(b + (1 - b) * lift),
                1
            )
        } else {
            let shade: CGFloat = 0.95
            self.paperBackColor = SIMD4<Float>(Float(r * shade), Float(g * shade), Float(b * shade), 1)
        }

        let container = UIView(frame: cover.bounds)
        container.isUserInteractionEnabled = false
        let layer = CAMetalLayer()
        layer.device = pipeline.device
        layer.pixelFormat = .bgra8Unorm
        layer.framebufferOnly = true
        layer.contentsScale = scale
        layer.frame = container.bounds
        layer.drawableSize = CGSize(width: cover.bounds.width * scale, height: cover.bounds.height * scale)
        layer.presentsWithTransaction = false
        container.layer.addSublayer(layer)
        cover.addSubview(container)

        self.hostView = container
        self.metalLayer = layer
    }

    func layout(fraction rawFraction: CGFloat, anchorY: CGFloat? = nil) {
        if let anchorY, anchorY.isFinite {
            currentAnchorY = min(max(anchorY, 0.08), 0.92)
        }
        guard let frontTexture,
              let underTexture,
              let drawable = metalLayer.nextDrawable(),
              let commandBuffer = pipeline.commandQueue.makeCommandBuffer() else {
            return
        }

        var uniforms = MetalPageCurlGeometry.makeUniforms(
            pageSize: pageSize,
            fraction: rawFraction,
            anchorY: currentAnchorY,
            paperBackColor: paperBackColor,
            isDarkPaper: isDarkPaper
        )

        let passDescriptor = MTLRenderPassDescriptor()
        passDescriptor.colorAttachments[0].texture = drawable.texture
        passDescriptor.colorAttachments[0].loadAction = .dontCare
        passDescriptor.colorAttachments[0].storeAction = .store

        guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDescriptor) else { return }
        encoder.setRenderPipelineState(pipeline.pipelineState)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<MetalPageCurlUniforms>.stride, index: 0)
        encoder.setFragmentTexture(frontTexture, index: 0)
        encoder.setFragmentTexture(underTexture, index: 1)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()

        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    func teardown() {
        frontTexture = nil
        underTexture = nil
        metalLayer.removeFromSuperlayer()
        hostView.removeFromSuperview()
    }

    private static func makeTexture(from image: UIImage, device: MTLDevice) -> MTLTexture? {
        guard let cgImage = image.cgImage else { return nil }
        let width = cgImage.width
        let height = cgImage.height
        guard width > 0, height > 0 else { return nil }

        let bytesPerRow = width * 4
        var pixelData = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
        guard let ctx = CGContext(
            data: &pixelData,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: bitmapInfo
        ) else {
            return nil
        }
        ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let descriptor = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .bgra8Unorm,
            width: width,
            height: height,
            mipmapped: false
        )
        descriptor.usage = .shaderRead
        guard let texture = device.makeTexture(descriptor: descriptor) else { return nil }
        texture.replace(
            region: MTLRegionMake2D(0, 0, width, height),
            mipmapLevel: 0,
            withBytes: pixelData,
            bytesPerRow: bytesPerRow
        )
        return texture
    }
}
