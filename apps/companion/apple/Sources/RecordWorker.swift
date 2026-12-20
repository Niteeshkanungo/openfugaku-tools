import CompanionTypes
import CoreGraphics
import Foundation
import ImageIO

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

/// Coalesces live MJPEG frames off the main thread so the UI never queues stale frames.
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
