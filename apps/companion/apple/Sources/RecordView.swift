import CompanionTypes
import SwiftUI

#if os(iOS)
import MetalKit
import MonitorPresentation
import MonitorUI
import OpenCineApple
import OpenCineMedia
import UIKit

/// Push-model Metal picture host driven by OpenCine's MonitorMetalPicturePresenter.
private struct MonitorMetalPictureView: UIViewRepresentable {
  let frameBuffer: LiveFrameBuffer

  func makeUIView(context: Context) -> MTKView {
    let view = MTKView()
    view.isPaused = true
    view.enableSetNeedsDisplay = true
    view.framebufferOnly = false
    view.isOpaque = true
    view.clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 1)
    view.contentMode = .scaleAspectFit
    view.autoResizeDrawable = true
    frameBuffer.attachMetalView(view)
    return view
  }

  func updateUIView(_ uiView: MTKView, context: Context) {
    frameBuffer.attachMetalView(uiView)
    uiView.setNeedsDisplay()
  }
}

/// Full-bleed cinema field monitor built on OpenCine's LiveMonitorLayout,
/// MonitorMetalPicturePresenter, MonitorAssistPalette, MonitorCapturePanel,
/// and MonitorMovableScopePanel.
struct RecordView: View {
  @EnvironmentObject private var session: Session
  @ObservedObject var frameBuffer: LiveFrameBuffer

  @State private var dispClean = false
  @State private var assistsExpanded = false
  @State private var toolUsage = MonitorToolUsage()
  @State private var gridEnabled = false
  @State private var guidesEnabled = false
  @State private var selectedControlCode: UInt16?
  @State private var scopeOffsets: [String: CGSize] = [:]
  @State private var scopeScales: [String: Double] = [:]
  @State private var orientationObserver = InterfaceOrientationObserver()

  private var screen: RecordScreen { session.view.record }

  var body: some View {
    GeometryReader { proxy in
      let safeArea = proxy.safeAreaInsets
      let canvasSize = LiveMonitorLayout.canvasSize(
        layoutSize: proxy.size,
        safeArea: safeArea,
        screenSize: nil
      )
      let portrait = canvasSize.height >= canvasSize.width
      let layout = LiveMonitorLayout.fieldMonitor(
        size: canvasSize,
        safeArea: safeArea,
        sourceAspect: frameBuffer.sourceAspect,
        fill: false,
        showsValues: !dispClean && !screen.controls.isEmpty,
        showsBottomBars: !dispClean,
        valueCount: max(screen.controls.count, 3)
      )
      // In portrait, place the picture directly below the status deck (no dead
      // black band above the image) so scopes, assist palette, and drawers have
      // generous dedicated space underneath without overlapping.
      let pictureRect: CGRect = portrait
        ? CGRect(
            x: layout.picture.minX,
            y: layout.topDeck.maxY + 10,
            width: layout.picture.width,
            height: layout.picture.height
          )
        : layout.picture

      ZStack(alignment: .topLeading) {
        MonitorTheme.canvas.ignoresSafeArea()

        // 1. Live picture well (Metal presenter + picture-clipped overlays)
        pictureWell(rect: pictureRect)
          .liveModuleFrame(pictureRect)
          .clipped()

        // 2. False color calibrated legend bar
        if frameBuffer.policy.image.falseColor && !dispClean {
          falseColorBar(pictureRect: pictureRect, portrait: portrait)
        }

        // 3. Movable, equal-width scope panels
        if !dispClean && hasActiveScopes {
          scopePanelsLayer(
            layout: layout,
            pictureRect: pictureRect,
            canvasSize: canvasSize,
            portrait: portrait
          )
        }

        // 4. Top status deck
        if !dispClean {
          topDeck(layout: layout, portrait: portrait)
            .liveModuleFrame(layout.topDeck)
        }

        // 5. Exposure strip at layout.capture
        if !dispClean && !screen.controls.isEmpty {
          captureStrip(layout: layout)
            .liveModuleFrame(layout.capture)
        }

        // 6. OpenCine MonitorAssistPalette anchored at layout.assist
        if !dispClean {
          assistPalette(layout: layout, canvasSize: canvasSize, portrait: portrait)
        }

        // 7. Capture drawer (OpenCine MonitorCapturePanel) above assist palette
        if !dispClean,
           let code = selectedControlCode,
           let control = screen.controls.first(where: { $0.code == code })
        {
          captureDrawer(control: control, layout: layout, canvasSize: canvasSize)
        }

        // 8. Shutter + Record lamp + DISP toggle
        if !dispClean {
          shutterAndRecordControls(layout: layout, portrait: portrait)
        }
        dispButton(layout: layout)
          .liveModuleFrame(layout.disp)

        // 9. Error banner
        if let error = screen.error, !dispClean {
          Text(error)
            .font(MonitorTheme.font(10, weight: .medium))
            .foregroundStyle(MonitorTheme.recording)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .monitorGlass(in: Capsule(), density: .compact)
            .position(x: canvasSize.width / 2, y: layout.topDeck.maxY + 18)
        }

        // 10. Outer display bezel recording tally (never overlaps picture)
        if screen.isRecording {
          MonitorRecordingBorder()
            .frame(width: canvasSize.width, height: canvasSize.height)
            .ignoresSafeArea()
            .allowsHitTesting(false)
        }
      }
      .frame(width: canvasSize.width, height: canvasSize.height, alignment: .topLeading)
      .offset(x: -safeArea.leading, y: -safeArea.top)
    }
    .ignoresSafeArea()
    .statusBarHidden(true)
    .onAppear {
      MonitorTheme.prepareResources()
      orientationObserver.start()
      if session.studio && screen.phase != .idle {
        frameBuffer.loadStudioSampleIfNeeded()
      }
    }
    .onDisappear {
      orientationObserver.stop()
    }
    .onChange(of: screen.phase) { _, phase in
      if session.studio && phase != .idle {
        frameBuffer.loadStudioSampleIfNeeded()
      }
    }
  }

  // MARK: - Picture Well

  private func pictureWell(rect: CGRect) -> some View {
    return ZStack {
      Color.black

      if frameBuffer.hasFrame {
        MonitorMetalPictureView(frameBuffer: frameBuffer)
          .frame(width: rect.width, height: rect.height)
      } else {
        idlePlaceholder
      }

      if gridEnabled && !dispClean {
        thirdsGridOverlay
          .frame(width: rect.width, height: rect.height)
          .allowsHitTesting(false)
      }

      if guidesEnabled && !dispClean {
        frameGuidesOverlay(in: rect.size)
          .allowsHitTesting(false)
      }

      if let point = screen.focusPoint, screen.canShoot, !dispClean {
        focusReticle(point: point, in: rect.size)
          .allowsHitTesting(false)
      }
    }
    .frame(width: rect.width, height: rect.height)
    .clipped()
    .contentShape(Rectangle())
    .gesture(
      SpatialTapGesture().onEnded { value in
        if selectedControlCode != nil {
          selectedControlCode = nil
          return
        }
        guard screen.canShoot, rect.width > 1, rect.height > 1 else { return }
        let nx = max(0, min(1, value.location.x / rect.width))
        let ny = max(0, min(1, value.location.y / rect.height))
        let cols = max(Int(screen.focusColumns), 1)
        let rows = max(Int(screen.focusRows), 1)
        let col = UInt8(max(1, min(cols, Int(floor(nx * Double(cols))) + 1)))
        let row = UInt8(max(1, min(rows, Int(floor(ny * Double(rows))) + 1)))
        session.record(.command(.focus(column: col, row: row)))
      }
    )
    .accessibilityIdentifier("record.viewfinder")
  }

  private var idlePlaceholder: some View {
    VStack(spacing: 12) {
      Image(systemName: screen.phase == .connecting ? "wifi" : "video.fill")
        .font(.system(size: 32, weight: .light))
        .foregroundStyle(MonitorTheme.muted)
        .symbolEffect(.pulse, isActive: screen.phase == .connecting)
      Text(screen.status.isEmpty ? "Ready to monitor" : screen.status)
        .font(MonitorTheme.font(13, weight: .medium))
        .foregroundStyle(MonitorTheme.text)
      if screen.canSelectTransport {
        transportPicker
      }
      if screen.canStart {
        Button {
          session.record(.start)
        } label: {
          Text("CONNECT LIVE VIEW")
            .font(MonitorTheme.font(11, weight: .semibold))
            .tracking(1.0)
            .foregroundStyle(.black)
            .padding(.horizontal, 18)
            .padding(.vertical, 10)
            .background(MonitorTheme.accent, in: Capsule())
        }
        .buttonStyle(MonitorButtonStyle())
        .accessibilityIdentifier("record.start")
      }
    }
    .padding(16)
  }

  private var transportPicker: some View {
    HStack(spacing: 4) {
      transportChip("Hotspot", transport: .personalHotspot)
      transportChip("Camera AP", transport: .cameraRemoteAp)
    }
    .padding(3)
    .monitorGlass(in: Capsule(), density: .compact)
  }

  private func transportChip(_ title: String, transport: RecordTransport) -> some View {
    let selected = screen.transport == transport
    return Button {
      session.record(.selectTransport(transport))
    } label: {
      Text(title.uppercased())
        .font(MonitorTheme.font(9.5, weight: .semibold))
        .tracking(0.8)
        .foregroundStyle(selected ? Color.black : MonitorTheme.text)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(selected ? MonitorTheme.accent : Color.clear, in: Capsule())
    }
    .buttonStyle(MonitorButtonStyle())
    .disabled(!screen.canSelectTransport)
    .accessibilityIdentifier(transport == .personalHotspot ? "record.transport.hotspot" : "record.transport.ap")
  }

  private var thirdsGridOverlay: some View {
    Canvas { context, size in
      var path = Path()
      for i in 1...2 {
        let x = size.width * CGFloat(i) / 3
        path.move(to: CGPoint(x: x, y: 0))
        path.addLine(to: CGPoint(x: x, y: size.height))
        let y = size.height * CGFloat(i) / 3
        path.move(to: CGPoint(x: 0, y: y))
        path.addLine(to: CGPoint(x: size.width, y: y))
      }
      context.stroke(path, with: .color(Color.white.opacity(0.45)), lineWidth: 0.75)
    }
  }

  private func frameGuidesOverlay(in size: CGSize) -> some View {
    let targetRatio: CGFloat = 2.39
    let currentRatio = size.width / max(size.height, 1)
    let boxW: CGFloat = currentRatio > targetRatio ? size.height * targetRatio : size.width
    let boxH: CGFloat = currentRatio > targetRatio ? size.height : size.width / targetRatio
    return Rectangle()
      .stroke(Color.white.opacity(0.65), lineWidth: 1)
      .frame(width: boxW, height: boxH)
  }

  private func focusReticle(point: FocusPoint, in size: CGSize) -> some View {
    let cols = CGFloat(max(Int(screen.focusColumns), 1))
    let rows = CGFloat(max(Int(screen.focusRows), 1))
    let x = (CGFloat(point.column) - 0.5) / cols * size.width
    let y = (CGFloat(point.row) - 0.5) / rows * size.height
    return RoundedRectangle(cornerRadius: 4)
      .stroke(MonitorTheme.accent, lineWidth: 1.5)
      .frame(width: 44, height: 44)
      .position(x: x, y: y)
  }

  // MARK: - Top Status Deck

  private func topDeck(layout: LiveMonitorLayout, portrait: Bool) -> some View {
    HStack(spacing: 8) {
      Button {
        session.send(.navigate(.camera))
      } label: {
        Image(systemName: "chevron.left")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(MonitorTheme.text)
          .frame(width: 30, height: 30)
          .monitorGlass(in: Circle(), density: .compact)
      }
      .buttonStyle(MonitorButtonStyle())
      .accessibilityLabel("Back to Camera")
      .accessibilityIdentifier("record.back")

      HStack(spacing: 6) {
        Circle()
          .fill(statusColor)
          .frame(width: 7, height: 7)
        Text((screen.camera ?? "FUJIFILM").uppercased())
          .font(MonitorTheme.font(10.5, weight: .semibold))
          .tracking(0.8)
          .foregroundStyle(MonitorTheme.text)
          .lineLimit(1)
        if !portrait {
          Text(screen.transport == .personalHotspot ? "HOTSPOT" : "AP")
            .font(MonitorTheme.font(8.5, weight: .semibold))
            .tracking(0.7)
            .foregroundStyle(MonitorTheme.muted)
        }
      }
      .padding(.horizontal, 10)
      .padding(.vertical, 6)
      .monitorGlass(in: Capsule(), density: .compact)

      Spacer(minLength: 4)

      if screen.isRecording {
        HStack(spacing: 5) {
          Circle().fill(MonitorTheme.recording).frame(width: 7, height: 7)
          MonitorClock(formattedTimecode(screen.recordingSeconds), fontSize: 13)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .monitorGlass(in: Capsule(), density: .compact)
        .accessibilityIdentifier("record.timecode")
      } else if screen.frameCount > 0 {
        Text("\(screen.frameCount)F")
          .font(MonitorTheme.font(9.5, weight: .medium))
          .monospacedDigit()
          .foregroundStyle(MonitorTheme.muted)
          .padding(.horizontal, 8)
          .padding(.vertical, 5)
          .monitorGlass(in: Capsule(), density: .compact)
      }

      if screen.canStop {
        Button {
          session.record(.stop)
        } label: {
          Text("STOP")
            .font(MonitorTheme.font(9.5, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(MonitorTheme.text)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .monitorGlass(in: Capsule(), density: .compact)
        }
        .buttonStyle(MonitorButtonStyle())
        .accessibilityIdentifier("record.stop")
      } else if screen.canStart {
        Button {
          session.record(.start)
        } label: {
          Text("CONNECT")
            .font(MonitorTheme.font(9.5, weight: .semibold))
            .tracking(0.8)
            .foregroundStyle(.black)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(MonitorTheme.accent, in: Capsule())
        }
        .buttonStyle(MonitorButtonStyle())
        .accessibilityIdentifier("record.connect")
      }
    }
    .padding(.horizontal, 4)
  }

  private var statusColor: Color {
    switch screen.phase {
    case .recording: return MonitorTheme.recording
    case .live, .capturing: return Color.green
    case .connecting, .stopping: return MonitorTheme.accent
    case .idle: return MonitorTheme.faint
    }
  }

  // MARK: - False Color Legend

  private func falseColorBar(pictureRect: CGRect, portrait: Bool) -> some View {
    let barWidth = min(pictureRect.width - 16, 360)
    let yPos: CGFloat = portrait
      ? pictureRect.maxY + 26
      : pictureRect.maxY - 26
    let plan = MonitorFalseColorReferencePlan(
      scale: frameBuffer.policy.falseColorScale,
      transfer: frameBuffer.scopeBundle.transfer,
      clipByte: max(1, min(255, frameBuffer.scopeBundle.clipByte))
    )
    let values = MonitorFalseColorReferenceValues(
      subtitle: "STOPS · REC.709",
      segments: plan.segments.enumerated().map { index, seg in
        MonitorFalseColorReferenceSegment(
          id: index,
          lowerFraction: seg.lowerFraction,
          upperFraction: seg.upperFraction,
          red: Double(seg.band.red),
          green: Double(seg.band.green),
          blue: Double(seg.band.blue)
        )
      },
      markers: plan.markers.enumerated().map { index, m in
        MonitorFalseColorReferenceMarker(id: index, label: m.label, fraction: m.fraction)
      }
    )
    return MonitorFalseColorReference(values: values, inspector: false)
      .frame(width: barWidth)
      .position(x: pictureRect.midX, y: yPos)
      .accessibilityIdentifier("record.falseColorLegend")
  }

  // MARK: - Movable Equal-Width Scope Panels

  private var hasActiveScopes: Bool {
    let p = frameBuffer.policy
    return p.waveform || p.parade || p.histogram || p.vectorscope || p.trafficLights
  }

  private enum ScopeID: String, CaseIterable {
    case waveform, parade, histogram, vectorscope, traffic
  }

  private var activeScopeIDs: [ScopeID] {
    let p = frameBuffer.policy
    var ids: [ScopeID] = []
    if p.waveform { ids.append(.waveform) }
    if p.parade { ids.append(.parade) }
    if p.histogram { ids.append(.histogram) }
    if p.vectorscope { ids.append(.vectorscope) }
    if p.trafficLights { ids.append(.traffic) }
    return ids
  }

  private func scopePanelsLayer(
    layout: LiveMonitorLayout,
    pictureRect: CGRect,
    canvasSize: CGSize,
    portrait: Bool
  ) -> some View {
    let ids = activeScopeIDs
    let bundle = frameBuffer.scopeBundle
    let revision = frameBuffer.scopeRevision
    let canvasRect = CGRect(origin: .zero, size: canvasSize)
    let gutter: CGFloat = 8
    let sideMargin: CGFloat = max(12, layout.safeArea.leading + 8)

    // Uniform panel sizing and clean grid so every scope panel has identical width and gutter.
    let topEdge: CGFloat = portrait
      ? pictureRect.maxY + (frameBuffer.policy.image.falseColor ? 54 : 14)
      : max(layout.topDeck.maxY + 8, pictureRect.minY + 8)
    let bottomEdge: CGFloat = portrait
      ? min(layout.assist.minY, layout.capture.minY) - 10
      : min(layout.capture.minY, layout.assist.minY) - 10
    let movementBounds = CGRect(
      x: sideMargin,
      y: topEdge,
      width: max(120, canvasSize.width - sideMargin * 2),
      height: max(84, bottomEdge - topEdge)
    )

    let maxPerRow = portrait ? min(ids.count, 3) : min(ids.count, 4)
    let usableWidth = movementBounds.width
    let panelWidth: CGFloat = portrait
      ? floor((usableWidth - gutter * CGFloat(max(maxPerRow - 1, 0))) / CGFloat(max(maxPerRow, 1)))
      : min(148, floor((usableWidth - gutter * CGFloat(max(maxPerRow - 1, 0))) / CGFloat(max(maxPerRow, 1))))
    let panelHeight: CGFloat = portrait ? min(92, max(68, panelWidth * 0.68)) : 82

    return ZStack(alignment: .topLeading) {
      ForEach(0..<ids.count, id: \.self) { index in
        let scope = ids[index]
        let row = index / max(maxPerRow, 1)
        let col = index % max(maxPerRow, 1)
        let rowCount = min(maxPerRow, ids.count - row * max(maxPerRow, 1))
        let rowWidth = CGFloat(rowCount) * panelWidth + CGFloat(max(rowCount - 1, 0)) * gutter
        let rowStartX = portrait
          ? movementBounds.midX - rowWidth / 2
          : movementBounds.maxX - rowWidth
        let baseCenterX = rowStartX + CGFloat(col) * (panelWidth + gutter) + panelWidth / 2
        let baseCenterY: CGFloat = portrait
          ? movementBounds.minY + panelHeight / 2 + CGFloat(row) * (panelHeight + gutter)
          : movementBounds.maxY - panelHeight / 2 - CGFloat(row) * (panelHeight + gutter)

        let offset = scopeOffsets[scope.rawValue] ?? .zero
        let scale = scopeScales[scope.rawValue] ?? 1.0
        let scaledSize = CGSize(width: panelWidth * scale, height: panelHeight * scale)
        let center = CGPoint(x: baseCenterX + offset.width, y: baseCenterY + offset.height)
        let panelLayout = MonitorScopePanelLayout(
          baseSize: CGSize(width: panelWidth, height: panelHeight),
          preferredSize: scaledSize,
          center: center,
          scale: scale,
          canvas: canvasRect,
          movementBounds: movementBounds,
          resizable: true
        )

        MonitorMovableScopePanel(
          layout: panelLayout,
          enabled: true,
          resizeLabel: scope.rawValue,
          onMove: { move in
            switch move {
            case .changed(let pt):
              scopeOffsets[scope.rawValue] = CGSize(
                width: pt.x - baseCenterX,
                height: pt.y - baseCenterY
              )
            case .began, .ended, .cancelled:
              break
            }
          },
          onResize: { newScale in
            scopeScales[scope.rawValue] = min(1.6, max(0.75, newScale))
          },
          onResetSize: {
            scopeScales[scope.rawValue] = 1.0
            scopeOffsets[scope.rawValue] = .zero
          }
        ) {
          scopePlate(scope: scope, bundle: bundle, revision: revision, size: scaledSize)
        }
      }
    }
  }

  @ViewBuilder
  private func scopePlate(
    scope: ScopeID,
    bundle: ScopeAssistBundle,
    revision: UInt64,
    size: CGSize
  ) -> some View {
    switch scope {
    case .waveform:
      MonitorScopePanelPlate(title: "WAVE", chip: "LUMA", size: size, opacity: 0.90) {
        MonitorWaveformScopePlot(
          samples: bundle.samples,
          trail: bundle.trailSamples,
          mode: .waveform(.luma),
          transfer: bundle.transfer,
          clipByte: bundle.clipByte,
          revision: revision,
          intensity: 0.25,
          size: size
        )
      }
      .accessibilityIdentifier("record.scope.waveform")

    case .parade:
      MonitorScopePanelPlate(title: "PARADE", chip: "RGB", size: size, opacity: 0.90) {
        MonitorWaveformScopePlot(
          samples: bundle.samples,
          trail: bundle.trailSamples,
          mode: .parade(.rgb),
          transfer: bundle.transfer,
          clipByte: bundle.clipByte,
          revision: revision,
          intensity: 1.0,
          size: size
        )
      }
      .accessibilityIdentifier("record.scope.parade")

    case .histogram:
      MonitorScopePanelPlate(title: "HIST", chip: "RGB", size: size, opacity: 0.90) {
        MonitorHistogramScopePlot(
          display: bundle.histogramDisplay,
          traffic: bundle.traffic,
          showTrafficLights: false,
          axis: bundle.levelAxis
        )
      }
      .accessibilityIdentifier("record.scope.histogram")

    case .vectorscope:
      MonitorScopePanelPlate(title: "VECT", chip: "709", size: size, opacity: 0.90) {
        MonitorVectorscopeScopePlot(
          points: bundle.vectorscopePoints,
          trail: bundle.trailVectorscopePoints,
          zoom: .x1,
          brightness: 100,
          revision: revision
        )
      }
      .accessibilityIdentifier("record.scope.vectorscope")

    case .traffic:
      MonitorScopePanelPlate(title: "TRAFFIC", chip: "RGB", size: size, opacity: 0.90) {
        MonitorTrafficLightsMeter(reading: bundle.traffic)
          .padding(.top, 16)
          .padding(.horizontal, 6)
          .padding(.bottom, 4)
      }
      .accessibilityIdentifier("record.scope.traffic")
    }
  }

  // MARK: - OpenCine MonitorAssistPalette

  private var assistToolItems: [MonitorToolItem] {
    let p = frameBuffer.policy
    return [
      MonitorToolItem(
        id: "waveform", title: "WAVE", enabled: p.waveform, hasOptions: false,
        accessibilityLabel: "Waveform", accessibilityIdentifier: "record.assist.waveform"
      ),
      MonitorToolItem(
        id: "parade", title: "PARADE", enabled: p.parade, hasOptions: false,
        accessibilityLabel: "Parade", accessibilityIdentifier: "record.assist.parade"
      ),
      MonitorToolItem(
        id: "histogram", title: "HIST", enabled: p.histogram, hasOptions: false,
        accessibilityLabel: "Histogram", accessibilityIdentifier: "record.assist.histogram"
      ),
      MonitorToolItem(
        id: "vectorscope", title: "VECT", enabled: p.vectorscope, hasOptions: false,
        accessibilityLabel: "Vectorscope", accessibilityIdentifier: "record.assist.vectorscope"
      ),
      MonitorToolItem(
        id: "traffic", title: "TRAFFIC", enabled: p.trafficLights, hasOptions: false,
        accessibilityLabel: "Traffic Lights", accessibilityIdentifier: "record.assist.traffic"
      ),
      MonitorToolItem(
        id: "falseColor", title: "FALSE", enabled: p.image.falseColor, hasOptions: false,
        accessibilityLabel: "False Color", accessibilityIdentifier: "record.assist.falseColor"
      ),
      MonitorToolItem(
        id: "zebras", title: "ZEBRA", enabled: p.image.zebra, hasOptions: false,
        accessibilityLabel: "Zebras", accessibilityIdentifier: "record.assist.zebras"
      ),
      MonitorToolItem(
        id: "peaking", title: "PEAK", enabled: p.image.peaking, hasOptions: false,
        accessibilityLabel: "Focus Peaking", accessibilityIdentifier: "record.assist.peaking"
      ),
      MonitorToolItem(
        id: "grid", title: "GRID", enabled: gridEnabled, hasOptions: false,
        accessibilityLabel: "Grid", accessibilityIdentifier: "record.assist.grid"
      ),
      MonitorToolItem(
        id: "guides", title: "GUIDES", enabled: guidesEnabled, hasOptions: false,
        accessibilityLabel: "Frame Guides", accessibilityIdentifier: "record.assist.guides",
        badge: "2.39"
      ),
    ]
  }

  private func assistPalette(
    layout: LiveMonitorLayout,
    canvasSize: CGSize,
    portrait: Bool
  ) -> some View {
    let items = assistToolItems
    let tablet = layout.presentation?.tablet ?? false
    let maxW: Double = portrait
      ? Double(canvasSize.width - layout.assist.minX - 14)
      : Double(max(120, layout.disp.minX - 10 - layout.assist.minX))
    let maxH: Double = portrait
      ? Double(min(canvasSize.height * 0.62, layout.assist.maxY - max(layout.safeArea.top, 8)))
      : Double(layout.assist.maxY - max(layout.safeArea.top, 8))

    let metrics = MonitorAssistPaletteLayout(
      portrait: portrait,
      tablet: tablet,
      expanded: true,
      toolCount: items.count,
      maximumWidth: maxW,
      maximumHeight: maxH
    )
    let box = metrics.anchored(leading: Double(layout.assist.minX), bottom: Double(layout.assist.maxY))

    return MonitorAssistPalette(
      tools: items,
      layout: metrics,
      usage: $toolUsage,
      expanded: $assistsExpanded,
      onToggle: { id in toggleAssist(id) },
      onOptions: { id in toggleAssist(id) },
      accessibilityPrefix: "record.assist"
    ) { id in
      assistIcon(for: id)
    }
    .position(x: box.x + box.width / 2, y: box.y + box.height / 2)
  }

  private func assistIcon(for id: String) -> some View {
    let icon: MonitorAssistIcon = switch id {
    case "waveform": .waveform
    case "parade": .rgbParade
    case "histogram": .histogram
    case "vectorscope": .vectorscope
    case "traffic": .trafficLights
    case "falseColor": .falseColor
    case "zebras": .zebra
    case "peaking": .peaking
    case "grid": .grid
    case "guides": .frameGuide
    default: .waveform
    }
    return icon
  }

  private func toggleAssist(_ id: String) {
    var next = frameBuffer.policy
    switch id {
    case "waveform": next.waveform.toggle()
    case "parade": next.parade.toggle()
    case "histogram": next.histogram.toggle()
    case "vectorscope": next.vectorscope.toggle()
    case "traffic": next.trafficLights.toggle()
    case "falseColor": next.image.falseColor.toggle()
    case "zebras": next.image.zebra.toggle()
    case "peaking": next.image.peaking.toggle()
    case "grid": gridEnabled.toggle(); return
    case "guides": guidesEnabled.toggle(); return
    default: return
    }
    frameBuffer.policy = next
  }

  // MARK: - Capture Strip & OpenCine MonitorCapturePanel

  private func captureStrip(layout: LiveMonitorLayout) -> some View {
    HStack(spacing: 4) {
      ForEach(screen.controls, id: \.code) { control in
        let selected = selectedControlCode == control.code
        Button {
          withAnimation(.easeOut(duration: 0.16)) {
            selectedControlCode = selected ? nil : control.code
          }
        } label: {
          MonitorReadout(shortControlLabel(control), active: selected) {
            Text(control.value)
              .font(MonitorTheme.font(11.5, weight: .semibold))
              .monospacedDigit()
              .foregroundStyle(selected ? MonitorTheme.accent : MonitorTheme.text)
              .lineLimit(1)
          }
          .padding(.horizontal, 6)
          .padding(.vertical, 4)
          .background(
            selected ? MonitorTheme.accent.opacity(0.18) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8)
          )
        }
        .buttonStyle(MonitorButtonStyle())
        .accessibilityIdentifier("record.control.\(control.label.lowercased())")
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 4)
    .monitorGlass(in: RoundedRectangle(cornerRadius: 14), density: .compact)
  }

  private func shortControlLabel(_ control: RecordControl) -> String {
    switch control.code {
    case 0x500d, 0xd219: return "SS"
    case 0x5007, 0xd218: return "IRIS"
    case 0x5010: return "EV"
    case 0x500f, 0xd02a: return "ISO"
    case 0x5005: return "WB"
    default: return control.label.uppercased()
    }
  }

  private func captureDrawer(
    control: RecordControl,
    layout: LiveMonitorLayout,
    canvasSize: CGSize
  ) -> some View {
    let drawerWidth = min(canvasSize.width - 28, 340)
    let drawerY = layout.capture.minY - 68

    return MonitorCapturePanel(
      title: control.label.uppercased(),
      subtitle: control.writable ? control.value : "\(control.value) · READ-ONLY",
      maximumHeight: 140,
      topCornerRadius: 16,
      bottomCornerRadius: 16,
      kind: .details,
      edge: .bottom,
      close: { selectedControlCode = nil }
    ) {
      if control.writable {
        HStack(spacing: 14) {
          stepButton(symbol: "minus", label: "Decrease \(control.label)") {
            sendStep(for: control.code, increment: false)
          }
          .accessibilityIdentifier("record.step.minus")

          Text(control.value)
            .font(MonitorTheme.font(17, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(MonitorTheme.text)
            .frame(minWidth: 88)
            .accessibilityIdentifier("record.drawer.value")

          stepButton(symbol: "plus", label: "Increase \(control.label)") {
            sendStep(for: control.code, increment: true)
          }
          .accessibilityIdentifier("record.step.plus")
        }
        .padding(.vertical, 6)
      } else {
        HStack(spacing: 8) {
          Image(systemName: "lock.fill")
            .font(.system(size: 12))
            .foregroundStyle(MonitorTheme.muted)
          Text("\(control.value) — Camera setting is read-only")
            .font(MonitorTheme.font(12, weight: .medium))
            .foregroundStyle(MonitorTheme.muted)
        }
        .padding(.vertical, 10)
      }
    }
    .frame(width: drawerWidth)
    .position(x: canvasSize.width / 2, y: drawerY)
    .accessibilityIdentifier("record.captureDrawer")
  }

  private func stepButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Image(systemName: symbol)
        .font(.system(size: 15, weight: .semibold))
        .foregroundStyle(MonitorTheme.text)
        .frame(width: 48, height: 36)
        .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
    }
    .buttonStyle(MonitorButtonStyle())
    .disabled(!screen.canShoot)
    .accessibilityLabel(label)
  }

  private func sendStep(for code: UInt16, increment: Bool) {
    switch code {
    case 0x500d, 0xd219:
      session.record(.command(.stepShutter(increment)))
    case 0x5007, 0xd218:
      session.record(.command(.stepAperture(increment)))
    case 0x5010:
      session.record(.command(.stepCompensation(increment)))
    default:
      session.record(.command(.stepProperty(code: code, increment: increment)))
    }
  }

  // MARK: - Shutter, Record Lamp & DISP

  private func shutterAndRecordControls(layout: LiveMonitorLayout, portrait: Bool) -> some View {
    let recordRect = layout.record
    let shutterSize: CGFloat = 44
    let shutterPos: CGPoint = portrait
      ? CGPoint(x: recordRect.maxX + shutterSize / 2 + 18, y: recordRect.midY)
      : CGPoint(x: recordRect.midX, y: recordRect.minY - shutterSize / 2 - 12)

    return ZStack {
      Button {
        session.record(.command(.shutter))
      } label: {
        Image(systemName: "camera.aperture")
          .font(.system(size: 18, weight: .medium))
          .foregroundStyle(MonitorTheme.text)
          .frame(width: shutterSize, height: shutterSize)
          .monitorGlass(in: Circle(), density: .compact)
      }
      .buttonStyle(MonitorButtonStyle())
      .disabled(!screen.canShoot || screen.isRecording)
      .opacity(screen.canShoot && !screen.isRecording ? 1 : 0.4)
      .position(shutterPos)
      .accessibilityLabel("Take photo")
      .accessibilityIdentifier("record.shutter")

      Button {
        session.record(.command(.toggleMovie))
      } label: {
        MonitorRecordLamp(
          diameter: min(recordRect.width, recordRect.height),
          recording: screen.isRecording
        )
        .frame(width: recordRect.width, height: recordRect.height)
        .contentShape(Circle())
      }
      .buttonStyle(MonitorButtonStyle())
      .disabled(!screen.canShoot)
      .opacity(screen.canShoot ? 1 : 0.4)
      .liveModuleFrame(recordRect)
      .accessibilityLabel(screen.isRecording ? "Stop recording" : "Start recording")
      .accessibilityIdentifier("record.movie")
    }
  }

  private func dispButton(layout: LiveMonitorLayout) -> some View {
    Button {
      withAnimation(.easeOut(duration: 0.16)) {
        dispClean.toggle()
        if dispClean {
          assistsExpanded = false
          selectedControlCode = nil
        }
      }
    } label: {
      Text(dispClean ? "HUD" : "DISP")
        .font(MonitorTheme.font(10.5, weight: .semibold))
        .tracking(0.8)
        .foregroundStyle(dispClean ? MonitorTheme.accent : MonitorTheme.text)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .monitorGlass(in: Capsule(), density: .compact)
    }
    .buttonStyle(MonitorButtonStyle())
    .accessibilityIdentifier("record.disp")
  }

  private func formattedTimecode(_ seconds: UInt32) -> String {
    let h = seconds / 3600
    let m = (seconds % 3600) / 60
    let s = seconds % 60
    return String(format: "%02d:%02d:%02d", h, m, s)
  }
}
#else
struct RecordView: View {
  @EnvironmentObject private var session: Session
  @ObservedObject var frameBuffer: LiveFrameBuffer

  private var screen: RecordScreen { session.view.record }

  var body: some View {
    VStack(spacing: 12) {
      ZStack {
        Color.black
        if let cgImage = frameBuffer.image {
          Image(decorative: cgImage, scale: 1, orientation: .up)
            .resizable()
            .scaledToFit()
        } else {
          Text(screen.status.isEmpty ? "Ready to monitor" : screen.status)
            .foregroundStyle(.secondary)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .clipShape(RoundedRectangle(cornerRadius: 10))

      HStack(spacing: 12) {
        if screen.canStart {
          Button("Connect Live View") { session.record(.start) }
            .buttonStyle(.borderedProminent)
        }
        if screen.canStop {
          Button("Stop") { session.record(.stop) }
            .buttonStyle(.bordered)
        }
        if screen.canShoot {
          Button("Shutter") { session.record(.command(.shutter)) }
          Button(screen.isRecording ? "Stop Rec" : "Record") {
            session.record(.command(.toggleMovie))
          }
        }
      }
    }
    .padding()
  }
}
#endif
