#if os(iOS)
import CoreImage
import MetalKit
import OpenCineApple
import SwiftUI

/// Keep the last graph across a rotation. A still frame needs a new bake for the new drawable.
struct RecordMonitor: UIViewRepresentable {
  let picture: RecordPicture

  func makeUIView(context: Context) -> Surface {
    Surface()
  }

  func updateUIView(_ view: Surface, context: Context) {
    view.show(picture)
  }

  static func dismantleUIView(_ view: Surface, coordinator: ()) {
    view.close()
  }

  final class Surface: UIView {
    private var picture: RecordPicture?
    private var presenter: MonitorMetalPicturePresenter?
    private var baker: MonitorFrameBaker?
    private var metal: MTKView?
    private lazy var software = CIContext(options: [.useSoftwareRenderer: true])

    init() {
      super.init(frame: .zero)
      guard let device = MTLCreateSystemDefaultDevice() else { return }
      let baker = MonitorFrameBaker(device: device)
      let presenter = MonitorMetalPicturePresenter(device: device, baker: baker)
      let view = MTKView(frame: bounds, device: device)
      view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
      view.isPaused = true
      view.enableSetNeedsDisplay = true
      view.framebufferOnly = false
      presenter.configureDisplay(view)
      presenter.attach(view)
      presenter.onDrawableSizeChanged = { [weak self] size in self?.bake(size) }
      self.baker = baker
      self.presenter = presenter
      metal = view
      addSubview(view)
    }

    required init?(coder: NSCoder) { nil }

    override func didMoveToWindow() {
      super.didMoveToWindow()
      if window != nil, let metal { bake(metal.drawableSize) }
    }

    func show(_ frame: RecordPicture) {
      guard frame !== picture else { return }
      picture = frame
      if let metal {
        bake(metal.drawableSize)
      } else {
        layer.contents = software.createCGImage(frame.image, from: frame.image.extent)
      }
    }

    private func bake(_ size: CGSize) {
      guard let picture, window != nil else { return }
      baker?.scheduleBake(
        image: picture.image, drawableSize: size,
        pixelFormat: MonitorPresentationOptions.bakePixelFormat, unmanaged: picture.unmanaged
      ) { [weak self] in
        DispatchQueue.main.async { [weak self] in self?.metal?.setNeedsDisplay() }
      }
    }

    func close() {
      presenter?.close()
      picture = nil
    }
  }
}
#endif
