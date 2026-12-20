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
/// OpenCine sends a picture first and an optional scope-only update later.
final class RecordPicture {
  let image: CIImage
  let unmanaged: Bool

  init?(_ result: MonitorAssistEngine.Result) {
    guard result.shouldPresent else { return nil }
    if result.overlayOnly {
      image = MonitorImageCompositor.place(result.output, over: result.identity)
        .cropped(to: result.identity.extent)
    } else if result.needsGPU {
      image = result.output
    } else {
      image = CIImage(cvPixelBuffer: result.source)
    }
    unmanaged = result.unmanagedBake
  }
}

private final class OpenCineFramePipeline: @unchecked Sendable {
  typealias Delivery = @MainActor @Sendable (MonitorAssistEngine.Result) -> Void
  private let decodeQueue = DispatchQueue(label: "com.fujimod.companion.liveview.decode", qos: .userInteractive)
  private let decoder = JPEGPixelBufferDecoder(logSubsystem: "com.fujimod.companion")
  private let engine = MonitorAssistEngine()
  private let lock = NSLock()
  private var pendingJPEG: Data?
  private var decoding = false
  private var latestBuffer: CVPixelBuffer?
  private var session = 0
  private var revision = 0

  func update(_ policy: MonitorAssistPolicy, deliver: @escaping Delivery) {
    lock.withLock {
      revision &+= 1
      engine.updatePolicy(effects: policy, transfer: .rec709)
      if let latestBuffer { process(latestBuffer, deliver: deliver) }
    }
  }

  func submitJPEG(_ jpeg: Data, deliver: @escaping Delivery) {
    lock.lock()
    pendingJPEG = jpeg
    let shouldStart = !decoding
    decoding = true
    lock.unlock()
    if shouldStart {
      decodeQueue.async { [weak self] in self?.drain(deliver: deliver) }
    }
  }

  func submitStudio(_ buffer: CVPixelBuffer, deliver: @escaping Delivery) {
    lock.withLock {
      latestBuffer = buffer
      process(buffer, deliver: deliver)
    }
  }

  func clear() {
    lock.withLock {
      session &+= 1
      revision &+= 1
      pendingJPEG = nil
      latestBuffer = nil
      engine.reset()
    }
  }

  private func drain(deliver: @escaping Delivery) {
    while true {
      lock.lock()
      guard let jpeg = pendingJPEG else {
        decoding = false
        lock.unlock()
        return
      }
      pendingJPEG = nil
      let sourceSession = session
      lock.unlock()

      // Software JPEG decode must still go through the scope and assist pipeline.
      guard let buffer = decoder.decode(jpeg) ?? Self.decodeStill(jpeg) else { continue }
      lock.withLock {
        guard session == sourceSession else { return }
        latestBuffer = buffer
        process(buffer, deliver: deliver)
      }
    }
  }

  private static func decodeStill(_ data: Data) -> CVPixelBuffer? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil)
    else { return nil }
    return makePixelBuffer(from: image)
  }

  // Called under lock so queued work cannot cross a disconnect or policy change.
  private func process(_ buffer: CVPixelBuffer, deliver: @escaping Delivery) {
    let ticket = revision
    engine.submit(buffer) { [weak self] result in
      DispatchQueue.main.async { [weak self] in
        guard let self, self.lock.withLock({ self.revision == ticket }) else { return }
        deliver(result)
      }
    }
  }

  static func makePixelBuffer(from cgImage: CGImage) -> CVPixelBuffer? {
    let width = cgImage.width
    let height = cgImage.height
    let attrs: [CFString: Any] = [
      kCVPixelBufferCGImageCompatibilityKey: true,
      kCVPixelBufferCGBitmapContextCompatibilityKey: true,
      kCVPixelBufferMetalCompatibilityKey: true,
      kCVPixelBufferIOSurfacePropertiesKey: [:],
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

@MainActor final class LiveFrameBuffer: ObservableObject {
  @Published private(set) var picture: RecordPicture?
  @Published private(set) var scopeBundle = ScopeAssistBundle.empty
  @Published private(set) var scopeRevision: UInt64 = 0
  @Published var policy = MonitorAssistPolicy() {
    didSet {
      if oldValue != policy { updatePolicy() }
    }
  }

  @Published var cleanFeed = false {
    didSet {
      if cleanFeed != oldValue { updatePolicy() }
    }
  }

  private func updatePolicy() {
    var active = policy
    if cleanFeed {
      // Keep framing and the viewing look while hiding analysis paint.
      active = MonitorAssistPolicy()
      active.image = policy.image
      active.image.falseColor = false
      active.image.peaking = false
      active.image.zebra = false
    }
    pipeline.update(active, deliver: delivery)
  }

  private let pipeline = OpenCineFramePipeline()

  init() {
    var initial = MonitorAssistPolicy()
    initial.waveform = true
    initial.histogram = true
    initial.trafficLights = true
    policy = initial
    pipeline.update(initial, deliver: delivery)
  }

  private nonisolated var delivery: OpenCineFramePipeline.Delivery {
    { [weak self] result in
      guard let self else { return }
      if let frame = RecordPicture(result) { picture = frame }
      if let bundle = result.bundle {
        scopeBundle = bundle
        scopeRevision &+= 1
      }
    }
  }

  nonisolated func submit(_ jpeg: Data) {
    pipeline.submitJPEG(jpeg, deliver: delivery)
  }

  #if DEBUG
  func playStudioSample() async {
    guard let url = Bundle.main.url(forResource: "15", withExtension: "webp", subdirectory: "Studio")
            ?? Bundle.main.url(forResource: "16", withExtension: "webp", subdirectory: "Studio"),
          let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
          let buffer = OpenCineFramePipeline.makePixelBuffer(from: cgImage)
    else { return }
    // Simulate a slow feed. The first false-color map builds asynchronously,
    // and the scope engine samples on its own cadence.
    while !Task.isCancelled {
      pipeline.submitStudio(buffer, deliver: delivery)
      do { try await Task.sleep(for: .milliseconds(400)) } catch { return }
    }
  }
  #endif

  func clear() {
    pipeline.clear()
    picture = nil
    scopeBundle = .empty
    scopeRevision = 0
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
