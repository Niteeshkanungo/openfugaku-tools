import CompanionTypes
import CoreGraphics
import Foundation
import ImageIO
#if os(iOS)
import CoreImage
import CoreVideo
import Metal
import OpenCineApple
import OpenCineMedia
#endif

#if os(iOS)
private final class OpenCineFramePipeline: @unchecked Sendable {
  private let decodeQueue = DispatchQueue(label: "com.fujimod.companion.liveview.decode", qos: .userInteractive)
  private let lock = NSLock()
  private let decoder = JPEGPixelBufferDecoder(logSubsystem: "com.fujimod.companion")
  private let assistEngine = MonitorAssistEngine()
  private let ciContext: CIContext = {
    let options: [CIContextOption: Any] = [
      .cacheIntermediates: false,
      .workingColorSpace: NSNull(),
      .outputColorSpace: NSNull(),
    ]
    if let device = MTLCreateSystemDefaultDevice() {
      return CIContext(mtlDevice: device, options: options)
    }
    return CIContext(options: options)
  }()

  private var pendingJPEG: Data?
  private var decoding = false
  private var latestBuffer: CVPixelBuffer?
  private var currentPolicy: MonitorAssistPolicy = {
    var policy = MonitorAssistPolicy()
    policy.waveform = true
    policy.trafficLights = true
    policy.histogram = true
    return policy
  }()

  init() {
    var warm = MonitorAssistPolicy()
    warm.image.falseColor = true
    assistEngine.updatePolicy(effects: warm, transfer: .rec709)
    assistEngine.updatePolicy(effects: currentPolicy, transfer: .rec709)
  }

  func updatePolicy(
    _ policy: MonitorAssistPolicy,
    deliver: @escaping @Sendable (CGImage?, ScopeAssistBundle?) -> Void
  ) {
    lock.lock()
    currentPolicy = policy
    let buffer = latestBuffer
    lock.unlock()
    assistEngine.updatePolicy(effects: policy, transfer: .rec709)
    if let buffer {
      process(buffer, policy: policy, deliver: deliver)
      if policy.image.falseColor {
        decodeQueue.asyncAfter(deadline: .now() + .milliseconds(600)) { [weak self] in
          guard let self else { return }
          self.lock.lock()
          let current = self.currentPolicy
          let latest = self.latestBuffer
          self.lock.unlock()
          if current.image.falseColor, let latest {
            self.process(latest, policy: current, deliver: deliver)
          }
        }
      }
    }
  }

  func submitJPEG(
    _ jpeg: Data,
    deliver: @escaping @Sendable (CGImage?, ScopeAssistBundle?) -> Void
  ) {
    lock.lock()
    pendingJPEG = jpeg
    let shouldStart = !decoding
    if shouldStart { decoding = true }
    lock.unlock()
    guard shouldStart else { return }
    decodeQueue.async { [weak self] in
      self?.drain(deliver: deliver)
    }
  }

  func submitPixelBuffer(
    _ buffer: CVPixelBuffer,
    deliver: @escaping @Sendable (CGImage?, ScopeAssistBundle?) -> Void
  ) {
    lock.lock()
    latestBuffer = buffer
    let policy = currentPolicy
    lock.unlock()
    process(buffer, policy: policy, deliver: deliver)
  }

  func clear() {
    lock.lock()
    pendingJPEG = nil
    latestBuffer = nil
    lock.unlock()
  }

  private func drain(deliver: @escaping @Sendable (CGImage?, ScopeAssistBundle?) -> Void) {
    while true {
      lock.lock()
      let next = pendingJPEG
      pendingJPEG = nil
      let policy = currentPolicy
      if next == nil {
        decoding = false
        lock.unlock()
        return
      }
      lock.unlock()

      guard let data = next else { continue }
      if let buffer = decoder.decode(data) {
        lock.lock()
        latestBuffer = buffer
        lock.unlock()
        process(buffer, policy: policy, deliver: deliver)
      } else if let source = CGImageSourceCreateWithData(data as CFData, nil),
                let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
      {
        deliver(cgImage, nil)
      }
    }
  }

  private func process(
    _ buffer: CVPixelBuffer,
    policy: MonitorAssistPolicy,
    remainingWarmRetries: Int = 0,
    deliver: @escaping @Sendable (CGImage?, ScopeAssistBundle?) -> Void
  ) {
    let context = ciContext
    assistEngine.updatePolicy(effects: policy, transfer: .rec709)
    assistEngine.submit(buffer, effects: nil, transfer: nil) { [weak self] result in
      guard result.shouldPresent else {
        deliver(nil, result.bundle)
        return
      }
      if policy.image.falseColor && result.overlayOnly && result.output.extent.isEmpty && remainingWarmRetries > 0 {
        self?.decodeQueue.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self] in
          guard let self else { return }
          self.lock.lock()
          let current = self.currentPolicy
          let latest = self.latestBuffer
          self.lock.unlock()
          if current.image.falseColor, let latest {
            self.process(latest, policy: current, remainingWarmRetries: remainingWarmRetries - 1, deliver: deliver)
          }
        }
        return
      }
      let base = CIImage(cvPixelBuffer: result.source, options: [.colorSpace: NSNull()])
      let imageToRender: CIImage
      if result.needsGPU && !result.output.extent.isEmpty {
        if result.overlayOnly {
          let overlay: CIImage
          if result.output.extent != base.extent, result.output.extent.width > 0, result.output.extent.height > 0 {
            let sx = base.extent.width / result.output.extent.width
            let sy = base.extent.height / result.output.extent.height
            overlay = result.output.transformed(by: CGAffineTransform(scaleX: sx, y: sy))
          } else {
            overlay = result.output
          }
          imageToRender = overlay.composited(over: base)
        } else {
          imageToRender = result.output
        }
      } else {
        imageToRender = base
      }
      let extent = imageToRender.extent
      let rendered = extent.isEmpty ? nil : context.createCGImage(imageToRender, from: extent, format: .BGRA8, colorSpace: CGColorSpaceCreateDeviceRGB())
      deliver(rendered, result.bundle)
    }
  }

  static func makePixelBuffer(from cgImage: CGImage) -> CVPixelBuffer? {
    let width = cgImage.width
    let height = cgImage.height
    let attrs: [CFString: Any] = [
      kCVPixelBufferCGImageCompatibilityKey: true,
      kCVPixelBufferCGBitmapContextCompatibilityKey: true,
      kCVPixelBufferMetalCompatibilityKey: true,
    ]
    var pixelBuffer: CVPixelBuffer?
    let status = CVPixelBufferCreate(
      kCFAllocatorDefault,
      width,
      height,
      kCVPixelFormatType_32BGRA,
      attrs as CFDictionary,
      &pixelBuffer
    )
    guard status == kCVReturnSuccess, let buffer = pixelBuffer else { return nil }
    CVPixelBufferLockBaseAddress(buffer, [])
    defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
    guard let base = CVPixelBufferGetBaseAddress(buffer),
          let context = CGContext(
            data: base,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.premultipliedFirst.rawValue
          )
    else { return nil }
    context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))
    return buffer
  }
}

/// Coalesces live MJPEG frames through OpenCineApple's VideoToolbox decoder + Metal assist/scope engine.
@MainActor final class LiveFrameBuffer: ObservableObject {
  @Published private(set) var image: CGImage?
  @Published private(set) var scopeBundle = ScopeAssistBundle.empty
  @Published private(set) var scopeRevision: UInt64 = 0
  @Published var policy: MonitorAssistPolicy = {
    var p = MonitorAssistPolicy()
    p.waveform = true
    p.trafficLights = true
    p.histogram = true
    return p
  }() {
    didSet {
      guard oldValue != policy else { return }
      pipeline.updatePolicy(policy) { [weak self] cgImage, bundle in
        Task { @MainActor [weak self] in
          self?.apply(image: cgImage, bundle: bundle)
        }
      }
    }
  }

  private let pipeline = OpenCineFramePipeline()
  private var loadedStudioSample = false

  nonisolated func submit(_ jpeg: Data) {
    pipeline.submitJPEG(jpeg) { [weak self] cgImage, bundle in
      Task { @MainActor [weak self] in
        self?.apply(image: cgImage, bundle: bundle)
      }
    }
  }

  func loadStudioSampleIfNeeded() {
    guard image == nil, !loadedStudioSample else { return }
    loadedStudioSample = true
    guard let url = Bundle.main.url(forResource: "15", withExtension: "webp", subdirectory: "Studio")
            ?? Bundle.main.url(forResource: "16", withExtension: "webp", subdirectory: "Studio"),
          let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let buffer = OpenCineFramePipeline.makePixelBuffer(from: cgImage)
    else { return }
    pipeline.submitPixelBuffer(buffer) { [weak self] rendered, bundle in
      Task { @MainActor [weak self] in
        self?.apply(image: rendered ?? cgImage, bundle: bundle)
      }
    }
  }

  func clear() {
    loadedStudioSample = false
    pipeline.clear()
    image = nil
    scopeBundle = .empty
    scopeRevision = 0
  }

  private func apply(image cgImage: CGImage?, bundle: ScopeAssistBundle?) {
    if let cgImage {
      self.image = cgImage
    }
    if let bundle {
      self.scopeBundle = bundle
      self.scopeRevision &+= 1
    }
  }
}
#else
private final class FrameDecoder: @unchecked Sendable {
  private let queue = DispatchQueue(label: "com.fujimod.companion.liveview.decode", qos: .userInteractive)
  private let lock = NSLock()
  private var pending: Data?
  private var decoding = false

  func submit(_ jpeg: Data, deliver: @escaping @Sendable (CGImage) -> Void) {
    lock.lock()
    pending = jpeg
    let shouldStart = !decoding
    if shouldStart { decoding = true }
    lock.unlock()
    guard shouldStart else { return }
    queue.async { [weak self] in self?.drain(deliver: deliver) }
  }

  private func drain(deliver: @escaping @Sendable (CGImage) -> Void) {
    while true {
      lock.lock()
      let next = pending
      pending = nil
      if next == nil {
        decoding = false
        lock.unlock()
        return
      }
      lock.unlock()
      guard let data = next,
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil)
      else { continue }
      deliver(cgImage)
    }
  }

  func clear() {
    lock.lock()
    pending = nil
    lock.unlock()
  }
}

@MainActor final class LiveFrameBuffer: ObservableObject {
  @Published private(set) var image: CGImage?
  private let decoder = FrameDecoder()

  nonisolated func submit(_ jpeg: Data) {
    decoder.submit(jpeg) { [weak self] cgImage in
      Task { @MainActor [weak self] in
        self?.image = cgImage
      }
    }
  }

  func clear() {
    decoder.clear()
    image = nil
  }
}
#endif

final class RecordWorker: @unchecked Sendable {
  let token = fm_record_new()!
  let frameBuffer: LiveFrameBuffer
  let sendState: @Sendable (RecordInput) -> Void

  init(frameBuffer: LiveFrameBuffer, sendState: @escaping @Sendable (RecordInput) -> Void) {
    self.frameBuffer = frameBuffer
    self.sendState = sendState
  }

  deinit {
    fm_record_free(token)
  }

  func stop() {
    fm_record_stop(token)
  }

  func command(_ cmd: RecordCommand) -> Bool {
    guard let bytes = try? cmd.bincodeSerialize() else { return false }
    return fm_record_command(token, bytes, bytes.count)
  }

  func run(
    transport: RecordTransport,
    wifi: UInt32?,
    destination: String,
    camera: String?,
    address: String?,
    guid: UUID
  ) {
    let guidBytes = withUnsafeBytes(of: guid.uuid) { Array($0) }
    let transportCode: UInt8 = transport == .cameraRemoteAp ? 1 : 0
    fm_record_start(
      token,
      transportCode,
      wifi != nil,
      wifi ?? 0,
      destination,
      camera,
      address,
      guidBytes,
      Unmanaged.passUnretained(self).toOpaque(),
      { ptr, data, length in
        guard let ptr, let data, length > 0 else { return }
        let worker = Unmanaged<RecordWorker>.fromOpaque(ptr).takeUnretainedValue()
        let jpeg = Data(bytes: data, count: length)
        worker.frameBuffer.submit(jpeg)
      },
      { ptr, data, length in
        guard let ptr, let data, length > 0 else { return }
        let worker = Unmanaged<RecordWorker>.fromOpaque(ptr).takeUnretainedValue()
        let bytes = Array(UnsafeBufferPointer(start: data, count: length))
        guard let input = try? RecordInput.bincodeDeserialize(input: bytes) else { return }
        worker.sendState(input)
      }
    )
  }
}
