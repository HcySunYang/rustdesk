import AVFoundation
import AVKit
import CoreMedia
import CoreVideo
import Flutter
import UIKit

/// Minimal 1×1 translucent host view backed by `AVSampleBufferDisplayLayer`.
/// Inserted at index 0 of `flutterView.superview` so iOS considers the layer
/// attached and visible for `isPictureInPicturePossible` without ever covering
/// remote video or intercepting touch/pointer events.
final class VibeIosPipDisplayHostView: UIView {
  override class var layerClass: AnyClass {
    AVSampleBufferDisplayLayer.self
  }

  var displayLayer: AVSampleBufferDisplayLayer {
    return layer as! AVSampleBufferDisplayLayer
  }

  init() {
    super.init(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
    isUserInteractionEnabled = false
    alpha = 0.01
    isHidden = false
    backgroundColor = .clear
    translatesAutoresizingMaskIntoConstraints = true
    autoresizingMask = []

    let sampleLayer = displayLayer
    sampleLayer.videoGravity = .resizeAspect
    sampleLayer.isOpaque = false
  }

  @available(*, unavailable)
  required init?(coder: NSCoder) {
    fatalError("VibeIosPipDisplayHostView does not support NSCoder")
  }
}

/// Manages iOS system Picture-in-Picture (`AVSampleBufferDisplayLayer` +
/// `AVPictureInPictureController`) with zero-copy `CVPixelBuffer` bypass from
/// `VibeIosMetalCanvasManager`, software BGRA fallback support, and on-demand
/// `AVAudioSession` keep-alive with guaranteed restoration to `.ambient`.
final class VibeIosPipController: NSObject,
  AVPictureInPictureControllerDelegate,
  AVPictureInPictureSampleBufferPlaybackDelegate,
  FlutterStreamHandler
{
  private static let autoStartDefaultsKey = "com.viberemote.ios.pip.autoStart"
  private static let manualStartTimeoutSeconds: TimeInterval = 2.5
  private static let maxSoftFrameDimension = 8192

  // Main-thread-only UIKit / AVKit / AVAudioSession / KVO state.
  private weak var flutterViewController: FlutterViewController?
  private var hostView: VibeIosPipDisplayHostView?
  private var pipController: AVPictureInPictureController?
  private var pipPossibleObservation: NSKeyValueObservation?
  private var audioObservers: [NSObjectProtocol] = []
  private var audioSessionActivatedByPip = false
  private var autoStartEnabled: Bool
  private var sessionActive = false
  private var isPipActive = false
  private var pendingManualStart = false
  private var manualStartTimeoutWorkItem: DispatchWorkItem?

  // Dedicated serial frame queue: exclusively owns `AVSampleBufferDisplayLayer`
  // enqueue/flush calls, `CMVideoFormatDescription` cache, and soft BGRA pool.
  // NEVER calls `DispatchQueue.main.sync`.
  private let pipFrameQueue = DispatchQueue(
    label: "com.viberemote.ios.pip.frames",
    qos: .userInteractive
  )
  private var queueDisplayLayer: AVSampleBufferDisplayLayer?
  private var cachedFormatDescription: CMVideoFormatDescription?
  private var softPixelBufferPool: CVPixelBufferPool?
  private var softPoolWidth: Int = 0
  private var softPoolHeight: Int = 0

  // Lightweight lock protecting ONLY frame-handoff slots & `eventSink`.
  private let frameLock = NSLock()
  private var isAcceptingFrames = false
  private var targetHandleId: UInt64 = 0
  private var pendingPixelBuffer: CVPixelBuffer?
  private var frameDrainScheduled = false
  private var lastDeliveredPixelBuffer: CVPixelBuffer?
  private var eventSink: FlutterEventSink?

  init(controller: FlutterViewController) {
    self.flutterViewController = controller
    self.autoStartEnabled = UserDefaults.standard.bool(
      forKey: Self.autoStartDefaultsKey
    )
    super.init()
  }

  deinit {
    VibeIosMetalCanvasManager.shared.setPipFrameTap(nil)
    pipPossibleObservation?.invalidate()
    pipPossibleObservation = nil
    manualStartTimeoutWorkItem?.cancel()
    manualStartTimeoutWorkItem = nil
    for observer in audioObservers {
      NotificationCenter.default.removeObserver(observer)
    }
    audioObservers.removeAll()

    frameLock.lock()
    isAcceptingFrames = false
    pendingPixelBuffer = nil
    lastDeliveredPixelBuffer = nil
    eventSink = nil
    frameLock.unlock()

    if audioSessionActivatedByPip {
      audioSessionActivatedByPip = false
      let session = AVAudioSession.sharedInstance()
      try? session.setCategory(.ambient, options: [])
      try? session.setActive(false, options: [.notifyOthersOnDeactivation])
    }
  }

  // MARK: - FlutterStreamHandler

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    frameLock.lock()
    eventSink = events
    frameLock.unlock()
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    frameLock.lock()
    eventSink = nil
    frameLock.unlock()
    return nil
  }

  // MARK: - MethodChannel API (main thread)

  func isPipSupported() -> Bool {
    assert(Thread.isMainThread, "isPipSupported must run on the main thread")
    return AVPictureInPictureController.isPictureInPictureSupported()
  }

  func getAutoStart() -> Bool {
    assert(Thread.isMainThread, "getAutoStart must run on the main thread")
    return autoStartEnabled
  }

  func setAutoStart(
    enabled: Bool,
    handleId: UInt64?,
    sessionActive: Bool?
  ) -> Bool {
    assert(Thread.isMainThread, "setAutoStart must run on the main thread")
    if enabled && !isPipSupported() {
      autoStartEnabled = false
      UserDefaults.standard.set(false, forKey: Self.autoStartDefaultsKey)
      return false
    }

    autoStartEnabled = enabled
    UserDefaults.standard.set(enabled, forKey: Self.autoStartDefaultsKey)
    if let active = sessionActive {
      self.sessionActive = active
    }
    if let handleId = handleId {
      frameLock.lock()
      targetHandleId = handleId
      frameLock.unlock()
    }

    if enabled && self.sessionActive {
      guard preparePipelineIfNeeded(handleId: handleId) else {
        return false
      }
      activateAudioSessionForPip()
      pipController?.canStartPictureInPictureAutomaticallyFromInline = true
      primeInitialFrameIfAvailable(preferredHandleId: handleId)
    } else {
      pipController?.canStartPictureInPictureAutomaticallyFromInline = false
      if !isPipActive && !pendingManualStart {
        cleanupPipeline(clearSessionActive: false)
      }
    }
    return true
  }

  func startPip(handleId: UInt64?, autoStart: Bool?) -> [String: Any] {
    assert(Thread.isMainThread, "startPip must run on the main thread")
    guard isPipSupported() else {
      emitPipState(state: "failed", reason: "unsupported")
      return ["ok": false, "reason": "unsupported"]
    }

    sessionActive = true
    if let autoStart = autoStart {
      autoStartEnabled = autoStart
      UserDefaults.standard.set(autoStart, forKey: Self.autoStartDefaultsKey)
    }

    guard preparePipelineIfNeeded(handleId: handleId),
          let pip = pipController else {
      emitPipState(state: "failed", reason: "not_ready")
      return ["ok": false, "reason": "not_ready"]
    }

    activateAudioSessionForPip()
    pip.canStartPictureInPictureAutomaticallyFromInline = autoStartEnabled
    primeInitialFrameIfAvailable(preferredHandleId: handleId)

    if pip.isPictureInPictureActive {
      isPipActive = true
      pendingManualStart = false
      cancelManualStartTimeout()
      emitPipState(state: "active")
      return ["ok": true]
    }

    cancelManualStartTimeout()
    if pip.isPictureInPicturePossible {
      pendingManualStart = false
      pip.startPictureInPicture()
      return ["ok": true]
    }

    pendingManualStart = true
    let timeoutItem = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      guard self.pendingManualStart else { return }
      self.pendingManualStart = false
      self.manualStartTimeoutWorkItem = nil
      if self.pipController?.isPictureInPictureActive == true {
        return
      }
      self.emitPipState(state: "failed", reason: "not_ready")
      if !self.autoStartEnabled {
        self.cleanupPipeline(clearSessionActive: false)
      }
    }
    manualStartTimeoutWorkItem = timeoutItem
    DispatchQueue.main.asyncAfter(
      deadline: .now() + Self.manualStartTimeoutSeconds,
      execute: timeoutItem
    )
    return ["ok": true]
  }

  func stopPip(teardown: Bool) -> Bool {
    assert(Thread.isMainThread, "stopPip must run on the main thread")
    cancelManualStartTimeout()
    pendingManualStart = false

    if teardown {
      if let pip = pipController, pip.isPictureInPictureActive {
        pip.stopPictureInPicture()
      }
      cleanupPipeline(clearSessionActive: true)
      return true
    }

    if let pip = pipController, pip.isPictureInPictureActive {
      pip.stopPictureInPicture()
      return true
    }

    isPipActive = false
    if !autoStartEnabled {
      cleanupPipeline(clearSessionActive: false)
    }
    return true
  }

  /// Accepts a software-decoded 32-bit BGRA frame for PiP when Metal zero-copy
  /// is disabled or unavailable. Strictly validates bounds before hopping to
  /// `pipFrameQueue`.
  func feedSoftBgraFrame(
    data: Data,
    width: Int,
    height: Int,
    stride: Int?
  ) -> Bool {
    guard width >= 1, width <= Self.maxSoftFrameDimension,
          height >= 1, height <= Self.maxSoftFrameDimension else {
      return false
    }
    let minStride = width * 4
    let resolvedStride = stride ?? minStride
    guard resolvedStride >= minStride else {
      return false
    }
    let (requiredBytes, overflow) = resolvedStride.multipliedReportingOverflow(by: height)
    guard !overflow, data.count >= requiredBytes else {
      return false
    }

    frameLock.lock()
    let accepting = isAcceptingFrames
    frameLock.unlock()
    guard accepting else {
      return false
    }

    pipFrameQueue.async { [weak self] in
      self?.enqueueSoftBgraOnFrameQueue(
        data: data,
        width: width,
        height: height,
        srcStride: resolvedStride
      )
    }
    return true
  }

  // MARK: - Pipeline Lifecycle (main thread)

  private func preparePipelineIfNeeded(handleId: UInt64?) -> Bool {
    assert(Thread.isMainThread, "preparePipelineIfNeeded must run on the main thread")
    guard let vc = flutterViewController,
          let flutterView = vc.view,
          let superview = flutterView.superview else {
      return false
    }

    if let handleId = handleId {
      frameLock.lock()
      targetHandleId = handleId
      frameLock.unlock()
    }

    let host: VibeIosPipDisplayHostView
    if let existingHost = hostView {
      host = existingHost
      if host.superview !== superview {
        host.removeFromSuperview()
        superview.insertSubview(host, at: 0)
      }
    } else {
      let createdHost = VibeIosPipDisplayHostView()
      superview.insertSubview(createdHost, at: 0)
      hostView = createdHost
      host = createdHost
    }

    let displayLayer = host.displayLayer
    pipFrameQueue.sync {
      self.queueDisplayLayer = displayLayer
    }

    if pipController == nil {
      let contentSource = AVPictureInPictureController.ContentSource(
        sampleBufferDisplayLayer: displayLayer,
        playbackDelegate: self
      )
      let pip = AVPictureInPictureController(contentSource: contentSource)
      pip.delegate = self
      pip.requiresLinearPlayback = true
      pip.canStartPictureInPictureAutomaticallyFromInline = autoStartEnabled
      pipController = pip

      pipPossibleObservation = pip.observe(
        \.isPictureInPicturePossible,
        options: [.new]
      ) { [weak self] controller, change in
        let possible = change.newValue ?? controller.isPictureInPicturePossible
        DispatchQueue.main.async {
          self?.handlePipPossibleChanged(possible)
        }
      }
    }

    frameLock.lock()
    isAcceptingFrames = true
    frameLock.unlock()

    VibeIosMetalCanvasManager.shared.setPipFrameTap { [weak self] frameHandleId, pixelBuffer in
      self?.handleHardwareFrame(handleId: frameHandleId, pixelBuffer: pixelBuffer)
    }
    registerAudioObserversIfNeeded()
    return true
  }

  private func primeInitialFrameIfAvailable(preferredHandleId: UInt64?) {
    assert(Thread.isMainThread, "primeInitialFrameIfAvailable must run on the main thread")
    let effectiveHandle: UInt64?
    if let preferred = preferredHandleId, preferred != 0 {
      effectiveHandle = preferred
    } else {
      frameLock.lock()
      let current = targetHandleId
      frameLock.unlock()
      effectiveHandle = current != 0 ? current : nil
    }

    var primeBuffer = VibeIosMetalCanvasManager.shared.latestFrame(for: effectiveHandle)
    if primeBuffer == nil && effectiveHandle != nil {
      primeBuffer = VibeIosMetalCanvasManager.shared.latestFrame(for: nil)
    }
    if primeBuffer == nil {
      frameLock.lock()
      primeBuffer = lastDeliveredPixelBuffer
      frameLock.unlock()
    }
    guard let frame = primeBuffer else {
      return
    }
    frameLock.lock()
    lastDeliveredPixelBuffer = frame
    frameLock.unlock()

    // Safe: `pipFrameQueue` never calls `DispatchQueue.main.sync`.
    pipFrameQueue.sync {
      self.enqueuePixelBufferOnFrameQueue(frame)
    }
  }

  private func cleanupPipeline(clearSessionActive: Bool) {
    assert(Thread.isMainThread, "cleanupPipeline must run on the main thread")
    cancelManualStartTimeout()
    pendingManualStart = false
    isPipActive = false
    if clearSessionActive {
      sessionActive = false
    }

    VibeIosMetalCanvasManager.shared.setPipFrameTap(nil)

    frameLock.lock()
    isAcceptingFrames = false
    pendingPixelBuffer = nil
    frameDrainScheduled = false
    if clearSessionActive {
      targetHandleId = 0
      lastDeliveredPixelBuffer = nil
    }
    frameLock.unlock()

    // Drain serial frame queue and flush sample buffer layer synchronously.
    pipFrameQueue.sync {
      if let layer = self.queueDisplayLayer {
        if #available(iOS 17.0, *) {
          layer.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        } else {
          layer.flushAndRemoveImage()
        }
      }
      self.queueDisplayLayer = nil
      self.cachedFormatDescription = nil
      self.softPixelBufferPool = nil
      self.softPoolWidth = 0
      self.softPoolHeight = 0
    }

    pipPossibleObservation?.invalidate()
    pipPossibleObservation = nil
    pipController?.delegate = nil
    pipController = nil

    hostView?.removeFromSuperview()
    hostView = nil

    removeAudioObservers()
    deactivateAudioSessionIfNeeded()
  }

  private func handlePipPossibleChanged(_ possible: Bool) {
    assert(Thread.isMainThread, "handlePipPossibleChanged must run on the main thread")
    guard possible, pendingManualStart, let pip = pipController else {
      return
    }
    pendingManualStart = false
    cancelManualStartTimeout()
    if !pip.isPictureInPictureActive {
      pip.startPictureInPicture()
    }
  }

  private func cancelManualStartTimeout() {
    manualStartTimeoutWorkItem?.cancel()
    manualStartTimeoutWorkItem = nil
  }

  // MARK: - AVAudioSession Keep-Alive & Restoration (main thread)

  private func activateAudioSessionForPip() {
    assert(Thread.isMainThread, "activateAudioSessionForPip must run on the main thread")
    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(
        .playback,
        mode: .moviePlayback,
        options: [.mixWithOthers]
      )
      try session.setActive(true)
      audioSessionActivatedByPip = true
    } catch {
      NSLog("[VibeRemote iOS PiP] Failed to activate playback audio session")
    }
  }

  private func deactivateAudioSessionIfNeeded() {
    assert(Thread.isMainThread, "deactivateAudioSessionIfNeeded must run on the main thread")
    guard audioSessionActivatedByPip else { return }
    audioSessionActivatedByPip = false
    let session = AVAudioSession.sharedInstance()
    try? session.setCategory(.ambient, options: [])
    try? session.setActive(false, options: [.notifyOthersOnDeactivation])
  }

  private func registerAudioObserversIfNeeded() {
    assert(Thread.isMainThread, "registerAudioObserversIfNeeded must run on the main thread")
    guard audioObservers.isEmpty else { return }
    let nc = NotificationCenter.default
    let interruption = nc.addObserver(
      forName: AVAudioSession.interruptionNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { [weak self] notification in
      self?.handleAudioInterruption(notification)
    }
    let mediaReset = nc.addObserver(
      forName: AVAudioSession.mediaServicesWereResetNotification,
      object: AVAudioSession.sharedInstance(),
      queue: .main
    ) { [weak self] _ in
      self?.handleMediaServicesReset()
    }
    audioObservers = [interruption, mediaReset]
  }

  private func removeAudioObservers() {
    assert(Thread.isMainThread, "removeAudioObservers must run on the main thread")
    let nc = NotificationCenter.default
    for observer in audioObservers {
      nc.removeObserver(observer)
    }
    audioObservers.removeAll()
  }

  private func handleAudioInterruption(_ notification: Notification) {
    assert(Thread.isMainThread, "handleAudioInterruption must run on the main thread")
    guard let userInfo = notification.userInfo,
          let typeRaw = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
          let type = AVAudioSession.InterruptionType(rawValue: typeRaw) else {
      return
    }
    if type == .ended {
      let optionsRaw = (userInfo[AVAudioSessionInterruptionOptionKey] as? UInt) ?? 0
      let options = AVAudioSession.InterruptionOptions(rawValue: optionsRaw)
      if options.contains(.shouldResume) && shouldKeepAudioSessionActive() {
        activateAudioSessionForPip()
      }
    }
  }

  private func handleMediaServicesReset() {
    assert(Thread.isMainThread, "handleMediaServicesReset must run on the main thread")
    pipFrameQueue.async { [weak self] in
      guard let self = self, let layer = self.queueDisplayLayer else { return }
      if #available(iOS 17.0, *) {
        layer.sampleBufferRenderer.flush()
      } else {
        layer.flush()
      }
      self.cachedFormatDescription = nil
    }
    if shouldKeepAudioSessionActive() {
      activateAudioSessionForPip()
    }
  }

  private func shouldKeepAudioSessionActive() -> Bool {
    return audioSessionActivatedByPip &&
      (isPipActive || pendingManualStart || (autoStartEnabled && sessionActive))
  }

  // MARK: - Zero-Copy & Software Frame Enqueueing

  private func handleHardwareFrame(handleId: UInt64, pixelBuffer: CVPixelBuffer) {
    frameLock.lock()
    guard isAcceptingFrames && (targetHandleId == 0 || targetHandleId == handleId) else {
      frameLock.unlock()
      return
    }
    pendingPixelBuffer = pixelBuffer
    lastDeliveredPixelBuffer = pixelBuffer
    let shouldSchedule = !frameDrainScheduled
    if shouldSchedule {
      frameDrainScheduled = true
    }
    frameLock.unlock()

    if shouldSchedule {
      pipFrameQueue.async { [weak self] in
        self?.drainPendingFramesOnFrameQueue()
      }
    }
  }

  private func drainPendingFramesOnFrameQueue() {
    while true {
      frameLock.lock()
      let nextFrame = pendingPixelBuffer
      pendingPixelBuffer = nil
      let accepting = isAcceptingFrames
      if !accepting || nextFrame == nil {
        frameDrainScheduled = false
        frameLock.unlock()
        return
      }
      frameLock.unlock()

      if let frame = nextFrame {
        enqueuePixelBufferOnFrameQueue(frame)
      }
    }
  }

  private func enqueueSoftBgraOnFrameQueue(
    data: Data,
    width: Int,
    height: Int,
    srcStride: Int
  ) {
    guard queueDisplayLayer != nil else { return }
    guard ensureSoftPixelBufferPool(width: width, height: height),
          let pool = softPixelBufferPool else {
      return
    }

    var pixelBufferOut: CVPixelBuffer?
    let createStatus = CVPixelBufferPoolCreatePixelBuffer(
      kCFAllocatorDefault,
      pool,
      &pixelBufferOut
    )
    guard createStatus == kCVReturnSuccess, let pixelBuffer = pixelBufferOut else {
      return
    }

    let copySucceeded: Bool = {
      let lockStatus = CVPixelBufferLockBaseAddress(pixelBuffer, [])
      guard lockStatus == kCVReturnSuccess else { return false }
      defer { CVPixelBufferUnlockBaseAddress(pixelBuffer, []) }

      guard let dstBase = CVPixelBufferGetBaseAddress(pixelBuffer) else {
        return false
      }
      let dstStride = CVPixelBufferGetBytesPerRow(pixelBuffer)
      let copyRowBytes = min(width * 4, min(srcStride, dstStride))
      guard copyRowBytes > 0 else { return false }

      return data.withUnsafeBytes { rawBuf -> Bool in
        guard let srcBase = rawBuf.baseAddress else { return false }
        if srcStride == dstStride && copyRowBytes == dstStride {
          memcpy(dstBase, srcBase, dstStride * height)
        } else {
          for row in 0..<height {
            let srcRow = srcBase.advanced(by: row * srcStride)
            let dstRow = dstBase.advanced(by: row * dstStride)
            memcpy(dstRow, srcRow, copyRowBytes)
          }
        }
        return true
      }
    }()
    guard copySucceeded else { return }

    frameLock.lock()
    let stillAccepting = isAcceptingFrames
    if stillAccepting {
      lastDeliveredPixelBuffer = pixelBuffer
    }
    frameLock.unlock()
    guard stillAccepting else { return }

    enqueuePixelBufferOnFrameQueue(pixelBuffer)
  }

  private func ensureSoftPixelBufferPool(width: Int, height: Int) -> Bool {
    if softPixelBufferPool != nil && softPoolWidth == width && softPoolHeight == height {
      return true
    }
    softPixelBufferPool = nil
    softPoolWidth = 0
    softPoolHeight = 0

    let poolAttrs: [CFString: Any] = [
      kCVPixelBufferPoolMinimumBufferCountKey: 3,
    ]
    let pixelAttrs: [CFString: Any] = [
      kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
      kCVPixelBufferWidthKey: width,
      kCVPixelBufferHeightKey: height,
      kCVPixelBufferIOSurfacePropertiesKey: [:],
    ]
    var poolOut: CVPixelBufferPool?
    let status = CVPixelBufferPoolCreate(
      kCFAllocatorDefault,
      poolAttrs as CFDictionary,
      pixelAttrs as CFDictionary,
      &poolOut
    )
    guard status == kCVReturnSuccess, let pool = poolOut else {
      return false
    }
    softPixelBufferPool = pool
    softPoolWidth = width
    softPoolHeight = height
    return true
  }

  private func enqueuePixelBufferOnFrameQueue(_ pixelBuffer: CVPixelBuffer) {
    guard let layer = queueDisplayLayer else { return }

    if #available(iOS 17.0, *) {
      let renderer = layer.sampleBufferRenderer
      if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
        renderer.flush()
      }
      guard renderer.isReadyForMoreMediaData else {
        return
      }
    } else {
      if layer.status == .failed || layer.requiresFlushToResumeDecoding {
        layer.flush()
      }
      guard layer.isReadyForMoreMediaData else {
        return
      }
    }

    let formatDesc: CMVideoFormatDescription
    if let cached = cachedFormatDescription,
       CMVideoFormatDescriptionMatchesImageBuffer(cached, imageBuffer: pixelBuffer) {
      formatDesc = cached
    } else {
      var created: CMVideoFormatDescription?
      let fmtStatus = CMVideoFormatDescriptionCreateForImageBuffer(
        allocator: kCFAllocatorDefault,
        imageBuffer: pixelBuffer,
        formatDescriptionOut: &created
      )
      guard fmtStatus == noErr, let validDesc = created else {
        return
      }
      cachedFormatDescription = validDesc
      formatDesc = validDesc
    }

    let now = CMClockGetTime(CMClockGetHostTimeClock())
    var timing = CMSampleTimingInfo(
      duration: .invalid,
      presentationTimeStamp: now,
      decodeTimeStamp: .invalid
    )
    var sampleBufferOut: CMSampleBuffer?
    let sbStatus = CMSampleBufferCreateReadyWithImageBuffer(
      allocator: kCFAllocatorDefault,
      imageBuffer: pixelBuffer,
      formatDescription: formatDesc,
      sampleTiming: &timing,
      sampleBufferOut: &sampleBufferOut
    )
    guard sbStatus == noErr, let sampleBuffer = sampleBufferOut else {
      return
    }

    if let attachments = CMSampleBufferGetSampleAttachmentsArray(
      sampleBuffer,
      createIfNecessary: true
    ), CFArrayGetCount(attachments) > 0 {
      let dict = unsafeBitCast(
        CFArrayGetValueAtIndex(attachments, 0),
        to: CFMutableDictionary.self
      )
      CFDictionarySetValue(
        dict,
        Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
        Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
      )
    }

    if #available(iOS 17.0, *) {
      layer.sampleBufferRenderer.enqueue(sampleBuffer)
    } else {
      layer.enqueue(sampleBuffer)
    }
  }

  // MARK: - Event Emission

  private func emitPipState(state: String, reason: String? = nil) {
    var payload: [String: Any] = [
      "type": "pipStateChanged",
      "state": state,
    ]
    if let reason = reason {
      payload["reason"] = reason
    }
    let dispatch = { [weak self] in
      guard let self = self else { return }
      self.frameLock.lock()
      let sink = self.eventSink
      self.frameLock.unlock()
      sink?(payload)
    }
    if Thread.isMainThread {
      dispatch()
    } else {
      DispatchQueue.main.async(execute: dispatch)
    }
  }

  // MARK: - AVPictureInPictureSampleBufferPlaybackDelegate

  func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    setPlaying playing: Bool
  ) {
    // Live remote desktop stream has no local pause/play transport state.
  }

  func pictureInPictureControllerTimeRangeForPlayback(
    _ pictureInPictureController: AVPictureInPictureController
  ) -> CMTimeRange {
    return CMTimeRange(
      start: .negativeInfinity,
      duration: .positiveInfinity
    )
  }

  func pictureInPictureControllerIsPlaybackPaused(
    _ pictureInPictureController: AVPictureInPictureController
  ) -> Bool {
    return false
  }

  func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    didTransitionToRenderSize newRenderSize: CMVideoDimensions
  ) {
    // Display layer videoGravity (.resizeAspect) scales frames automatically.
  }

  func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    skipByInterval skipInterval: CMTime,
    completion completionHandler: @escaping () -> Void
  ) {
    completionHandler()
  }

  // MARK: - AVPictureInPictureControllerDelegate

  func pictureInPictureControllerWillStartPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    cancelManualStartTimeout()
    pendingManualStart = false
  }

  func pictureInPictureControllerDidStartPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    cancelManualStartTimeout()
    pendingManualStart = false
    isPipActive = true
    emitPipState(state: "active")
  }

  func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    failedToStartPictureInPictureWithError error: Error
  ) {
    cancelManualStartTimeout()
    pendingManualStart = false
    isPipActive = false
    // Security: emit sanitized reason only, never log sensitive session details.
    emitPipState(state: "failed", reason: "system_error")
    if !autoStartEnabled {
      cleanupPipeline(clearSessionActive: false)
    }
  }

  func pictureInPictureControllerDidStopPictureInPicture(
    _ pictureInPictureController: AVPictureInPictureController
  ) {
    cancelManualStartTimeout()
    pendingManualStart = false
    isPipActive = false
    emitPipState(state: "stopped")
    if !autoStartEnabled {
      cleanupPipeline(clearSessionActive: false)
    }
  }

  func pictureInPictureController(
    _ pictureInPictureController: AVPictureInPictureController,
    restoreUserInterfaceForPictureInPictureStopWithCompletionHandler completionHandler: @escaping (Bool) -> Void
  ) {
    let finish = { [weak self] in
      self?.emitPipState(state: "restored")
      completionHandler(true)
    }
    if Thread.isMainThread {
      finish()
    } else {
      DispatchQueue.main.async(execute: finish)
    }
  }
}
