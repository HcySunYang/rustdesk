import Cocoa
import CoreVideo
import FlutterMacOS
import Metal
import QuartzCore

/// Positive 64-bit routing flag distinguishing native macOS Metal Canvas handles (bit 62 = 1)
/// from legacy `FlutterTexture` handles (bit 62 = 0). Must match `VIBE_METAL_CANVAS_HANDLE_BIT`
/// in `libs/scrap/src/common/macos_vt.rs`.
let VIBE_METAL_CANVAS_HANDLE_BIT: UInt64 = UInt64(1) << 62

/// Mask for the sequence component of handles (bits 0..60) so neither bit 62 nor sign bit 63
/// can ever be touched by rollover.
let VIBE_HANDLE_SEQ_MASK: UInt64 = (UInt64(1) << 61) - 1

/// Telemetry snapshot for a native Metal Canvas session (consumed by E2a-4 diagnostics).
struct VibeMetalCanvasTelemetry {
    let handleId: UInt64
    let lastPresentDurationUs: UInt64
    let lastPixelFormat: OSType
    let pixelFormatName: String
    let presentedFrameCount: UInt64
    let isVisible: Bool
}

private enum VibeMetalScalingFilter: UInt32 {
    case bilinear = 0
    case bicubic = 1
}

private struct VibeMetalShaderOptions {
    var filter: VibeMetalScalingFilter = .bicubic
    var casStrength: Float = 0.0
}

private struct VibeMetalCanvasLayout {
    var viewportWidth: Float = 0.0
    var viewportHeight: Float = 0.0
    var contentOffsetX: Float = 0.0
    var contentOffsetY: Float = 0.0
    var contentWidth: Float = 0.0
    var contentHeight: Float = 0.0
    var physicalScale: Float = 1.0
    var backingScale: Float = 2.0
    var drawableWidth: Int = 0
    var drawableHeight: Int = 0
}

/// Exact binary match for `VibeMetalCanvasUniforms` in `VibeMetalCanvasShaders.metal` (56 bytes).
private struct VibeMetalCanvasUniforms {
    var viewportSize: SIMD2<Float>
    var contentOffset: SIMD2<Float>
    var contentSize: SIMD2<Float>
    var invContentPx: SIMD2<Float>
    var lumaTexSize: SIMD2<Float>
    var casStrength: Float
    var flags: UInt32
    var ycbcrMatrix: UInt32
    var gamutMode: UInt32
}

private let kShaderFlagOneToOne: UInt32  = 1 << 0
private let kShaderFlagBicubic: UInt32   = 1 << 1
private let kShaderFlagFullRange: UInt32 = 1 << 2

private let kMaxMetalTextureDimension: CGFloat = 16384.0

// #0E1320 (dark canvas background) in Display P3 to match `kLetterboxP3` in Metal shader.
private let kLetterboxClearColor = MTLClearColor(
    red: 0.058734,
    green: 0.073925,
    blue: 0.121546,
    alpha: 1.0
)

private final class VibeMetalSharedContext {
    let device: MTLDevice
    let commandQueue: MTLCommandQueue
    let pipelineNV12: MTLRenderPipelineState
    let pipelineBGRA: MTLRenderPipelineState

    private init(
        device: MTLDevice,
        commandQueue: MTLCommandQueue,
        pipelineNV12: MTLRenderPipelineState,
        pipelineBGRA: MTLRenderPipelineState
    ) {
        self.device = device
        self.commandQueue = commandQueue
        self.pipelineNV12 = pipelineNV12
        self.pipelineBGRA = pipelineBGRA
    }

    static func create() -> VibeMetalSharedContext? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue() else {
            NSLog("[VibeRemote] Metal device or command queue unavailable")
            return nil
        }

        let library: MTLLibrary
        if let defaultLib = device.makeDefaultLibrary() {
            library = defaultLib
        } else if let defaultLib = try? device.makeDefaultLibrary(bundle: Bundle.main) {
            library = defaultLib
        } else {
            NSLog("[VibeRemote] default.metallib unavailable for VibeMetalCanvas")
            return nil
        }

        guard let vertexFn = library.makeFunction(name: "vibeMetalCanvasVertex"),
              let fragNV12 = library.makeFunction(name: "vibeMetalCanvasFragmentNV12"),
              let fragBGRA = library.makeFunction(name: "vibeMetalCanvasFragmentBGRA") else {
            NSLog("[VibeRemote] Missing VibeMetalCanvas shader functions in default.metallib")
            return nil
        }

        let nv12Desc = MTLRenderPipelineDescriptor()
        nv12Desc.label = "VibeMetalCanvas.NV12"
        nv12Desc.vertexFunction = vertexFn
        nv12Desc.fragmentFunction = fragNV12
        nv12Desc.colorAttachments[0].pixelFormat = .bgra8Unorm

        let bgraDesc = MTLRenderPipelineDescriptor()
        bgraDesc.label = "VibeMetalCanvas.BGRA"
        bgraDesc.vertexFunction = vertexFn
        bgraDesc.fragmentFunction = fragBGRA
        bgraDesc.colorAttachments[0].pixelFormat = .bgra8Unorm

        do {
            let pNV12 = try device.makeRenderPipelineState(descriptor: nv12Desc)
            let pBGRA = try device.makeRenderPipelineState(descriptor: bgraDesc)
            return VibeMetalSharedContext(
                device: device,
                commandQueue: commandQueue,
                pipelineNV12: pNV12,
                pipelineBGRA: pBGRA
            )
        } catch {
            NSLog("[VibeRemote] Failed to create Metal render pipelines: %@", error.localizedDescription)
            return nil
        }
    }
}

/// Layer-hosted AppKit underlay view backed directly by a Display P3 `CAMetalLayer`.
/// Always returns `nil` from `hitTest(_:)` so all pointer/keyboard/drag events pass
/// transparently to the sibling `FlutterView` above it.
final class VibeMetalCanvasHostView: NSView {
    private let metalDevice: MTLDevice
    private(set) var metalLayerRef: CAMetalLayer!

    /// Invoked on the main thread whenever drawable dimensions or backing scale change.
    var onDrawableMetricsChanged: ((Int, Int, CGFloat) -> Void)?
    /// Suppresses intermediate callback notifications while `updateLayout` sets frame + uniforms atomically.
    var suppressMetricsCallback = false

    init(frame frameRect: NSRect, device: MTLDevice) {
        self.metalDevice = device
        super.init(frame: frameRect)
        self.wantsLayer = true
        self.layerContentsRedrawPolicy = .duringViewResize
        self.translatesAutoresizingMaskIntoConstraints = true
        self.autoresizingMask = []
        if let ml = self.layer as? CAMetalLayer {
            self.metalLayerRef = ml
        } else {
            let ml = makeConfiguredMetalLayer()
            self.layer = ml
            self.metalLayerRef = ml
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("VibeMetalCanvasHostView does not support NSCoder")
    }

    override func makeBackingLayer() -> CALayer {
        let ml = makeConfiguredMetalLayer()
        self.metalLayerRef = ml
        return ml
    }

    private func makeConfiguredMetalLayer() -> CAMetalLayer {
        let layer = CAMetalLayer()
        layer.device = metalDevice
        layer.pixelFormat = .bgra8Unorm
        if let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) {
            layer.colorspace = displayP3
            layer.backgroundColor = CGColor(
                colorSpace: displayP3,
                components: [0.058734, 0.073925, 0.121546, 1.0]
            )
        }
        layer.framebufferOnly = true
        layer.displaySyncEnabled = true
        layer.presentsWithTransaction = false
        layer.isOpaque = true
        layer.allowsNextDrawableTimeout = true
        layer.contentsGravity = .resize
        layer.contentsScale = resolvedBackingScale()
        return layer
    }

    override var isOpaque: Bool { true }

    override var acceptsFirstResponder: Bool { false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        return nil
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        syncDrawableMetrics(notify: true)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        syncDrawableMetrics(notify: true)
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        syncDrawableMetrics(notify: true)
    }

    override func layout() {
        super.layout()
        syncDrawableMetrics(notify: false)
    }

    private func resolvedBackingScale() -> CGFloat {
        let raw = window?.backingScaleFactor
            ?? NSScreen.main?.backingScaleFactor
            ?? 2.0
        guard raw.isFinite && raw > 0.0 else {
            return 2.0
        }
        return min(max(raw, 1.0), 4.0)
    }

    @discardableResult
    func syncDrawableMetrics(notify: Bool) -> (width: Int, height: Int, scale: CGFloat) {
        assert(Thread.isMainThread, "syncDrawableMetrics must run on the main thread")
        let scale = resolvedBackingScale()
        let bw = bounds.size.width
        let bh = bounds.size.height

        let pixelW: Int
        let pixelH: Int
        if bw.isFinite && bh.isFinite && bw >= 1.0 && bh >= 1.0 {
            let clampedW = min(max(round(bw * scale), 1.0), kMaxMetalTextureDimension)
            let clampedH = min(max(round(bh * scale), 1.0), kMaxMetalTextureDimension)
            pixelW = Int(clampedW)
            pixelH = Int(clampedH)
        } else {
            pixelW = 0
            pixelH = 0
        }

        if let ml = metalLayerRef {
            var changed = false
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            if abs(ml.contentsScale - scale) > 0.001 {
                ml.contentsScale = scale
                changed = true
            }
            let targetSize = CGSize(width: CGFloat(pixelW), height: CGFloat(pixelH))
            if pixelW >= 1 && pixelH >= 1 {
                if abs(ml.drawableSize.width - targetSize.width) > 0.5 ||
                   abs(ml.drawableSize.height - targetSize.height) > 0.5 {
                    ml.drawableSize = targetSize
                    changed = true
                }
            }
            CATransaction.commit()
            if notify && changed && !suppressMetricsCallback {
                onDrawableMetricsChanged?(pixelW, pixelH, scale)
            }
        }
        return (pixelW, pixelH, scale)
    }
}

private final class VibeMetalCanvasSession {
    let handleId: UInt64
    let windowKey: ObjectIdentifier
    let hostView: VibeMetalCanvasHostView

    private let context: VibeMetalSharedContext
    private let metalLayer: CAMetalLayer
    private let renderQueue: DispatchQueue
    /// Accessed exclusively on `renderQueue` (destroyed on `renderQueue` after invalidation).
    private var textureCache: CVMetalTextureCache?

    /// Protects ONLY lightweight state & latest-frame slots.
    /// NEVER held across Metal encoding, `nextDrawable()`, `CVMetalTextureCache`, or main-thread calls.
    private let stateLock = NSLock()
    private var invalidated = false
    private var visible = false
    private var awaitingInitialLayout = true
    private var renderScheduled = false
    private var pendingFrame: CVPixelBuffer?
    private var latestFrame: CVPixelBuffer?
    private var layout = VibeMetalCanvasLayout()
    private var shaderOptions = VibeMetalShaderOptions()

    // Telemetry scalars updated in GPU completion handler under `stateLock`.
    private var lastPresentDurationUs: UInt64 = 0
    private var lastPixelFormat: OSType = 0
    private var presentedFrameCount: UInt64 = 0

    init?(
        handleId: UInt64,
        windowKey: ObjectIdentifier,
        context: VibeMetalSharedContext
    ) {
        assert(Thread.isMainThread, "VibeMetalCanvasSession.init must run on the main thread")
        var cacheOut: CVMetalTextureCache?
        let cacheStatus = CVMetalTextureCacheCreate(
            kCFAllocatorDefault,
            nil,
            context.device,
            nil,
            &cacheOut
        )
        guard cacheStatus == kCVReturnSuccess, let cache = cacheOut else {
            NSLog("[VibeRemote] CVMetalTextureCacheCreate failed: %d", Int32(cacheStatus))
            return nil
        }

        let hostView = VibeMetalCanvasHostView(frame: .zero, device: context.device)
        hostView.isHidden = true

        self.handleId = handleId
        self.windowKey = windowKey
        self.context = context
        self.hostView = hostView
        self.metalLayer = hostView.metalLayerRef
        self.textureCache = cache
        self.renderQueue = DispatchQueue(
            label: "com.viberemote.metal.render.\(handleId & VIBE_HANDLE_SEQ_MASK)",
            qos: .userInteractive
        )

        hostView.onDrawableMetricsChanged = { [weak self] pixelW, pixelH, scale in
            self?.handleDrawableMetricsChanged(
                drawableWidth: pixelW,
                drawableHeight: pixelH,
                backingScale: scale
            )
        }
    }

    var shouldKeepWindowTransparent: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return !invalidated && (visible || awaitingInitialLayout)
    }

    func setFrame(_ pixelBuffer: CVPixelBuffer) -> Bool {
        stateLock.lock()
        if invalidated {
            stateLock.unlock()
            return false
        }
        pendingFrame = pixelBuffer
        latestFrame = pixelBuffer
        let shouldSchedule = visible && !renderScheduled
        if shouldSchedule {
            renderScheduled = true
        }
        stateLock.unlock()

        if shouldSchedule {
            renderQueue.async { [weak self] in
                self?.drainAndRender()
            }
        }
        return true
    }

    func applyLayout(
        visible: Bool,
        viewportWidth: Double,
        viewportHeight: Double,
        contentOffsetX: Double,
        contentOffsetY: Double,
        contentWidth: Double,
        contentHeight: Double,
        physicalScale: Double,
        drawableWidth: Int,
        drawableHeight: Int,
        backingScale: CGFloat
    ) {
        stateLock.lock()
        if invalidated {
            stateLock.unlock()
            return
        }
        self.awaitingInitialLayout = false
        self.visible = visible
        if visible {
            self.layout.viewportWidth = Float(viewportWidth)
            self.layout.viewportHeight = Float(viewportHeight)
            self.layout.contentOffsetX = Float(contentOffsetX)
            self.layout.contentOffsetY = Float(contentOffsetY)
            self.layout.contentWidth = Float(contentWidth)
            self.layout.contentHeight = Float(contentHeight)
            self.layout.physicalScale = Float(physicalScale)
            self.layout.backingScale = Float(backingScale)
            self.layout.drawableWidth = drawableWidth
            self.layout.drawableHeight = drawableHeight
        } else {
            self.pendingFrame = nil
        }
        let shouldRedraw = visible && (self.pendingFrame != nil || self.latestFrame != nil) && !self.renderScheduled
        if shouldRedraw {
            self.renderScheduled = true
        }
        stateLock.unlock()

        if shouldRedraw {
            renderQueue.async { [weak self] in
                self?.drainAndRender()
            }
        }
    }

    func applyShaderOptions(filter: VibeMetalScalingFilter?, casStrength: Float?) {
        stateLock.lock()
        if invalidated {
            stateLock.unlock()
            return
        }
        if let f = filter {
            self.shaderOptions.filter = f
        }
        if let cas = casStrength {
            self.shaderOptions.casStrength = min(max(cas, 0.0), 0.5)
        }
        let shouldRedraw = self.visible && (self.pendingFrame != nil || self.latestFrame != nil) && !self.renderScheduled
        if shouldRedraw {
            self.renderScheduled = true
        }
        stateLock.unlock()

        if shouldRedraw {
            renderQueue.async { [weak self] in
                self?.drainAndRender()
            }
        }
    }

    private func handleDrawableMetricsChanged(
        drawableWidth: Int,
        drawableHeight: Int,
        backingScale: CGFloat
    ) {
        stateLock.lock()
        if invalidated {
            stateLock.unlock()
            return
        }
        self.layout.drawableWidth = drawableWidth
        self.layout.drawableHeight = drawableHeight
        self.layout.backingScale = Float(backingScale)
        let shouldRedraw = self.visible
            && drawableWidth >= 1
            && drawableHeight >= 1
            && (self.pendingFrame != nil || self.latestFrame != nil)
            && !self.renderScheduled
        if shouldRedraw {
            self.renderScheduled = true
        }
        stateLock.unlock()

        if shouldRedraw {
            renderQueue.async { [weak self] in
                self?.drainAndRender()
            }
        }
    }

    func invalidate() {
        stateLock.lock()
        if invalidated {
            stateLock.unlock()
            return
        }
        invalidated = true
        visible = false
        awaitingInitialLayout = false
        pendingFrame = nil
        latestFrame = nil
        stateLock.unlock()

        // Flush and drop CVMetalTextureCache strictly on the serial render queue.
        renderQueue.async { [self] in
            if let cache = self.textureCache {
                CVMetalTextureCacheFlush(cache, 0)
                self.textureCache = nil
            }
        }
    }

    func telemetrySnapshot() -> VibeMetalCanvasTelemetry {
        stateLock.lock()
        defer { stateLock.unlock() }
        return VibeMetalCanvasTelemetry(
            handleId: handleId,
            lastPresentDurationUs: lastPresentDurationUs,
            lastPixelFormat: lastPixelFormat,
            pixelFormatName: Self.formatName(for: lastPixelFormat),
            presentedFrameCount: presentedFrameCount,
            isVisible: visible && !invalidated
        )
    }

    private static func formatName(for fmt: OSType) -> String {
        switch fmt {
        case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange:
            return "420v"
        case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange:
            return "420f"
        case kCVPixelFormatType_32BGRA:
            return "BGRA"
        case 0:
            return "none"
        default:
            return String(format: "0x%08x", fmt)
        }
    }

    private static func resolveYCbCrMatrix(for pixelBuffer: CVPixelBuffer) -> UInt32 {
        guard let value = CVBufferCopyAttachment(
            pixelBuffer,
            kCVImageBufferYCbCrMatrixKey,
            nil
        ) else {
            return 0 // ITU_R_709_2 default
        }
        guard CFGetTypeID(value) == CFStringGetTypeID() else {
            return 0
        }
        let str = value as! CFString
        if CFEqual(str, kCVImageBufferYCbCrMatrix_ITU_R_601_4) {
            return 1
        }
        if CFEqual(str, kCVImageBufferYCbCrMatrix_ITU_R_2020) {
            return 2
        }
        return 0 // ITU_R_709_2
    }

    private static func resolveGamutMode(for pixelBuffer: CVPixelBuffer) -> UInt32 {
        guard let value = CVBufferCopyAttachment(
            pixelBuffer,
            kCVImageBufferColorPrimariesKey,
            nil
        ) else {
            return 1 // Untagged defaults to sRGB/Rec.709 -> Display P3 conversion
        }
        guard CFGetTypeID(value) == CFStringGetTypeID() else {
            return 1
        }
        let str = value as! CFString
        if CFEqual(str, kCVImageBufferColorPrimaries_P3_D65) {
            return 0 // Display P3 direct passthrough
        }
        if CFEqual(str, kCVImageBufferColorPrimaries_ITU_R_2020) {
            return 2 // BT.2020 -> Display P3
        }
        return 1 // Rec.709 / sRGB -> Display P3
    }

    private func drainAndRender() {
        autoreleasepool {
            stateLock.lock()
            renderScheduled = false
            if invalidated || !visible {
                pendingFrame = nil
                stateLock.unlock()
                return
            }
            guard let frame = pendingFrame ?? latestFrame else {
                stateLock.unlock()
                return
            }
            pendingFrame = nil
            let currentLayout = self.layout
            let currentOptions = self.shaderOptions
            stateLock.unlock()

            guard let cache = self.textureCache else {
                return
            }
            guard currentLayout.drawableWidth >= 1,
                  currentLayout.drawableHeight >= 1,
                  currentLayout.viewportWidth >= 1.0,
                  currentLayout.viewportHeight >= 1.0,
                  currentLayout.contentWidth >= 1.0,
                  currentLayout.contentHeight >= 1.0 else {
                return
            }

            let startNs = DispatchTime.now().uptimeNanoseconds
            let pixelFormat = CVPixelBufferGetPixelFormatType(frame)

            let isNV12Video = (pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
            let isNV12Full = (pixelFormat == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)
            let isBGRA = (pixelFormat == kCVPixelFormatType_32BGRA)
            guard isNV12Video || isNV12Full || isBGRA else {
                return
            }

            var retainedCvTextures: [CVMetalTexture] = []
            retainedCvTextures.reserveCapacity(2)
            let tex0: MTLTexture
            let tex1: MTLTexture?
            let lumaW: Float
            let lumaH: Float

            if isNV12Video || isNV12Full {
                let yW = CVPixelBufferGetWidthOfPlane(frame, 0)
                let yH = CVPixelBufferGetHeightOfPlane(frame, 0)
                let uvW = CVPixelBufferGetWidthOfPlane(frame, 1)
                let uvH = CVPixelBufferGetHeightOfPlane(frame, 1)
                guard yW > 0, yH > 0, uvW > 0, uvH > 0 else {
                    return
                }

                var cvY: CVMetalTexture?
                let sY = CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault,
                    cache,
                    frame,
                    nil,
                    .r8Unorm,
                    yW,
                    yH,
                    0,
                    &cvY
                )
                guard sY == kCVReturnSuccess,
                      let unwrappedCvY = cvY,
                      let mtlY = CVMetalTextureGetTexture(unwrappedCvY) else {
                    return
                }

                var cvUV: CVMetalTexture?
                let sUV = CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault,
                    cache,
                    frame,
                    nil,
                    .rg8Unorm,
                    uvW,
                    uvH,
                    1,
                    &cvUV
                )
                guard sUV == kCVReturnSuccess,
                      let unwrappedCvUV = cvUV,
                      let mtlUV = CVMetalTextureGetTexture(unwrappedCvUV) else {
                    return
                }

                retainedCvTextures.append(unwrappedCvY)
                retainedCvTextures.append(unwrappedCvUV)
                tex0 = mtlY
                tex1 = mtlUV
                lumaW = Float(yW)
                lumaH = Float(yH)
            } else {
                let w = CVPixelBufferGetWidth(frame)
                let h = CVPixelBufferGetHeight(frame)
                guard w > 0, h > 0 else {
                    return
                }

                var cvBGRA: CVMetalTexture?
                let sBGRA = CVMetalTextureCacheCreateTextureFromImage(
                    kCFAllocatorDefault,
                    cache,
                    frame,
                    nil,
                    .bgra8Unorm,
                    w,
                    h,
                    0,
                    &cvBGRA
                )
                guard sBGRA == kCVReturnSuccess,
                      let unwrappedCvBGRA = cvBGRA,
                      let mtlBGRA = CVMetalTextureGetTexture(unwrappedCvBGRA) else {
                    return
                }

                retainedCvTextures.append(unwrappedCvBGRA)
                tex0 = mtlBGRA
                tex1 = nil
                lumaW = Float(w)
                lumaH = Float(h)
            }

            // Reclaim idle unreferenced texture cache entries (in-flight entries remain retained).
            CVMetalTextureCacheFlush(cache, 0)

            guard let drawable = metalLayer.nextDrawable() else {
                return
            }
            guard drawable.texture.width >= 1, drawable.texture.height >= 1 else {
                return
            }
            guard let commandBuffer = context.commandQueue.makeCommandBuffer() else {
                return
            }

            let passDesc = MTLRenderPassDescriptor()
            passDesc.colorAttachments[0].texture = drawable.texture
            passDesc.colorAttachments[0].loadAction = .clear
            passDesc.colorAttachments[0].storeAction = .store
            passDesc.colorAttachments[0].clearColor = kLetterboxClearColor

            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDesc) else {
                return
            }

            let isOneToOne = currentLayout.physicalScale >= 0.999
                && currentLayout.physicalScale <= 1.001
            var flags: UInt32 = 0
            if isOneToOne {
                flags |= kShaderFlagOneToOne
            }
            if currentOptions.filter == .bicubic {
                flags |= kShaderFlagBicubic
            }
            if isNV12Full {
                flags |= kShaderFlagFullRange
            }

            let backingScale = max(currentLayout.backingScale, 1.0)
            let contentPxW = max(currentLayout.contentWidth * backingScale, 1.0)
            let contentPxH = max(currentLayout.contentHeight * backingScale, 1.0)

            var uniforms = VibeMetalCanvasUniforms(
                viewportSize: SIMD2<Float>(currentLayout.viewportWidth, currentLayout.viewportHeight),
                contentOffset: SIMD2<Float>(currentLayout.contentOffsetX, currentLayout.contentOffsetY),
                contentSize: SIMD2<Float>(currentLayout.contentWidth, currentLayout.contentHeight),
                invContentPx: SIMD2<Float>(1.0 / contentPxW, 1.0 / contentPxH),
                lumaTexSize: SIMD2<Float>(lumaW, lumaH),
                casStrength: isOneToOne ? 0.0 : currentOptions.casStrength,
                flags: flags,
                ycbcrMatrix: isBGRA ? 0 : Self.resolveYCbCrMatrix(for: frame),
                gamutMode: Self.resolveGamutMode(for: frame)
            )

            encoder.setViewport(MTLViewport(
                originX: 0.0,
                originY: 0.0,
                width: Double(drawable.texture.width),
                height: Double(drawable.texture.height),
                znear: 0.0,
                zfar: 1.0
            ))

            if let uvTex = tex1 {
                encoder.setRenderPipelineState(context.pipelineNV12)
                encoder.setFragmentTexture(tex0, index: 0)
                encoder.setFragmentTexture(uvTex, index: 1)
            } else {
                encoder.setRenderPipelineState(context.pipelineBGRA)
                encoder.setFragmentTexture(tex0, index: 0)
            }
            encoder.setFragmentBytes(
                &uniforms,
                length: MemoryLayout<VibeMetalCanvasUniforms>.stride,
                index: 0
            )
            encoder.drawPrimitives(type: .triangle, vertexStart: 0, vertexCount: 3)
            encoder.endEncoding()

            commandBuffer.present(drawable)

            // Hold CVPixelBuffer & CVMetalTexture references until GPU finishes reading IOSurface.
            let pinnedFrame = frame
            let pinnedTextures = retainedCvTextures
            commandBuffer.addCompletedHandler { [weak self] _ in
                withExtendedLifetime((pinnedFrame, pinnedTextures)) {
                    let endNs = DispatchTime.now().uptimeNanoseconds
                    let elapsedUs = endNs >= startNs ? (endNs - startNs) / 1_000 : 0
                    guard let self = self else { return }
                    self.stateLock.lock()
                    self.lastPresentDurationUs = elapsedUs
                    self.lastPixelFormat = pixelFormat
                    self.presentedFrameCount &+= 1
                    self.stateLock.unlock()
                }
            }

            commandBuffer.commit()
        }
    }
}

private final class VibeWindowMetalContext {
    weak var window: NSWindow?
    weak var flutterViewController: FlutterViewController?
    weak var flutterView: NSView?
    let savedSolidBackgroundColor: NSColor?
    var willCloseObserver: NSObjectProtocol?
    var canvasIds: Set<UInt64> = []
    private var currentlyClear = false

    init(
        window: NSWindow,
        flutterViewController: FlutterViewController,
        flutterView: NSView
    ) {
        self.window = window
        self.flutterViewController = flutterViewController
        self.flutterView = flutterView
        if let existing = flutterViewController.backgroundColor, existing.alphaComponent > 0.01 {
            self.savedSolidBackgroundColor = existing
        } else {
            self.savedSolidBackgroundColor = nil
        }
    }

    func setFlutterBackgroundTransparent(_ transparent: Bool) {
        assert(Thread.isMainThread, "setFlutterBackgroundTransparent must run on the main thread")
        guard let vc = flutterViewController else { return }
        if transparent {
            if !currentlyClear || (vc.backgroundColor?.alphaComponent ?? 1.0) > 0.01 {
                vc.backgroundColor = .clear
                currentlyClear = true
            }
        } else {
            if currentlyClear || (vc.backgroundColor?.alphaComponent ?? 0.0) <= 0.01 {
                let solidColor: NSColor
                if let saved = savedSolidBackgroundColor, saved.alphaComponent > 0.01 {
                    solidColor = saved
                } else if let winBg = window?.backgroundColor, winBg.alphaComponent > 0.01 {
                    solidColor = winBg
                } else {
                    solidColor = .black
                }
                vc.backgroundColor = solidColor
                currentlyClear = false
            }
        }
    }

    func removeCloseObserver() {
        if let obs = willCloseObserver {
            NotificationCenter.default.removeObserver(obs)
            willCloseObserver = nil
        }
    }
}

/// Manages macOS native `CAMetalLayer` canvas sessions across remote subwindows.
final class VibeMetalCanvasManager {
    static let shared = VibeMetalCanvasManager()

    private let lock = NSLock()
    private var sessions: [UInt64: VibeMetalCanvasSession] = [:]
    private var nextSeq: UInt64 = 1

    /// Main-thread-only shared Metal context & per-window AppKit bookkeeping.
    private var sharedContext: VibeMetalSharedContext?
    private var sharedContextAttempted = false
    private var windowContexts: [ObjectIdentifier: VibeWindowMetalContext] = [:]

    private init() {}

    // MARK: - Frame ingestion (decoder thread, lock-minimal)

    func setFrame(handleId: UInt64, pixelBufferPtr: UnsafeMutableRawPointer?) -> Bool {
        guard (handleId & VIBE_METAL_CANVAS_HANDLE_BIT) != 0,
              let rawPtr = pixelBufferPtr else {
            return false
        }
        lock.lock()
        let session = sessions[handleId]
        lock.unlock()
        guard let session = session else {
            return false
        }
        let pixelBuffer = Unmanaged<CVPixelBuffer>.fromOpaque(rawPtr).takeUnretainedValue()
        return session.setFrame(pixelBuffer)
    }

    // MARK: - Telemetry (any thread)

    func telemetry(for handleId: UInt64) -> VibeMetalCanvasTelemetry? {
        lock.lock()
        let session = sessions[handleId]
        lock.unlock()
        return session?.telemetrySnapshot()
    }

    func latestActiveTelemetry() -> VibeMetalCanvasTelemetry? {
        lock.lock()
        let allSessions = Array(sessions.values)
        lock.unlock()
        let snapshots = allSessions.map { $0.telemetrySnapshot() }
        if let visible = snapshots.first(where: { $0.isVisible && $0.presentedFrameCount > 0 }) {
            return visible
        }
        return snapshots.first(where: { $0.isVisible }) ?? snapshots.first
    }

    // MARK: - MethodChannel operations (main thread only)

    func createCanvas(registrar: FlutterPluginRegistrar) -> UInt64? {
        assert(Thread.isMainThread, "createCanvas must run on the main thread")
        guard let flutterView = registrar.view,
              let window = flutterView.window,
              let superview = flutterView.superview,
              let flutterVC = (registrar.viewController as? FlutterViewController)
                ?? (window.contentViewController as? FlutterViewController) else {
            return nil
        }

        guard let context = ensureSharedContext() else {
            return nil
        }

        let windowKey = ObjectIdentifier(window)
        let handleId = allocateHandleId()
        guard let session = VibeMetalCanvasSession(
            handleId: handleId,
            windowKey: windowKey,
            context: context
        ) else {
            return nil
        }

        // Insert underlay strictly below `flutterView` without replacing `window.contentViewController`.
        superview.addSubview(session.hostView, positioned: .below, relativeTo: flutterView)

        let winCtx: VibeWindowMetalContext
        if let existing = windowContexts[windowKey] {
            winCtx = existing
        } else {
            let created = VibeWindowMetalContext(
                window: window,
                flutterViewController: flutterVC,
                flutterView: flutterView
            )
            created.willCloseObserver = NotificationCenter.default.addObserver(
                forName: NSWindow.willCloseNotification,
                object: window,
                queue: .main
            ) { [weak self] _ in
                self?.destroyAll(forWindowKey: windowKey)
            }
            windowContexts[windowKey] = created
            winCtx = created
        }
        winCtx.canvasIds.insert(handleId)

        lock.lock()
        sessions[handleId] = session
        lock.unlock()

        syncWindowTransparency(forWindowKey: windowKey)
        return handleId
    }

    func updateLayout(arguments: [String: Any]?) -> Bool {
        assert(Thread.isMainThread, "updateLayout must run on the main thread")
        guard let args = arguments,
              let outputPtrNum = args["outputPtr"] as? NSNumber else {
            return false
        }
        let handleId = UInt64(bitPattern: outputPtrNum.int64Value)
        guard (handleId & VIBE_METAL_CANVAS_HANDLE_BIT) != 0 else {
            return false
        }

        lock.lock()
        let session = sessions[handleId]
        lock.unlock()
        guard let session = session else {
            return false
        }

        let visible = (args["visible"] as? Bool) ?? false

        func finiteDouble(_ key: String, default defaultValue: Double? = nil) -> Double? {
            guard let raw = args[key] else {
                return defaultValue
            }
            guard let num = raw as? NSNumber else {
                return nil
            }
            let v = num.doubleValue
            return v.isFinite ? v : nil
        }

        // Validate numeric inputs strictly to guard against NaN / Infinity.
        guard let x = finiteDouble("x", default: 0.0),
              let y = finiteDouble("y", default: 0.0),
              let width = finiteDouble("width", default: 0.0),
              let height = finiteDouble("height", default: 0.0),
              let viewportWidth = finiteDouble("viewportWidth", default: width),
              let viewportHeight = finiteDouble("viewportHeight", default: height),
              let contentOffsetX = finiteDouble("contentOffsetX", default: 0.0),
              let contentOffsetY = finiteDouble("contentOffsetY", default: 0.0),
              let contentWidth = finiteDouble("contentWidth", default: viewportWidth),
              let contentHeight = finiteDouble("contentHeight", default: viewportHeight),
              let rawPhysicalScale = finiteDouble("physicalScale", default: 1.0) else {
            hideSession(session)
            return false
        }

        if !visible ||
           width < 1.0 || height < 1.0 ||
           viewportWidth < 1.0 || viewportHeight < 1.0 ||
           contentWidth < 1.0 || contentHeight < 1.0 ||
           rawPhysicalScale <= 0.0 {
            hideSession(session)
            return true
        }

        let clampedScale = min(max(rawPhysicalScale, 0.05), 16.0)
        guard let winCtx = windowContexts[session.windowKey],
              let flutterView = winCtx.flutterView,
              let superview = flutterView.superview else {
            hideSession(session)
            return false
        }

        if session.hostView.superview !== superview {
            session.hostView.removeFromSuperview()
            superview.addSubview(session.hostView, positioned: .below, relativeTo: flutterView)
        }

        // Flip top-left Flutter view coordinates into AppKit container coordinates.
        let fvFrame = flutterView.frame
        let hostX = fvFrame.origin.x + CGFloat(x)
        let hostY: CGFloat
        if superview.isFlipped {
            hostY = fvFrame.origin.y + CGFloat(y)
        } else {
            hostY = fvFrame.maxY - CGFloat(y) - CGFloat(height)
        }
        let targetFrame = NSRect(
            x: hostX,
            y: hostY,
            width: CGFloat(width),
            height: CGFloat(height)
        )

        session.hostView.suppressMetricsCallback = true
        defer { session.hostView.suppressMetricsCallback = false }
        if abs(session.hostView.frame.origin.x - targetFrame.origin.x) > 0.01 ||
           abs(session.hostView.frame.origin.y - targetFrame.origin.y) > 0.01 ||
           abs(session.hostView.frame.size.width - targetFrame.size.width) > 0.01 ||
           abs(session.hostView.frame.size.height - targetFrame.size.height) > 0.01 {
            session.hostView.frame = targetFrame
        }
        if session.hostView.isHidden {
            session.hostView.isHidden = false
        }

        let metrics = session.hostView.syncDrawableMetrics(notify: false)
        session.applyLayout(
            visible: true,
            viewportWidth: viewportWidth,
            viewportHeight: viewportHeight,
            contentOffsetX: contentOffsetX,
            contentOffsetY: contentOffsetY,
            contentWidth: contentWidth,
            contentHeight: contentHeight,
            physicalScale: clampedScale,
            drawableWidth: metrics.width,
            drawableHeight: metrics.height,
            backingScale: metrics.scale
        )
        syncWindowTransparency(forWindowKey: session.windowKey)
        return true
    }

    func setShaderOptions(arguments: [String: Any]?) -> Bool {
        assert(Thread.isMainThread, "setShaderOptions must run on the main thread")
        guard let args = arguments,
              let outputPtrNum = args["outputPtr"] as? NSNumber else {
            return false
        }
        let handleId = UInt64(bitPattern: outputPtrNum.int64Value)
        guard (handleId & VIBE_METAL_CANVAS_HANDLE_BIT) != 0 else {
            return false
        }

        lock.lock()
        let session = sessions[handleId]
        lock.unlock()
        guard let session = session else {
            return false
        }

        var parsedFilter: VibeMetalScalingFilter?
        if let rawFilter = args["filter"] {
            guard let filterStr = rawFilter as? String else {
                return false
            }
            switch filterStr.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "bicubic":
                parsedFilter = .bicubic
            case "bilinear":
                parsedFilter = .bilinear
            default:
                return false
            }
        }

        var parsedCas: Float?
        if let rawCas = args["casStrength"] {
            guard let casNum = rawCas as? NSNumber else {
                return false
            }
            let casVal = casNum.doubleValue
            guard casVal.isFinite else {
                return false
            }
            parsedCas = Float(min(max(casVal, 0.0), 0.5))
        }

        session.applyShaderOptions(filter: parsedFilter, casStrength: parsedCas)
        return true
    }

    func destroyCanvas(arguments: [String: Any]?) -> Bool {
        assert(Thread.isMainThread, "destroyCanvas must run on the main thread")
        guard let args = arguments,
              let outputPtrNum = args["outputPtr"] as? NSNumber else {
            return false
        }
        let handleId = UInt64(bitPattern: outputPtrNum.int64Value)
        guard (handleId & VIBE_METAL_CANVAS_HANDLE_BIT) != 0 else {
            return false
        }

        lock.lock()
        let session = sessions.removeValue(forKey: handleId)
        lock.unlock()
        guard let session = session else {
            return false
        }

        session.invalidate()
        session.hostView.isHidden = true
        session.hostView.removeFromSuperview()

        let windowKey = session.windowKey
        if let winCtx = windowContexts[windowKey] {
            winCtx.canvasIds.remove(handleId)
            if winCtx.canvasIds.isEmpty {
                winCtx.setFlutterBackgroundTransparent(false)
                winCtx.removeCloseObserver()
                windowContexts.removeValue(forKey: windowKey)
            } else {
                syncWindowTransparency(forWindowKey: windowKey)
            }
        }
        return true
    }

    // MARK: - Private helpers (main thread)

    private func ensureSharedContext() -> VibeMetalSharedContext? {
        assert(Thread.isMainThread, "ensureSharedContext must run on the main thread")
        if let existing = sharedContext {
            return existing
        }
        if sharedContextAttempted {
            return nil
        }
        sharedContextAttempted = true
        sharedContext = VibeMetalSharedContext.create()
        return sharedContext
    }

    private func allocateHandleId() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        var seq = nextSeq & VIBE_HANDLE_SEQ_MASK
        if seq == 0 {
            seq = 1
        }
        nextSeq = (seq &+ 1) & VIBE_HANDLE_SEQ_MASK
        if nextSeq == 0 {
            nextSeq = 1
        }
        return VIBE_METAL_CANVAS_HANDLE_BIT | seq
    }

    private func hideSession(_ session: VibeMetalCanvasSession) {
        session.hostView.isHidden = true
        session.applyLayout(
            visible: false,
            viewportWidth: 0,
            viewportHeight: 0,
            contentOffsetX: 0,
            contentOffsetY: 0,
            contentWidth: 0,
            contentHeight: 0,
            physicalScale: 1.0,
            drawableWidth: 0,
            drawableHeight: 0,
            backingScale: 2.0
        )
        syncWindowTransparency(forWindowKey: session.windowKey)
    }

    private func syncWindowTransparency(forWindowKey windowKey: ObjectIdentifier) {
        assert(Thread.isMainThread, "syncWindowTransparency must run on the main thread")
        guard let winCtx = windowContexts[windowKey] else { return }
        lock.lock()
        let windowSessions = winCtx.canvasIds.compactMap { sessions[$0] }
        lock.unlock()
        let anyTransparent = windowSessions.contains { $0.shouldKeepWindowTransparent }
        winCtx.setFlutterBackgroundTransparent(anyTransparent)
    }

    private func destroyAll(forWindowKey windowKey: ObjectIdentifier) {
        assert(Thread.isMainThread, "destroyAll must run on the main thread")
        guard let winCtx = windowContexts.removeValue(forKey: windowKey) else {
            return
        }
        let ids = Array(winCtx.canvasIds)
        winCtx.canvasIds.removeAll()
        winCtx.removeCloseObserver()

        var removed: [VibeMetalCanvasSession] = []
        removed.reserveCapacity(ids.count)
        lock.lock()
        for id in ids {
            if let session = sessions.removeValue(forKey: id) {
                removed.append(session)
            }
        }
        lock.unlock()

        for session in removed {
            session.invalidate()
            session.hostView.isHidden = true
            session.hostView.removeFromSuperview()
        }
        winCtx.setFlutterBackgroundTransparent(false)
    }
}
