import CoreVideo
import Flutter
import Metal
import QuartzCore
import UIKit

/// Positive 64-bit routing flag distinguishing native iOS Metal Canvas handles (bit 62 = 1).
let VIBE_IOS_METAL_CANVAS_HANDLE_BIT: UInt64 = UInt64(1) << 62

/// Mask for the sequence component of handles (bits 0..60) so neither bit 62 nor sign bit 63
/// can ever be touched by rollover.
let VIBE_IOS_HANDLE_SEQ_MASK: UInt64 = (UInt64(1) << 61) - 1

/// Reserved PiP frame tap closure (consumed by IOS-8 `AVSampleBufferDisplayLayer`).
/// Invoked outside internal locks with a retained `CVPixelBuffer` even when backgrounded.
typealias VibeIosPipFrameTap = (_ handleId: UInt64, _ pixelBuffer: CVPixelBuffer) -> Void

/// Static C ABI callback registered into Rust Core via `vibe_ios_register_zerocopy_texture_cb`.
@_cdecl("VibeIosZeroCopyTextureSetFrame")
public func VibeIosZeroCopyTextureSetFrame(
    _ handleId: UInt64,
    _ cvPixelBuffer: UnsafeMutableRawPointer?
) -> Bool {
    return VibeIosMetalCanvasManager.shared.setFrame(
        handleId: handleId,
        pixelBufferPtr: cvPixelBuffer
    )
}

/// Telemetry snapshot for a native iOS Metal Canvas session (consumed by IOS-5 diagnostics).
struct VibeIosMetalCanvasTelemetry {
    let handleId: UInt64
    let lastPresentDurationUs: UInt64
    let lastPixelFormat: OSType
    let pixelFormatName: String
    let presentedFrameCount: UInt64
    let isVisible: Bool
}

private enum VibeIosMetalScalingFilter: UInt32 {
    case bilinear = 0
    case bicubic = 1
}

private struct VibeIosMetalShaderOptions {
    var filter: VibeIosMetalScalingFilter = .bicubic
    var casStrength: Float = 0.0
}

private struct VibeIosMetalCanvasLayout {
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

/// Exact binary match for `VibeIosMetalCanvasUniforms` in `VibeIosMetalCanvasShaders.metal` (56 bytes).
private struct VibeIosMetalCanvasUniforms {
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

private let kIosShaderFlagOneToOne: UInt32  = 1 << 0
private let kIosShaderFlagBicubic: UInt32   = 1 << 1
private let kIosShaderFlagFullRange: UInt32 = 1 << 2

private let kIosMaxMetalTextureDimension: CGFloat = 16384.0

// #0E1320 (dark canvas background) in Display P3 to match `kLetterboxP3` in Metal shader.
private let kIosLetterboxClearColor = MTLClearColor(
    red: 0.058734,
    green: 0.073925,
    blue: 0.121546,
    alpha: 1.0
)

private final class VibeIosMetalSharedContext {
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

    static func create() -> VibeIosMetalSharedContext? {
        guard let device = MTLCreateSystemDefaultDevice(),
              let commandQueue = device.makeCommandQueue() else {
            NSLog("[VibeRemote iOS] Metal device or command queue unavailable")
            return nil
        }

        let library: MTLLibrary
        if let defaultLib = device.makeDefaultLibrary() {
            library = defaultLib
        } else if let defaultLib = try? device.makeDefaultLibrary(bundle: Bundle.main) {
            library = defaultLib
        } else {
            NSLog("[VibeRemote iOS] default.metallib unavailable for VibeIosMetalCanvas")
            return nil
        }

        guard let vertexFn = library.makeFunction(name: "vibeIosMetalCanvasVertex"),
              let fragNV12 = library.makeFunction(name: "vibeIosMetalCanvasFragmentNV12"),
              let fragBGRA = library.makeFunction(name: "vibeIosMetalCanvasFragmentBGRA") else {
            NSLog("[VibeRemote iOS] Missing VibeIosMetalCanvas shader functions in default.metallib")
            return nil
        }

        let nv12Desc = MTLRenderPipelineDescriptor()
        nv12Desc.label = "VibeIosMetalCanvas.NV12"
        nv12Desc.vertexFunction = vertexFn
        nv12Desc.fragmentFunction = fragNV12
        nv12Desc.colorAttachments[0].pixelFormat = .bgra8Unorm

        let bgraDesc = MTLRenderPipelineDescriptor()
        bgraDesc.label = "VibeIosMetalCanvas.BGRA"
        bgraDesc.vertexFunction = vertexFn
        bgraDesc.fragmentFunction = fragBGRA
        bgraDesc.colorAttachments[0].pixelFormat = .bgra8Unorm

        do {
            let pNV12 = try device.makeRenderPipelineState(descriptor: nv12Desc)
            let pBGRA = try device.makeRenderPipelineState(descriptor: bgraDesc)
            return VibeIosMetalSharedContext(
                device: device,
                commandQueue: commandQueue,
                pipelineNV12: pNV12,
                pipelineBGRA: pBGRA
            )
        } catch {
            NSLog("[VibeRemote iOS] Failed to create Metal render pipelines: %@", error.localizedDescription)
            return nil
        }
    }
}

/// UIKit underlay view backed directly by a Display P3 `CAMetalLayer`.
/// `isUserInteractionEnabled = false` ensures all touch/gesture/pointer events pass
/// transparently to `FlutterView` above it.
final class VibeIosMetalCanvasHostView: UIView {
    override class var layerClass: AnyClass {
        CAMetalLayer.self
    }

    var metalLayer: CAMetalLayer {
        return layer as! CAMetalLayer
    }

    /// Invoked on the main thread whenever drawable dimensions or backing scale change.
    var onDrawableMetricsChanged: ((Int, Int, CGFloat) -> Void)?
    /// Suppresses intermediate callback notifications while `updateLayout` sets frame + uniforms atomically.
    var suppressMetricsCallback = false

    init(frame: CGRect, device: MTLDevice) {
        super.init(frame: frame)
        self.isOpaque = true
        self.isUserInteractionEnabled = false
        self.isHidden = true
        self.translatesAutoresizingMaskIntoConstraints = true
        self.autoresizingMask = []

        let ml = self.metalLayer
        ml.device = device
        ml.pixelFormat = .bgra8Unorm
        if let displayP3 = CGColorSpace(name: CGColorSpace.displayP3) {
            ml.colorspace = displayP3
            ml.backgroundColor = CGColor(
                colorSpace: displayP3,
                components: [0.058734, 0.073925, 0.121546, 1.0]
            )
        }
        ml.framebufferOnly = true
        ml.presentsWithTransaction = false
        ml.isOpaque = true
        ml.allowsNextDrawableTimeout = true
        ml.contentsGravity = .resize
        ml.contentsScale = resolvedBackingScale()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("VibeIosMetalCanvasHostView does not support NSCoder")
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        syncDrawableMetrics(notify: true)
    }

    override func traitCollectionDidChange(_ previousTraitCollection: UITraitCollection?) {
        super.traitCollectionDidChange(previousTraitCollection)
        syncDrawableMetrics(notify: true)
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        syncDrawableMetrics(notify: true)
    }

    private func resolvedBackingScale() -> CGFloat {
        let raw: CGFloat
        if let sceneScale = window?.windowScene?.screen.scale, sceneScale > 0.0 {
            raw = sceneScale
        } else if let winScale = window?.screen.scale, winScale > 0.0 {
            raw = winScale
        } else if traitCollection.displayScale > 0.0 {
            raw = traitCollection.displayScale
        } else {
            raw = UIScreen.main.scale
        }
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
            let clampedW = min(max(round(bw * scale), 1.0), kIosMaxMetalTextureDimension)
            let clampedH = min(max(round(bh * scale), 1.0), kIosMaxMetalTextureDimension)
            pixelW = Int(clampedW)
            pixelH = Int(clampedH)
        } else {
            pixelW = 0
            pixelH = 0
        }

        let ml = metalLayer
        var changed = false
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if abs(ml.contentsScale - scale) > 0.001 {
            ml.contentsScale = scale
            changed = true
        }
        if pixelW >= 1 && pixelH >= 1 {
            let targetSize = CGSize(width: CGFloat(pixelW), height: CGFloat(pixelH))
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
        return (pixelW, pixelH, scale)
    }
}

private final class VibeIosMetalCanvasSession {
    let handleId: UInt64
    let controllerKey: ObjectIdentifier
    let hostView: VibeIosMetalCanvasHostView

    private let context: VibeIosMetalSharedContext
    private let metalLayer: CAMetalLayer
    private let renderQueue: DispatchQueue
    /// Accessed exclusively on `renderQueue` (destroyed on `renderQueue` after invalidation).
    private var textureCache: CVMetalTextureCache?
    /// Accessed exclusively on `renderQueue` so background transition can drain in-flight GPU work.
    private var lastCommandBuffer: MTLCommandBuffer?

    /// Protects ONLY lightweight state & latest-frame slots.
    /// NEVER held across Metal encoding, `nextDrawable()`, `CVMetalTextureCache`, or UIKit calls.
    /// `renderQueue` NEVER calls `DispatchQueue.main.sync`.
    private let stateLock = NSLock()
    private var invalidated = false
    private var visible = false
    private var awaitingInitialLayout = true
    private var appBackgrounded = false
    private var renderScheduled = false
    private var pendingFrame: CVPixelBuffer?
    private var latestFrame: CVPixelBuffer?
    private var layout = VibeIosMetalCanvasLayout()
    private var shaderOptions = VibeIosMetalShaderOptions()

    // Telemetry scalars updated in GPU completion handler under `stateLock`.
    private var lastPresentDurationUs: UInt64 = 0
    private var lastPixelFormat: OSType = 0
    private var presentedFrameCount: UInt64 = 0

    init?(
        handleId: UInt64,
        controllerKey: ObjectIdentifier,
        context: VibeIosMetalSharedContext,
        initiallyBackgrounded: Bool
    ) {
        assert(Thread.isMainThread, "VibeIosMetalCanvasSession.init must run on the main thread")
        var cacheOut: CVMetalTextureCache?
        let cacheStatus = CVMetalTextureCacheCreate(
            kCFAllocatorDefault,
            nil,
            context.device,
            nil,
            &cacheOut
        )
        guard cacheStatus == kCVReturnSuccess, let cache = cacheOut else {
            NSLog("[VibeRemote iOS] CVMetalTextureCacheCreate failed: %d", Int32(cacheStatus))
            return nil
        }

        let hostView = VibeIosMetalCanvasHostView(frame: .zero, device: context.device)
        hostView.isHidden = true

        self.handleId = handleId
        self.controllerKey = controllerKey
        self.context = context
        self.hostView = hostView
        self.metalLayer = hostView.metalLayer
        self.textureCache = cache
        self.appBackgrounded = initiallyBackgrounded
        self.renderQueue = DispatchQueue(
            label: "com.viberemote.ios.metal.render.\(handleId & VIBE_IOS_HANDLE_SEQ_MASK)",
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

    var shouldKeepControllerTransparent: Bool {
        stateLock.lock()
        defer { stateLock.unlock() }
        return !invalidated && (visible || awaitingInitialLayout)
    }

    func latestFrameSnapshot() -> CVPixelBuffer? {
        stateLock.lock()
        defer { stateLock.unlock() }
        return invalidated ? nil : latestFrame
    }

    func setFrame(_ pixelBuffer: CVPixelBuffer) -> Bool {
        stateLock.lock()
        if invalidated {
            stateLock.unlock()
            return false
        }
        latestFrame = pixelBuffer
        if appBackgrounded {
            // Pause GPU commits while backgrounded to avoid iOS background GPU termination.
            pendingFrame = nil
            stateLock.unlock()
            return true
        }
        pendingFrame = pixelBuffer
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

    func pauseForBackground() {
        assert(Thread.isMainThread, "pauseForBackground must run on the main thread")
        stateLock.lock()
        if invalidated {
            stateLock.unlock()
            return
        }
        appBackgrounded = true
        pendingFrame = nil
        stateLock.unlock()

        // Drain serial renderQueue and wait for any in-flight GPU work before iOS suspends
        // the process. Safe because `renderQueue` never calls `DispatchQueue.main.sync`.
        renderQueue.sync {
            if let cb = self.lastCommandBuffer {
                cb.waitUntilCompleted()
                self.lastCommandBuffer = nil
            }
            if let cache = self.textureCache {
                CVMetalTextureCacheFlush(cache, 0)
            }
        }
    }

    func resumeFromBackground() {
        assert(Thread.isMainThread, "resumeFromBackground must run on the main thread")
        stateLock.lock()
        if invalidated || !appBackgrounded {
            stateLock.unlock()
            return
        }
        appBackgrounded = false
        let shouldRedraw = visible && (pendingFrame != nil || latestFrame != nil) && !renderScheduled
        if shouldRedraw {
            renderScheduled = true
        }
        stateLock.unlock()

        if shouldRedraw {
            renderQueue.async { [weak self] in
                self?.drainAndRender()
            }
        }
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
        let shouldRedraw = visible
            && !appBackgrounded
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

    func applyShaderOptions(filter: VibeIosMetalScalingFilter?, casStrength: Float?) {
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
        let shouldRedraw = self.visible
            && !self.appBackgrounded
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
            && !self.appBackgrounded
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
            self.lastCommandBuffer = nil
            if let cache = self.textureCache {
                CVMetalTextureCacheFlush(cache, 0)
                self.textureCache = nil
            }
        }
    }

    func telemetrySnapshot() -> VibeIosMetalCanvasTelemetry {
        stateLock.lock()
        defer { stateLock.unlock() }
        return VibeIosMetalCanvasTelemetry(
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
            if invalidated || !visible || appBackgrounded {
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

            // Re-check backgrounded flag right before acquiring drawable / committing GPU work.
            stateLock.lock()
            let skipSubmit = invalidated || !visible || appBackgrounded
            stateLock.unlock()
            if skipSubmit {
                return
            }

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
            passDesc.colorAttachments[0].clearColor = kIosLetterboxClearColor

            guard let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: passDesc) else {
                return
            }

            let isOneToOne = currentLayout.physicalScale >= 0.999
                && currentLayout.physicalScale <= 1.001
            var flags: UInt32 = 0
            if isOneToOne {
                flags |= kIosShaderFlagOneToOne
            }
            if currentOptions.filter == .bicubic {
                flags |= kIosShaderFlagBicubic
            }
            if isNV12Full {
                flags |= kIosShaderFlagFullRange
            }

            let backingScale = max(currentLayout.backingScale, 1.0)
            let contentPxW = max(currentLayout.contentWidth * backingScale, 1.0)
            let contentPxH = max(currentLayout.contentHeight * backingScale, 1.0)

            var uniforms = VibeIosMetalCanvasUniforms(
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
                length: MemoryLayout<VibeIosMetalCanvasUniforms>.stride,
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

            self.lastCommandBuffer = commandBuffer
            commandBuffer.commit()
        }
    }
}

private final class VibeIosControllerMetalContext {
    weak var flutterViewController: FlutterViewController?
    weak var flutterView: UIView?
    let savedIsViewOpaque: Bool
    let savedViewIsOpaque: Bool
    let savedBackgroundColor: UIColor?
    var canvasIds: Set<UInt64> = []
    private var currentlyTransparent = false

    init(
        flutterViewController: FlutterViewController,
        flutterView: UIView
    ) {
        self.flutterViewController = flutterViewController
        self.flutterView = flutterView
        self.savedIsViewOpaque = flutterViewController.isViewOpaque
        self.savedViewIsOpaque = flutterView.isOpaque
        self.savedBackgroundColor = flutterView.backgroundColor
    }

    func setFlutterBackgroundTransparent(_ transparent: Bool) {
        assert(Thread.isMainThread, "setFlutterBackgroundTransparent must run on the main thread")
        guard let vc = flutterViewController, let fv = flutterView else { return }
        if transparent {
            if !currentlyTransparent || vc.isViewOpaque || fv.isOpaque || fv.backgroundColor != .clear {
                vc.isViewOpaque = false
                fv.isOpaque = false
                fv.backgroundColor = .clear
                currentlyTransparent = true
            }
        } else {
            if currentlyTransparent {
                vc.isViewOpaque = savedIsViewOpaque
                fv.isOpaque = savedViewIsOpaque
                fv.backgroundColor = savedBackgroundColor
                currentlyTransparent = false
            }
        }
    }
}

/// Manages iOS native `CAMetalLayer` canvas sessions positioned strictly below `FlutterView`.
final class VibeIosMetalCanvasManager {
    static let shared = VibeIosMetalCanvasManager()

    private let lock = NSLock()
    private var sessions: [UInt64: VibeIosMetalCanvasSession] = [:]
    private var nextSeq: UInt64 = 1
    private var callbackRegistered = false
    private var pipFrameTap: VibeIosPipFrameTap?

    /// Main-thread-only shared Metal context, lifecycle observers & controller bookkeeping.
    private var sharedContext: VibeIosMetalSharedContext?
    private var sharedContextAttempted = false
    private var controllerContexts: [ObjectIdentifier: VibeIosControllerMetalContext] = [:]
    private var lifecycleObservers: [NSObjectProtocol] = []
    private var isAppBackgrounded = false

    private init() {
        let nc = NotificationCenter.default
        let didEnterBg = nc.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleDidEnterBackground()
        }
        let willEnterFg = nc.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleWillEnterForeground()
        }
        let didBecomeActive = nc.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleWillEnterForeground()
        }
        lifecycleObservers = [didEnterBg, willEnterFg, didBecomeActive]
    }

    // MARK: - Rust C ABI registration

    func ensureCallbackRegistered() {
        lock.lock()
        let alreadyRegistered = callbackRegistered
        if !alreadyRegistered {
            callbackRegistered = true
        }
        lock.unlock()
        if !alreadyRegistered {
            vibe_ios_register_zerocopy_texture_cb(VibeIosZeroCopyTextureSetFrame)
        }
    }

    // MARK: - PiP frame bypass hook (reserved for IOS-8)

    func setPipFrameTap(_ tap: VibeIosPipFrameTap?) {
        lock.lock()
        pipFrameTap = tap
        lock.unlock()
    }

    func latestFrame(for handleId: UInt64?) -> CVPixelBuffer? {
        lock.lock()
        if let handleId = handleId, handleId != 0 {
            let session = sessions[handleId]
            lock.unlock()
            return session?.latestFrameSnapshot()
        }
        let allSessions = Array(sessions.values)
        lock.unlock()
        var fallbackFrame: CVPixelBuffer?
        for session in allSessions {
            guard let frame = session.latestFrameSnapshot() else { continue }
            if session.telemetrySnapshot().isVisible {
                return frame
            }
            if fallbackFrame == nil {
                fallbackFrame = frame
            }
        }
        return fallbackFrame
    }

    // MARK: - Frame ingestion (decoder thread, lock-minimal)

    func setFrame(handleId: UInt64, pixelBufferPtr: UnsafeMutableRawPointer?) -> Bool {
        guard (handleId & VIBE_IOS_METAL_CANVAS_HANDLE_BIT) != 0,
              let rawPtr = pixelBufferPtr else {
            return false
        }
        lock.lock()
        let session = sessions[handleId]
        let tap = pipFrameTap
        lock.unlock()
        guard let session = session else {
            return false
        }
        // ARC retains `pixelBuffer` for the duration of this call; invoke PiP tap
        // outside locks even when backgrounded so IOS-8 AVSampleBufferDisplayLayer
        // receives zero-copy frames while Metal commits remain paused.
        let pixelBuffer = Unmanaged<CVPixelBuffer>.fromOpaque(rawPtr).takeUnretainedValue()
        tap?(handleId, pixelBuffer)
        return session.setFrame(pixelBuffer)
    }

    // MARK: - Telemetry (any thread)

    func telemetry(for handleId: UInt64) -> VibeIosMetalCanvasTelemetry? {
        lock.lock()
        let session = sessions[handleId]
        lock.unlock()
        return session?.telemetrySnapshot()
    }

    func latestActiveTelemetry() -> VibeIosMetalCanvasTelemetry? {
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

    func createCanvas(controller: FlutterViewController) -> UInt64? {
        assert(Thread.isMainThread, "createCanvas must run on the main thread")
        ensureCallbackRegistered()
        guard let flutterView = controller.view,
              let superview = flutterView.superview else {
            return nil
        }

        guard let context = ensureSharedContext() else {
            return nil
        }

        isAppBackgrounded = (UIApplication.shared.applicationState == .background)
        let controllerKey = ObjectIdentifier(controller)
        let handleId = allocateHandleId()
        guard let session = VibeIosMetalCanvasSession(
            handleId: handleId,
            controllerKey: controllerKey,
            context: context,
            initiallyBackgrounded: isAppBackgrounded
        ) else {
            return nil
        }

        // Insert underlay strictly below `flutterView` so Flutter widgets & touches remain on top.
        superview.insertSubview(session.hostView, belowSubview: flutterView)

        let ctrlCtx: VibeIosControllerMetalContext
        if let existing = controllerContexts[controllerKey] {
            ctrlCtx = existing
        } else {
            let created = VibeIosControllerMetalContext(
                flutterViewController: controller,
                flutterView: flutterView
            )
            controllerContexts[controllerKey] = created
            ctrlCtx = created
        }
        ctrlCtx.canvasIds.insert(handleId)

        lock.lock()
        sessions[handleId] = session
        lock.unlock()

        syncControllerTransparency(forKey: controllerKey)
        return handleId
    }

    func updateLayout(arguments: [String: Any]?) -> Bool {
        assert(Thread.isMainThread, "updateLayout must run on the main thread")
        guard let args = arguments,
              let outputPtrNum = args["outputPtr"] as? NSNumber else {
            return false
        }
        let handleId = UInt64(bitPattern: outputPtrNum.int64Value)
        guard (handleId & VIBE_IOS_METAL_CANVAS_HANDLE_BIT) != 0 else {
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
        guard let ctrlCtx = controllerContexts[session.controllerKey],
              let flutterView = ctrlCtx.flutterView,
              let superview = flutterView.superview else {
            hideSession(session)
            return false
        }

        if session.hostView.superview !== superview {
            session.hostView.removeFromSuperview()
            superview.insertSubview(session.hostView, belowSubview: flutterView)
        }

        // UIKit uses top-left origin matching Flutter logical coordinates directly.
        let fvFrame = flutterView.frame
        let targetFrame = CGRect(
            x: fvFrame.origin.x + CGFloat(x),
            y: fvFrame.origin.y + CGFloat(y),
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
        syncControllerTransparency(forKey: session.controllerKey)
        return true
    }

    func setShaderOptions(arguments: [String: Any]?) -> Bool {
        assert(Thread.isMainThread, "setShaderOptions must run on the main thread")
        guard let args = arguments,
              let outputPtrNum = args["outputPtr"] as? NSNumber else {
            return false
        }
        let handleId = UInt64(bitPattern: outputPtrNum.int64Value)
        guard (handleId & VIBE_IOS_METAL_CANVAS_HANDLE_BIT) != 0 else {
            return false
        }

        lock.lock()
        let session = sessions[handleId]
        lock.unlock()
        guard let session = session else {
            return false
        }

        var parsedFilter: VibeIosMetalScalingFilter?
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
        guard (handleId & VIBE_IOS_METAL_CANVAS_HANDLE_BIT) != 0 else {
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

        let controllerKey = session.controllerKey
        if let ctrlCtx = controllerContexts[controllerKey] {
            ctrlCtx.canvasIds.remove(handleId)
            if ctrlCtx.canvasIds.isEmpty {
                ctrlCtx.setFlutterBackgroundTransparent(false)
                controllerContexts.removeValue(forKey: controllerKey)
            } else {
                syncControllerTransparency(forKey: controllerKey)
            }
        }
        return true
    }

    // MARK: - Foreground / Background safety (main thread)

    private func handleDidEnterBackground() {
        assert(Thread.isMainThread, "handleDidEnterBackground must run on the main thread")
        isAppBackgrounded = true
        lock.lock()
        let allSessions = Array(sessions.values)
        lock.unlock()
        for session in allSessions {
            session.pauseForBackground()
        }
    }

    private func handleWillEnterForeground() {
        assert(Thread.isMainThread, "handleWillEnterForeground must run on the main thread")
        isAppBackgrounded = false
        lock.lock()
        let allSessions = Array(sessions.values)
        lock.unlock()
        for session in allSessions {
            session.resumeFromBackground()
        }
    }

    // MARK: - Private helpers (main thread)

    private func ensureSharedContext() -> VibeIosMetalSharedContext? {
        assert(Thread.isMainThread, "ensureSharedContext must run on the main thread")
        if let existing = sharedContext {
            return existing
        }
        if sharedContextAttempted {
            return nil
        }
        sharedContextAttempted = true
        sharedContext = VibeIosMetalSharedContext.create()
        return sharedContext
    }

    private func allocateHandleId() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        var seq = nextSeq & VIBE_IOS_HANDLE_SEQ_MASK
        if seq == 0 {
            seq = 1
        }
        nextSeq = (seq &+ 1) & VIBE_IOS_HANDLE_SEQ_MASK
        if nextSeq == 0 {
            nextSeq = 1
        }
        return VIBE_IOS_METAL_CANVAS_HANDLE_BIT | seq
    }

    private func hideSession(_ session: VibeIosMetalCanvasSession) {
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
        syncControllerTransparency(forKey: session.controllerKey)
    }

    private func syncControllerTransparency(forKey controllerKey: ObjectIdentifier) {
        assert(Thread.isMainThread, "syncControllerTransparency must run on the main thread")
        guard let ctrlCtx = controllerContexts[controllerKey] else { return }
        lock.lock()
        let ctrlSessions = ctrlCtx.canvasIds.compactMap { sessions[$0] }
        lock.unlock()
        let anyTransparent = ctrlSessions.contains { $0.shouldKeepControllerTransparent }
        ctrlCtx.setFlutterBackgroundTransparent(anyTransparent)
    }
}
