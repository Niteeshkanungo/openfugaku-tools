import CompanionTypes
import SwiftUI

#if os(iOS)
import MetalKit
import MonitorPresentation
import MonitorUI
import OpenCineApple
import OpenCineMedia
import UIKit

/// Push-model Metal picture host shared with LiveFrameBuffer's MonitorMetalPicturePresenter.
private struct JavityMetalPictureView: UIViewRepresentable {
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

/// Javity's hybrid Photo + Video Record proposal:
/// - Distinct Photo (clean Fujifilm EVF + tactile shutter) and Video (cinema scopes + tally) modes,
///   with a peer quick-action button beside the primary trigger so you can always snap a still or
///   roll video without hunting for a switch.
/// - Reserves a clean 140×28 pt slot at top center below the safe area for the proposal switcher.
struct JavityRecordView: View {
  enum ShootMode: String, CaseIterable {
    case photo = "PHOTO"
    case video = "VIDEO"
  }

  @EnvironmentObject private var session: Session
  @ObservedObject var frameBuffer: LiveFrameBuffer

  @State private var mode: ShootMode = .photo
  @State private var clean = false
  @State private var showAssistsTray = false
  @State private var gridEnabled = true
  @State private var guidesEnabled = false
  @State private var selectedControlCode: UInt16?
  @State private var shutterFlash = false

  private var screen: RecordScreen { session.view.record }
  private let dialAccent = Color(red: 0.96, green: 0.68, blue: 0.18)

  var body: some View {
    GeometryReader { proxy in
      let safe = proxy.safeAreaInsets
      let size = CGSize(
        width: proxy.size.width + safe.leading + safe.trailing,
        height: proxy.size.height + safe.top + safe.bottom
      )
      let portrait = size.height >= size.width

      ZStack(alignment: .topLeading) {
        Color(red: 0.04, green: 0.045, blue: 0.055)

        // Outer bezel recording tally behind the picture in portrait so glow stays off the photo.
        if screen.isRecording && portrait {
          MonitorRecordingBorder()
            .frame(width: size.width, height: size.height)
            .allowsHitTesting(false)
        }

        if portrait {
          portraitLayout(size: size, safe: safe)
        } else {
          landscapeLayout(size: size, safe: safe)
        }

        if screen.isRecording {
          if portrait {
            RoundedRectangle(cornerRadius: 52)
              .stroke(MonitorTheme.recording, lineWidth: 3)
              .frame(width: size.width, height: size.height)
              .allowsHitTesting(false)
          } else {
            MonitorRecordingBorder()
              .frame(width: size.width, height: size.height)
              .allowsHitTesting(false)
          }
        }
      }
      .frame(width: size.width, height: size.height, alignment: .topLeading)
      .offset(x: -safe.leading, y: -safe.top)
    }
    .ignoresSafeArea()
    .statusBarHidden(true)
    .onAppear {
      MonitorTheme.prepareResources()
      #if DEBUG
      if session.studio && screen.phase != .idle {
        frameBuffer.loadStudioSampleIfNeeded()
      }
      #endif
      if screen.isRecording { mode = .video }
    }
    .onChange(of: screen.phase) { _, phase in
      #if DEBUG
      if session.studio && phase != .idle {
        frameBuffer.loadStudioSampleIfNeeded()
      }
      #endif
    }
    .onChange(of: screen.isRecording) { _, recording in
      if recording { mode = .video }
    }
  }

  // MARK: - Portrait Layout

  private func portraitLayout(size: CGSize, safe: EdgeInsets) -> some View {
    let topPad = max(safe.top, 14)
    let bottomPad = max(safe.bottom, 16)
    let aspect = max(0.5, frameBuffer.sourceAspect)
    let pictureH = min(size.width / aspect, size.height * 0.44)

    return VStack(spacing: 0) {
      // Top status bar with 140×28 pt clear center for the proposal switcher.
      if !clean {
        topBar(portrait: true)
          .padding(.top, topPad + 2)
          .padding(.horizontal, 14)
          .frame(height: topPad + 36)
      } else {
        HStack {
          Spacer()
          dispPill
        }
        .padding(.top, topPad + 2)
        .padding(.horizontal, 14)
      }

      if clean {
        Spacer(minLength: 0)
        viewfinder(width: size.width, height: min(size.width / aspect, size.height - topPad - bottomPad - 96))
        Spacer(minLength: 0)
        portraitTriggerDeck
          .padding(.bottom, bottomPad + 6)
      } else {
        // Hero 3:2 live viewfinder directly beneath the top bar.
        viewfinder(width: size.width, height: pictureH)
          .padding(.top, 8)

        // False color calibrated bar when active.
        if frameBuffer.policy.image.falseColor {
          falseColorLegend
            .padding(.horizontal, 14)
            .padding(.top, 10)
        }

        // Video mode shows the cinema scope band; Photo mode keeps a serene, distraction-free deck.
        if mode == .video && hasActiveVideoScopes {
          portraitVideoScopeBand(totalWidth: size.width - 24)
            .padding(.top, 12)
            .padding(.horizontal, 12)
        }

        Spacer(minLength: 8)

        // Expandable single-row assists tray.
        if showAssistsTray {
          assistsTray
            .padding(.horizontal, 12)
            .padding(.bottom, 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }

        // Tactile step drawer for selected exposure parameter.
        if let code = selectedControlCode,
           let control = screen.controls.first(where: { $0.code == code })
        {
          stepBar(for: control)
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }

        // Exposure dial strip.
        if !screen.controls.isEmpty && screen.phase != .idle {
          exposureStrip
            .padding(.horizontal, 14)
            .padding(.bottom, 12)
        }

        // Mode switcher (PHOTO / VIDEO) + primary trigger flanked by Assists & Peer Quick-Action.
        modeSegmentedPill
          .padding(.bottom, 12)

        portraitTriggerDeck
          .padding(.horizontal, 24)
          .padding(.bottom, bottomPad + 8)
      }
    }
    .frame(width: size.width, height: size.height)
  }

  // MARK: - Landscape Layout

  private func landscapeLayout(size: CGSize, safe: EdgeInsets) -> some View {
    let aspect = max(0.5, frameBuffer.sourceAspect)
    let fitH = size.height
    let fitW = min(size.width, fitH * aspect)
    let actualH = fitW / aspect
    let leadPad = max(safe.leading, 14)
    let trailPad = max(safe.trailing, 14)

    return ZStack {
      // Full-bleed live picture centered on the dark canvas.
      viewfinder(width: fitW, height: actualH)

      if !clean {
        // Top overlay corners (leaving 140×28 pt centered below safe area completely open).
        VStack(spacing: 0) {
          topBar(portrait: false)
            .padding(.top, max(safe.top, 10))
            .padding(.leading, leadPad)
            .padding(.trailing, trailPad)
          Spacer()
        }

        // Left rail: Assists button + expandable tray + scopes (mini EVF histogram in Photo, full scopes in Video).
        HStack {
          VStack(alignment: .leading, spacing: 8) {
            Spacer()
            if mode == .video && hasActiveVideoScopes {
              landscapeVideoScopes
            } else if mode == .photo && frameBuffer.policy.histogram {
              MonitorHistogramScopePlot(
                display: frameBuffer.scopeBundle.histogramDisplay,
                traffic: frameBuffer.scopeBundle.traffic,
                showTrafficLights: false,
                axis: frameBuffer.scopeBundle.levelAxis
              )
              .frame(width: 112, height: 54)
              .padding(6)
              .background(Color.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 10))
              .overlay(
                RoundedRectangle(cornerRadius: 10)
                  .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
              )
            }
            if showAssistsTray {
              assistsTray
                .frame(maxWidth: 360)
            }
            assistsToggleButton
          }
          .padding(.leading, leadPad)
          .padding(.bottom, max(safe.bottom, 12))
          Spacer()
        }

        // Bottom center: Exposure step bar + dial strip.
        VStack(spacing: 8) {
          Spacer()
          if let code = selectedControlCode,
             let control = screen.controls.first(where: { $0.code == code })
          {
            stepBar(for: control)
              .frame(maxWidth: 300)
          }
          if !screen.controls.isEmpty && screen.phase != .idle {
            exposureStrip
              .frame(maxWidth: 420)
          }
        }
        .padding(.bottom, max(safe.bottom, 10))

        // Right ergonomic thumb grip: Mode toggle + Primary Shutter/Record + Peer Quick-Action.
        HStack {
          Spacer()
          VStack(spacing: 14) {
            modeSegmentedPill
            primaryTriggerButton(diameter: 68)
            peerQuickActionButton
          }
          .padding(.trailing, trailPad)
        }
      } else {
        // Clean mode: only a discreet DISP pill + primary trigger on the right.
        HStack {
          Spacer()
          VStack(spacing: 16) {
            dispPill
            primaryTriggerButton(diameter: 64)
          }
          .padding(.trailing, trailPad)
        }
      }
    }
    .frame(width: size.width, height: size.height)
  }

  // MARK: - Top Bar (Clear 140×28 Center for Proposal Switcher)

  private func topBar(portrait: Bool) -> some View {
    HStack(spacing: 8) {
      Button {
        session.send(.navigate(.camera))
      } label: {
        Image(systemName: "chevron.left")
          .font(.system(size: 13, weight: .semibold))
          .foregroundStyle(.white)
          .frame(width: 28, height: 28)
          .background(.ultraThinMaterial, in: Circle())
      }
      .buttonStyle(MonitorButtonStyle())
      .accessibilityLabel("Back to Camera")

      HStack(spacing: 6) {
        Circle()
          .fill(screen.isRecording ? MonitorTheme.recording : (screen.canShoot ? Color.green : .gray))
          .frame(width: 7, height: 7)
        Text((screen.camera ?? "X70").uppercased())
          .font(MonitorTheme.font(10.5, weight: .semibold))
          .tracking(0.8)
          .foregroundStyle(.white)
        if !portrait {
          Text(screen.transport == .personalHotspot ? "HOTSPOT" : "AP")
            .font(MonitorTheme.font(8.5, weight: .medium))
            .foregroundStyle(.white.opacity(0.65))
        }
      }
      .padding(.horizontal, 9)
      .padding(.vertical, 5)
      .background(.ultraThinMaterial, in: Capsule())

      // Guaranteed 144 pt center gap for the proposal switcher capsule.
      Spacer(minLength: 148)

      if screen.isRecording {
        HStack(spacing: 5) {
          Circle().fill(MonitorTheme.recording).frame(width: 6, height: 6)
          Text(formattedTimecode(screen.recordingSeconds))
            .font(MonitorTheme.font(10.5, weight: .semibold))
            .monospacedDigit()
            .foregroundStyle(MonitorTheme.recording)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
      } else {
        dispPill
      }

      if screen.canStop {
        Button {
          session.record(.stop)
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 11, weight: .bold))
            .foregroundStyle(.white.opacity(0.85))
            .frame(width: 28, height: 28)
            .background(.ultraThinMaterial, in: Circle())
        }
        .buttonStyle(MonitorButtonStyle())
        .accessibilityLabel("Disconnect")
      }
    }
  }

  private var dispPill: some View {
    Button {
      withAnimation(.easeOut(duration: 0.16)) {
        clean.toggle()
        if clean {
          showAssistsTray = false
          selectedControlCode = nil
        }
      }
    } label: {
      Text(clean ? "HUD" : "DISP")
        .font(MonitorTheme.font(9.5, weight: .semibold))
        .tracking(0.9)
        .foregroundStyle(clean ? dialAccent : .white.opacity(0.85))
        .padding(.horizontal, 9)
        .padding(.vertical, 5)
        .background(.ultraThinMaterial, in: Capsule())
    }
    .buttonStyle(MonitorButtonStyle())
    .accessibilityIdentifier("javity.disp")
  }

  // MARK: - Viewfinder

  private func viewfinder(width: CGFloat, height: CGFloat) -> some View {
    ZStack {
      Color.black

      if frameBuffer.hasFrame {
        JavityMetalPictureView(frameBuffer: frameBuffer)
          .frame(width: width, height: height)
      } else {
        idleConnectCard
      }

      if frameBuffer.hasFrame && !clean {
        if gridEnabled {
          thirdsGridOverlay
            .allowsHitTesting(false)
        }
        if guidesEnabled {
          cinemaGuidesOverlay(width: width, height: height)
            .allowsHitTesting(false)
        }
        if let point = screen.focusPoint, screen.canShoot {
          fujifilmFocusBracket(point: point, size: CGSize(width: width, height: height))
            .allowsHitTesting(false)
        }
        // In portrait Photo mode, show an ultra-clean Fujifilm EVF mini-histogram in the corner when enabled.
        if mode == .photo && frameBuffer.policy.histogram && width < 500 {
          VStack {
            Spacer()
            HStack {
              Spacer()
              MonitorHistogramScopePlot(
                display: frameBuffer.scopeBundle.histogramDisplay,
                traffic: frameBuffer.scopeBundle.traffic,
                showTrafficLights: false,
                axis: frameBuffer.scopeBundle.levelAxis
              )
              .frame(width: 96, height: 48)
              .padding(5)
              .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 8))
              .overlay(
                RoundedRectangle(cornerRadius: 8)
                  .stroke(Color.white.opacity(0.14), lineWidth: 0.75)
              )
              .padding(10)
            }
          }
          .allowsHitTesting(false)
        }
      }

      if shutterFlash {
        Color.white.opacity(0.65)
          .allowsHitTesting(false)
      }
    }
    .frame(width: width, height: height)
    .clipped()
    .contentShape(Rectangle())
    .gesture(
      SpatialTapGesture().onEnded { value in
        if selectedControlCode != nil || showAssistsTray {
          withAnimation(.easeOut(duration: 0.14)) {
            selectedControlCode = nil
            showAssistsTray = false
          }
          return
        }
        guard screen.canShoot, width > 1, height > 1 else { return }
        let cols = max(Int(screen.focusColumns), 1)
        let rows = max(Int(screen.focusRows), 1)
        let col = min(cols, max(1, Int(value.location.x / width * CGFloat(cols)) + 1))
        let row = min(rows, max(1, Int(value.location.y / height * CGFloat(rows)) + 1))
        session.record(.command(.focus(column: UInt8(col), row: UInt8(row))))
      }
    )
  }

  private var idleConnectCard: some View {
    VStack(spacing: 12) {
      Image(systemName: "camera.viewfinder")
        .font(.system(size: 32, weight: .light))
        .foregroundStyle(.white.opacity(0.65))
      Text(screen.status.isEmpty ? "Connect to shoot" : screen.status)
        .font(MonitorTheme.font(13, weight: .medium))
        .foregroundStyle(.white)
      if screen.canSelectTransport {
        HStack(spacing: 4) {
          transportChip("Hotspot", transport: .personalHotspot)
          transportChip("Camera AP", transport: .cameraRemoteAp)
        }
        .padding(3)
        .background(.ultraThinMaterial, in: Capsule())
      }
      if screen.canStart {
        Button {
          session.record(.start)
        } label: {
          Text("CONNECT")
            .font(MonitorTheme.font(11.5, weight: .semibold))
            .tracking(1.1)
            .foregroundStyle(.black)
            .padding(.horizontal, 22)
            .padding(.vertical, 9)
            .background(dialAccent, in: Capsule())
        }
        .buttonStyle(MonitorButtonStyle())
      }
    }
    .padding(16)
  }

  private func transportChip(_ title: String, transport: RecordTransport) -> some View {
    let selected = screen.transport == transport
    return Button {
      session.record(.selectTransport(transport))
    } label: {
      Text(title.uppercased())
        .font(MonitorTheme.font(9.5, weight: .semibold))
        .foregroundStyle(selected ? .black : .white)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(selected ? dialAccent : Color.clear, in: Capsule())
    }
    .buttonStyle(MonitorButtonStyle())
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
      context.stroke(path, with: .color(Color.white.opacity(0.32)), lineWidth: 0.75)
    }
  }

  private func cinemaGuidesOverlay(width: CGFloat, height: CGFloat) -> some View {
    let ratio: CGFloat = 2.39
    let current = width / max(height, 1)
    let boxW = current > ratio ? height * ratio : width
    let boxH = current > ratio ? height : width / ratio
    return Rectangle()
      .stroke(dialAccent.opacity(0.8), lineWidth: 1)
      .frame(width: boxW, height: boxH)
  }

  /// Fujifilm EVF-style corner-bracket autofocus reticle.
  private func fujifilmFocusBracket(point: FocusPoint, size: CGSize) -> some View {
    let cols = CGFloat(max(Int(screen.focusColumns), 1))
    let rows = CGFloat(max(Int(screen.focusRows), 1))
    let x = (CGFloat(point.column) - 0.5) / cols * size.width
    let y = (CGFloat(point.row) - 0.5) / rows * size.height
    let side: CGFloat = 46
    let arm: CGFloat = 10
    return Canvas { ctx, rect in
      var p = Path()
      // Top-left
      p.move(to: CGPoint(x: 0, y: arm)); p.addLine(to: .zero); p.addLine(to: CGPoint(x: arm, y: 0))
      // Top-right
      p.move(to: CGPoint(x: rect.width - arm, y: 0)); p.addLine(to: CGPoint(x: rect.width, y: 0)); p.addLine(to: CGPoint(x: rect.width, y: arm))
      // Bottom-left
      p.move(to: CGPoint(x: 0, y: rect.height - arm)); p.addLine(to: CGPoint(x: 0, y: rect.height)); p.addLine(to: CGPoint(x: arm, y: rect.height))
      // Bottom-right
      p.move(to: CGPoint(x: rect.width - arm, y: rect.height)); p.addLine(to: CGPoint(x: rect.width, y: rect.height)); p.addLine(to: CGPoint(x: rect.width, y: rect.height - arm))
      ctx.stroke(p, with: .color(dialAccent), lineWidth: 2)
    }
    .frame(width: side, height: side)
    .position(x: x, y: y)
  }

  // MARK: - Video Mode Scopes & False Color Legend

  private var hasActiveVideoScopes: Bool {
    let p = frameBuffer.policy
    return p.waveform || p.histogram || p.trafficLights
  }

  private func portraitVideoScopeBand(totalWidth: CGFloat) -> some View {
    let p = frameBuffer.policy
    let count = (p.waveform ? 1 : 0) + (p.histogram ? 1 : 0) + (p.trafficLights ? 1 : 0)
    let gap: CGFloat = 8
    let panelW = floor((totalWidth - gap * CGFloat(max(count - 1, 0))) / CGFloat(max(count, 1)))
    let panelH: CGFloat = 86
    let size = CGSize(width: panelW, height: panelH)

    return HStack(spacing: gap) {
      if p.waveform {
        waveformPlate(size: size)
      }
      if p.histogram {
        MonitorScopePanelPlate(title: "HISTO", chip: "RGBL", size: size) {
          MonitorHistogramScopePlot(
            display: frameBuffer.scopeBundle.histogramDisplay,
            traffic: frameBuffer.scopeBundle.traffic,
            showTrafficLights: false,
            axis: frameBuffer.scopeBundle.levelAxis
          )
        }
        .frame(width: panelW, height: panelH)
      }
      if p.trafficLights {
        MonitorScopePanelPlate(title: "TL", chip: "", size: size) {
          MonitorTrafficLightsMeter(reading: frameBuffer.scopeBundle.traffic)
            .padding(.top, 16)
            .padding(.horizontal, 6)
            .padding(.bottom, 6)
        }
        .frame(width: panelW, height: panelH)
      }
    }
  }

  private var landscapeVideoScopes: some View {
    let size = CGSize(width: 156, height: 84)
    return VStack(alignment: .leading, spacing: 8) {
      if frameBuffer.policy.waveform {
        waveformPlate(size: size)
      }
      if frameBuffer.policy.histogram {
        MonitorScopePanelPlate(title: "HISTO", chip: "RGBL", size: size) {
          MonitorHistogramScopePlot(
            display: frameBuffer.scopeBundle.histogramDisplay,
            traffic: frameBuffer.scopeBundle.traffic,
            showTrafficLights: false,
            axis: frameBuffer.scopeBundle.levelAxis
          )
        }
        .frame(width: size.width, height: size.height)
      }
    }
  }

  private func waveformPlate(size: CGSize) -> some View {
    let plot = MonitorWaveformAxis.plotRect(in: size)
    return MonitorScopePanelPlate(title: "WAVE", chip: "LUMA", size: size) {
      ZStack(alignment: .topLeading) {
        if let image = frameBuffer.waveformImage {
          Image(decorative: image, scale: 1, orientation: .up)
            .interpolation(.high)
            .resizable()
            .frame(width: plot.width, height: plot.height)
            .offset(x: plot.minX, y: plot.minY)
        }
        Canvas { ctx, s in
          let r = MonitorWaveformAxis.plotRect(in: s)
          for (ire, color, dash) in [
            (100.0, MonitorScopePalette.clip.opacity(0.75), true),
            (41.0, MonitorScopePalette.middle.opacity(0.65), false),
            (0.0, MonitorScopePalette.clip.opacity(0.75), true),
          ] {
            let y = MonitorWaveformAxis.scaleLineY(ire, r)
            var path = Path()
            path.move(to: CGPoint(x: r.minX, y: y))
            path.addLine(to: CGPoint(x: r.maxX, y: y))
            ctx.stroke(
              path, with: .color(color),
              style: dash ? StrokeStyle(lineWidth: 1, dash: [4, 3]) : StrokeStyle(lineWidth: 1))
          }
        }
        .frame(width: size.width, height: size.height)
        .allowsHitTesting(false)
      }
    }
    .frame(width: size.width, height: size.height)
  }

  private var falseColorLegend: some View {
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
  }

  // MARK: - Exposure Dial Strip & Step Bar

  private var exposureStrip: some View {
    HStack(spacing: 4) {
      ForEach(screen.controls, id: \.code) { control in
        let selected = selectedControlCode == control.code
        Button {
          withAnimation(.easeOut(duration: 0.16)) {
            selectedControlCode = selected ? nil : control.code
            if selectedControlCode != nil { showAssistsTray = false }
          }
        } label: {
          VStack(spacing: 2) {
            Text(control.value)
              .font(MonitorTheme.font(13, weight: .semibold))
              .monospacedDigit()
              .foregroundStyle(selected ? dialAccent : .white)
              .lineLimit(1)
            Text(shortLabel(for: control))
              .font(MonitorTheme.font(8.5, weight: .semibold))
              .tracking(0.8)
              .foregroundStyle(selected ? dialAccent.opacity(0.85) : .white.opacity(0.55))
          }
          .frame(maxWidth: .infinity)
          .padding(.vertical, 7)
          .background(
            selected ? dialAccent.opacity(0.16) : Color.clear,
            in: RoundedRectangle(cornerRadius: 10)
          )
        }
        .buttonStyle(MonitorButtonStyle())
        .accessibilityIdentifier("javity.control.\(control.label.lowercased())")
      }
    }
    .padding(4)
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    .overlay(
      RoundedRectangle(cornerRadius: 14)
        .stroke(Color.white.opacity(0.1), lineWidth: 0.75)
    )
  }

  private func stepBar(for control: RecordControl) -> some View {
    HStack(spacing: 12) {
      Text(control.label.uppercased())
        .font(MonitorTheme.font(9.5, weight: .semibold))
        .tracking(1.0)
        .foregroundStyle(.white.opacity(0.65))

      Spacer()

      if control.writable {
        Button { sendStep(for: control.code, increment: false) } label: {
          Image(systemName: "minus")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 40, height: 32)
            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(MonitorButtonStyle())

        Text(control.value)
          .font(MonitorTheme.font(15, weight: .semibold))
          .monospacedDigit()
          .foregroundStyle(dialAccent)
          .frame(minWidth: 68)

        Button { sendStep(for: control.code, increment: true) } label: {
          Image(systemName: "plus")
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 40, height: 32)
            .background(Color.white.opacity(0.12), in: RoundedRectangle(cornerRadius: 8))
        }
        .buttonStyle(MonitorButtonStyle())
      } else {
        Label("\(control.value) · Read-only", systemImage: "lock.fill")
          .font(MonitorTheme.font(11.5, weight: .medium))
          .foregroundStyle(.white.opacity(0.6))
      }

      Button {
        withAnimation(.easeOut(duration: 0.14)) { selectedControlCode = nil }
      } label: {
        Image(systemName: "xmark")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(.white.opacity(0.65))
          .frame(width: 28, height: 28)
      }
      .buttonStyle(MonitorButtonStyle())
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 8)
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 14))
    .overlay(
      RoundedRectangle(cornerRadius: 14)
        .stroke(dialAccent.opacity(0.35), lineWidth: 0.75)
    )
  }

  private func shortLabel(for control: RecordControl) -> String {
    switch control.code {
    case 0x500d, 0xd219: return "SS"
    case 0x5007, 0xd218: return "IRIS"
    case 0x5010: return "EV"
    case 0x500f, 0xd02a: return "ISO"
    case 0x5005: return "WB"
    default: return control.label.uppercased()
    }
  }

  private func sendStep(for code: UInt16, increment: Bool) {
    switch code {
    case 0x500d, 0xd219: session.record(.command(.stepShutter(increment)))
    case 0x5007, 0xd218: session.record(.command(.stepAperture(increment)))
    case 0x5010: session.record(.command(.stepCompensation(increment)))
    default: session.record(.command(.stepProperty(code: code, increment: increment)))
    }
  }

  // MARK: - Mode Switcher, Assists & Trigger Deck

  private var modeSegmentedPill: some View {
    HStack(spacing: 2) {
      ForEach(ShootMode.allCases, id: \.self) { candidate in
        let active = mode == candidate
        let blocked = screen.isRecording && candidate == .photo
        Button {
          guard !blocked else { return }
          withAnimation(.easeOut(duration: 0.18)) { mode = candidate }
        } label: {
          Text(candidate.rawValue)
            .font(MonitorTheme.font(10, weight: .semibold))
            .tracking(1.1)
            .foregroundStyle(active ? .black : .white.opacity(blocked ? 0.3 : 0.75))
            .padding(.horizontal, 14)
            .padding(.vertical, 6)
            .background(
              active ? (candidate == .video ? MonitorTheme.recording : dialAccent) : Color.clear,
              in: Capsule()
            )
        }
        .buttonStyle(MonitorButtonStyle())
        .disabled(blocked)
        .accessibilityIdentifier("javity.mode.\(candidate.rawValue.lowercased())")
      }
    }
    .padding(3)
    .background(.ultraThinMaterial, in: Capsule())
    .overlay(Capsule().stroke(Color.white.opacity(0.1), lineWidth: 0.75))
  }

  private var portraitTriggerDeck: some View {
    HStack {
      assistsToggleButton
      Spacer()
      primaryTriggerButton(diameter: 74)
      Spacer()
      peerQuickActionButton
    }
  }

  private var assistsToggleButton: some View {
    let anyActive = frameBuffer.policy.image.falseColor || frameBuffer.policy.image.peaking
      || frameBuffer.policy.image.zebra || guidesEnabled
    return Button {
      withAnimation(.easeOut(duration: 0.16)) {
        showAssistsTray.toggle()
        if showAssistsTray { selectedControlCode = nil }
      }
    } label: {
      Image(systemName: "slider.horizontal.3")
        .font(.system(size: 18, weight: .medium))
        .foregroundStyle(showAssistsTray || anyActive ? dialAccent : .white)
        .frame(width: 48, height: 48)
        .background(.ultraThinMaterial, in: Circle())
        .overlay(
          Circle().stroke(showAssistsTray ? dialAccent.opacity(0.6) : Color.white.opacity(0.12), lineWidth: 1)
        )
    }
    .buttonStyle(MonitorButtonStyle())
    .accessibilityLabel("Assists")
    .accessibilityIdentifier("javity.assists")
  }

  /// Primary trigger adapts cleanly to Photo (tactile mechanical shutter) vs Video (OpenCine record lamp).
  private func primaryTriggerButton(diameter: CGFloat) -> some View {
    Button {
      if mode == .photo && !screen.isRecording {
        triggerStill()
      } else {
        session.record(.command(.toggleMovie))
      }
    } label: {
      if mode == .video || screen.isRecording {
        MonitorRecordLamp(diameter: diameter, recording: screen.isRecording)
          .frame(width: diameter, height: diameter)
          .contentShape(Circle())
      } else {
        ZStack {
          Circle()
            .stroke(Color.white, lineWidth: 3.5)
            .frame(width: diameter, height: diameter)
          Circle()
            .fill(Color.white)
            .frame(width: diameter - 12, height: diameter - 12)
        }
        .contentShape(Circle())
      }
    }
    .buttonStyle(MonitorButtonStyle())
    .disabled(!screen.canShoot)
    .opacity(screen.canShoot ? 1 : 0.4)
    .accessibilityLabel(mode == .photo && !screen.isRecording ? "Take photo" : (screen.isRecording ? "Stop recording" : "Start recording"))
    .accessibilityIdentifier("javity.primaryTrigger")
  }

  /// Peer quick-action beside the primary trigger: instant Video Roll from Photo mode, or Still Grab from Video mode.
  private var peerQuickActionButton: some View {
    Button {
      guard !screen.isRecording else { return }
      if mode == .photo {
        mode = .video
        session.record(.command(.toggleMovie))
      } else {
        triggerStill()
      }
    } label: {
      if mode == .photo {
        ZStack {
          Circle()
            .fill(.ultraThinMaterial)
            .frame(width: 48, height: 48)
            .overlay(Circle().stroke(Color.white.opacity(0.15), lineWidth: 1))
          Circle()
            .fill(MonitorTheme.recording)
            .frame(width: 18, height: 18)
        }
      } else {
        Image(systemName: "camera.aperture")
          .font(.system(size: 18, weight: .medium))
          .foregroundStyle(.white)
          .frame(width: 48, height: 48)
          .background(.ultraThinMaterial, in: Circle())
          .overlay(Circle().stroke(Color.white.opacity(0.15), lineWidth: 1))
      }
    }
    .buttonStyle(MonitorButtonStyle())
    .disabled(!screen.canShoot || screen.isRecording)
    .opacity(screen.canShoot && !screen.isRecording ? 1 : 0.35)
    .accessibilityLabel(mode == .photo ? "Quick record video" : "Take still photo")
    .accessibilityIdentifier("javity.peerTrigger")
  }

  private func triggerStill() {
    session.record(.command(.shutter))
    withAnimation(.easeOut(duration: 0.08)) { shutterFlash = true }
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) {
      withAnimation(.easeOut(duration: 0.18)) { shutterFlash = false }
    }
  }

  private var assistsTray: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        if mode == .video {
          assistChip("WAVE", active: frameBuffer.policy.waveform) {
            frameBuffer.policy.waveform.toggle()
          }
          assistChip("TL", active: frameBuffer.policy.trafficLights) {
            frameBuffer.policy.trafficLights.toggle()
          }
        }
        assistChip("HIST", active: frameBuffer.policy.histogram) {
          frameBuffer.policy.histogram.toggle()
        }
        assistChip("PEAK", active: frameBuffer.policy.image.peaking) {
          frameBuffer.policy.image.peaking.toggle()
        }
        assistChip("ZEBRA", active: frameBuffer.policy.image.zebra) {
          frameBuffer.policy.image.zebra.toggle()
        }
        assistChip("FALSE", active: frameBuffer.policy.image.falseColor) {
          frameBuffer.policy.image.falseColor.toggle()
        }
        assistChip("GRID", active: gridEnabled) {
          gridEnabled.toggle()
        }
        assistChip("2.39", active: guidesEnabled) {
          guidesEnabled.toggle()
        }
      }
      .padding(.horizontal, 8)
      .padding(.vertical, 6)
    }
    .background(.ultraThinMaterial, in: Capsule())
    .overlay(Capsule().stroke(Color.white.opacity(0.1), lineWidth: 0.75))
  }

  private func assistChip(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
    Button(action: action) {
      Text(title)
        .font(MonitorTheme.font(9.5, weight: .semibold))
        .tracking(0.8)
        .foregroundStyle(active ? .black : .white.opacity(0.85))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(active ? dialAccent : Color.white.opacity(0.08), in: Capsule())
    }
    .buttonStyle(MonitorButtonStyle())
  }

  private func formattedTimecode(_ seconds: UInt32) -> String {
    let h = seconds / 3600
    let m = (seconds % 3600) / 60
    let s = seconds % 60
    return String(format: "%02d:%02d:%02d", h, m, s)
  }
}
#else
struct JavityRecordView: View {
  @EnvironmentObject private var session: Session
  @ObservedObject var frameBuffer: LiveFrameBuffer

  var body: some View {
    RecordView(frameBuffer: frameBuffer)
  }
}
#endif
