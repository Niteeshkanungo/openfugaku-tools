#if os(iOS)
import MonitorPresentation
import MonitorUI
import OpenCineApple
import OpenCineMedia
import SwiftUI

struct RecordTools {
  var grid = false
  var guides = false
  var crosshair = false
  var mirror = false
  var flip = false
  var guideAspect = 2.39
  var expanded = false
  var usage = MonitorToolUsage()
}

struct RecordAssists: View {
  @ObservedObject var frames: LiveFrameBuffer
  @Binding var tools: RecordTools
  let layout: FieldMonitorLayout
  @State private var options: String?
  @State private var look = BuiltInLook.contrast
  @State private var squeeze = 1.33
  @State private var peakingColor = MonitorPeakingColor.red
  @State private var sensitivity = MonitorPeakingSense.medium

  private struct Tool {
    let item: MonitorToolItem
    let icon: MonitorAssistIcon
    let toggle: () -> Void

    init(_ id: String, _ name: String, _ icon: MonitorAssistIcon, _ enabled: Binding<Bool>,
         options: Bool = false) {
      self.icon = icon
      item = MonitorToolItem(id: id, title: id, enabled: enabled.wrappedValue,
                             hasOptions: options, accessibilityLabel: name)
      toggle = { enabled.wrappedValue.toggle() }
    }
  }

  private var catalog: [Tool] {
    let fx = $frames.policy
    return [
      Tool("FALSE", "False Color", .falseColor, fx.image.falseColor, options: true),
      Tool("PEAK", "Focus Peaking", .peaking, fx.image.peaking, options: true),
      Tool("ZEBRA", "Zebras", .zebra, fx.image.zebra, options: true),
      Tool("WAVE", "Waveform", .waveform, fx.waveform),
      Tool("HISTO", "Histogram", .histogram, fx.histogram),
      Tool("PARADE", "RGB Parade", .rgbParade, fx.parade),
      Tool("VECTOR", "Vectorscope", .vectorscope, fx.vectorscope),
      Tool("LIGHTS", "Traffic Lights", .trafficLights, fx.trafficLights),
      Tool("GRID", "Grid", .grid, $tools.grid),
      Tool("GUIDES", "Frame Guides", .frameGuide, $tools.guides, options: true),
      Tool("CROSS", "Crosshair", .crosshair, $tools.crosshair),
      Tool("MIRROR", "Mirror", .mirror, $tools.mirror),
      Tool("FLIP", "Flip", .mirror, $tools.flip),
      Tool("LUT", "Monitor Look", .lut, Binding(
        get: { frames.policy.image.lutDimension > 0 },
        set: { setLook($0 ? look : nil) }), options: true),
      Tool("SQUEEZE", "Anamorphic De-squeeze", .frameGuide, Binding(
        get: { frames.policy.image.desqueezeFactor > 1 },
        set: { frames.policy.image.desqueezeFactor = $0 ? squeeze : 1 }), options: true),
    ]
  }

  var body: some View {
    let list = catalog
    let palette = MonitorAssistPaletteLayout.fieldMonitor(
      layout, toolCount: list.count, safeTop: layout.status.maxY)
    MonitorAssistPalette(
      tools: list.map(\.item), layout: palette.layout,
      usageSeed: ["FALSE": 3, "PEAK": 2, "ZEBRA": 1],
      usage: $tools.usage, expanded: $tools.expanded,
      onToggle: { id in list.first { $0.item.id == id }?.toggle() },
      onOptions: { options = $0 }
    ) { id in
      if let icon = list.first(where: { $0.item.id == id })?.icon {
        icon.rotationEffect(.degrees(id == "FLIP" ? 90 : 0))
      }
    }
    .popover(isPresented: Binding(get: { options != nil }, set: { if !$0 { options = nil } })) {
      VStack(spacing: 12) {
        if let item = list.first(where: { $0.item.id == options }) {
          Toggle(item.item.accessibilityLabel ?? item.item.title, isOn: Binding(
            get: { item.item.enabled }, set: { _ in item.toggle() }))
        }
        inspector
      }
      .font(MonitorTheme.font(13, weight: .medium))
      .tint(MonitorTheme.accent)
      .padding()
      .frame(width: 288)
      .presentationCompactAdaptation(.popover)
    }
    .position(x: palette.frame.midX, y: palette.frame.midY)
  }

  @ViewBuilder private var inspector: some View {
    switch options {
    case "FALSE":
      Picker("Scale", selection: $frames.policy.falseColorScale) {
        ForEach(LiveFalseColorScale.allCases, id: \.self) { scale in
          Text(scale.usesSceneStops ? "Scene" : scale.rawValue).tag(scale)
        }
      }.pickerStyle(.segmented)
    case "ZEBRA":
      zebraBand("Highlights", enabled: $frames.policy.image.zebraSpec.highlightEnabled,
                level: $frames.policy.image.zebraSpec.highlightIRE)
      zebraBand("Midtones", enabled: $frames.policy.image.zebraSpec.midtoneEnabled,
                level: $frames.policy.image.zebraSpec.midtoneIRE)
    case "PEAK":
      Picker("Color", selection: $peakingColor) {
        ForEach(MonitorPeakingColor.allCases) { Text($0.rawValue).tag($0) }
      }
      .onChange(of: peakingColor) { frames.policy.image.peakingColor = MonitorRGB(peakingColor.rgb) }
      Picker("Sensitivity", selection: $sensitivity) {
        ForEach(MonitorPeakingSense.allCases) { Text($0.rawValue).tag($0) }
      }
      .pickerStyle(.segmented)
      .onChange(of: sensitivity) {
        frames.policy.image.peakingSensitivity = MonitorPeakingSensitivity(
          ratioThreshold: sensitivity.ratioThreshold, noiseGate: sensitivity.noiseGate)
      }
      Toggle("Monochrome", isOn: $frames.policy.image.peakingMonoBackground)
    case "GUIDES":
      Picker("Aspect", selection: $tools.guideAspect) {
        Text("1:1").tag(1.0)
        Text("3:2").tag(1.5)
        Text("16:9").tag(16.0 / 9)
        Text("2.39").tag(2.39)
      }.pickerStyle(.segmented)
    case "LUT":
      Picker("Look", selection: $look) {
        ForEach(BuiltInLook.allCases) { Text($0.rawValue).tag($0) }
      }
      .pickerStyle(.segmented)
      .onChange(of: look) { setLook(look) }
      Toggle("Split", isOn: $frames.policy.image.splitComparison)
    case "SQUEEZE":
      Picker("Factor", selection: $squeeze) {
        ForEach([1.33, 1.5, 1.8, 2.0], id: \.self) { Text("\($0.formatted())×").tag($0) }
      }
      .pickerStyle(.segmented)
      .onChange(of: squeeze) { frames.policy.image.desqueezeFactor = squeeze }
      Toggle("Horizontal", isOn: $frames.policy.image.desqueezeHorizontal)
    default: EmptyView()
    }
  }

  private func zebraBand(_ name: String, enabled: Binding<Bool>, level: Binding<Double>) -> some View {
    VStack {
      Toggle("\(name) · \(Int(level.wrappedValue)) IRE", isOn: enabled)
      Slider(value: level, in: 1...100, step: 1).disabled(!enabled.wrappedValue)
    }
  }

  private func setLook(_ look: BuiltInLook?) {
    let cube = look?.cube()
    var image = frames.policy.image
    image.lutDimension = cube?.size ?? 0
    image.lutRGBA = cube?.rgbaComponents.withUnsafeBytes { Data($0) } ?? Data()
    frames.policy.image = image
  }
}
#endif
