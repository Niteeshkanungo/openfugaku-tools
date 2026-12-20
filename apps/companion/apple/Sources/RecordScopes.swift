#if os(iOS)
import MonitorPresentation
import MonitorUI
import OpenCineApple
import OpenCineMedia
import SwiftUI

struct RecordScopes: View {
  @ObservedObject var frames: LiveFrameBuffer
  let layout: FieldMonitorLayout
  let legend: Bool

  private struct Placement {
    var center: MonitorScopeStoredCenter?
    var scale = 1.0
  }
  @State private var placements: [String: Placement] = [:]
  @State private var front: String?

  private var canvas: CGRect { layout.viewport.cgRect }
  private var bounds: CGRect {
    MonitorScopePanelPlacement.bounds(in: canvas, clearance: EdgeInsets(
      top: layout.status.maxY + (legend ? 56 : 0), leading: 0,
      bottom: canvas.height - layout.values.y, trailing: 0))
  }

  var body: some View {
    let bundle = frames.scopeBundle
    let policy = frames.policy
    ZStack(alignment: .topLeading) {
      if policy.waveform {
        panel("Waveform", chip: "LUMA", leading: true, bottom: true) { size in
          MonitorWaveformScopePlot(
            samples: bundle.samples, trail: bundle.trailSamples, mode: .waveform(.luma),
            transfer: bundle.transfer, clipByte: bundle.clipByte,
            revision: frames.scopeRevision, intensity: 0.9, size: size)
        }
      }
      if policy.parade {
        panel("Parade", chip: "RGB", leading: true, bottom: false) { size in
          MonitorWaveformScopePlot(
            samples: bundle.samples, trail: bundle.trailSamples, mode: .parade(.rgb),
            transfer: bundle.transfer, clipByte: bundle.clipByte,
            revision: frames.scopeRevision, intensity: 0.9, size: size)
        }
      }
      if policy.histogram {
        panel("Histogram", chip: "RGB", leading: false, bottom: true) { _ in
          MonitorHistogramScopePlot(
            display: bundle.histogramDisplay, traffic: bundle.traffic,
            showTrafficLights: policy.trafficLights, axis: bundle.levelAxis)
        }
      }
      if policy.vectorscope {
        panel("Vectorscope", chip: "1×", leading: false, bottom: false, ratio: 1) { _ in
          MonitorVectorscopeScopePlot(
            points: bundle.vectorscopePoints, trail: bundle.trailVectorscopePoints,
            revision: frames.scopeRevision)
        }
      }
      if policy.trafficLights {
        panel("Traffic Lights", chip: "", leading: false, bottom: false, ratio: 0.55) { _ in
          MonitorTrafficLightsMeter(reading: bundle.traffic)
        }
      }
    }
    .frame(width: canvas.width, height: canvas.height, alignment: .topLeading)
  }

  private func panel<Plot: View>(
    _ title: String, chip: String, leading: Bool, bottom: Bool, ratio: CGFloat = 1.8,
    @ViewBuilder plot: @escaping (CGSize) -> Plot
  ) -> some View {
    let key = (layout.portrait ? "portrait." : "landscape.") + title
    let placement = placements[key] ?? Placement()
    let meter = chip.isEmpty
    let height = min(layout.tablet ? 128 : 86, (bounds.width - 24) / 4.2, max(44, bounds.height / 2 - 18))
    let base = CGSize(width: height * ratio, height: height)
    let size = MonitorScopePanelCentering.panelSize(base, scale: placement.scale)
    let x = leading ? bounds.minX + size.width / 2 : bounds.maxX - size.width / 2
    let y = bottom ? bounds.maxY - size.height / 2 - 12 : bounds.minY + size.height / 2
    let anchor = CGPoint(x: meter ? bounds.midX : x, y: y)
    let geometry = MonitorScopePanelLayout(
      baseSize: base, preferredSize: size,
      center: placement.center?.center(in: canvas) ?? anchor, scale: placement.scale,
      canvas: canvas, movementBounds: bounds,
      obstacles: layout.scopeObstacles([.lock, .settings, .record, .display, .tools]).map(\.cgRect))
    return MonitorMovableScopePanel(
      layout: geometry, resizeLabel: "Resize " + title,
      onMove: { move in
        switch move {
        case .began: front = key
        case .changed(let point):
          placements[key, default: Placement()].center = MonitorScopeStoredCenter(center: point, in: canvas)
        case .ended, .cancelled: break
        }
      },
      onResize: { scale in
        front = key
        placements[key, default: Placement()].scale = MonitorScopePanelCentering.clampedScale(scale)
      },
      onResetSize: { placements[key] = nil }
    ) {
      MonitorScopePanelPlate(title: meter ? "" : title, chip: chip, size: geometry.size, opacity: 0.88) {
        plot(geometry.size)
      }
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(title)
      .accessibilityIdentifier("scope." + title)
    }
    .zIndex(front == key ? 1 : 0)
  }
}
#endif
