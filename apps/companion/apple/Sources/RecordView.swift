import CompanionTypes
import SwiftUI
#if os(iOS)
import MonitorPresentation
import MonitorUI
import OpenCineApple
import OpenCineMedia
#endif

#if os(iOS)
struct RecordView: View {
  @ObservedObject var frameBuffer: LiveFrameBuffer
  @EnvironmentObject private var session: Session

  @State private var selectedControlCode: UInt16?
  @State private var showGrid = true
  @State private var showGuides = true
  @State private var showCrosshair = false
  @State private var showAssistDrawer = false
  @State private var cleanFeed = false

  var body: some View {
    let screen = session.view.record
    ZStack {
      MonitorTheme.canvas.ignoresSafeArea()

      viewfinderLayer(screen)

      if !cleanFeed {
        hudOverlay(screen)
      } else {
        cleanFeedExitButton
      }

      if screen.isRecording {
        MonitorRecordingBorder()
          .ignoresSafeArea()
      }
    }
    .environment(\.colorScheme, .dark)
    .toolbar(.hidden, for: .navigationBar)
    .onAppear {
      MonitorTheme.prepareResources()
      #if DEBUG
      if session.studio {
        frameBuffer.loadStudioSampleIfNeeded()
      }
      #endif
    }
  }

  private func viewfinderLayer(_ screen: RecordScreen) -> some View {
    GeometryReader { proxy in
      let feedRect = CGRect(origin: .zero, size: proxy.size)
      ZStack {
        MonitorTheme.canvas
        if let cgImage = frameBuffer.image {
          Image(decorative: cgImage, scale: 1.0)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if screen.phase == .live || screen.phase == .recording {
          LinearGradient(
            colors: [MonitorTheme.color(0x16191D), MonitorTheme.color(0x0B0C0E)],
            startPoint: .top,
            endPoint: .bottom
          )
        } else {
          VStack(spacing: 12) {
            Image(systemName: "camera.viewfinder")
              .font(.system(size: 40, weight: .ultraLight))
              .foregroundStyle(MonitorTheme.muted)
            Text(screen.phase == .connecting ? "Connecting…" : "Standby")
              .font(MonitorTheme.font(15, weight: .medium))
              .foregroundStyle(MonitorTheme.secondary)
            if screen.canStart {
              Button {
                session.record(.start)
              } label: {
                Text("Connect Live View")
                  .font(MonitorTheme.font(13, weight: .semibold))
                  .foregroundStyle(MonitorTheme.onAccent)
                  .padding(.horizontal, 18)
                  .padding(.vertical, 10)
                  .background(MonitorTheme.accent, in: Capsule())
              }
              .buttonStyle(.plain)
              .padding(.top, 4)
            }
          }
        }

        if showGrid || showGuides || showCrosshair {
          assistMarksOverlay(in: feedRect)
            .allowsHitTesting(false)
        }

        if let point = screen.focusPoint, screen.focusColumns > 0, screen.focusRows > 0 {
          let x = (CGFloat(point.column) - 0.5) / CGFloat(screen.focusColumns) * proxy.size.width
          let y = (CGFloat(point.row) - 0.5) / CGFloat(screen.focusRows) * proxy.size.height
          focusReticle
            .position(x: x, y: y)
            .allowsHitTesting(false)
        }
      }
      .contentShape(Rectangle())
      .gesture(
        SpatialTapGesture().onEnded { value in
          guard screen.canShoot, proxy.size.width > 0, proxy.size.height > 0 else { return }
          selectedControlCode = nil
          showAssistDrawer = false
          let col = Int((value.location.x / proxy.size.width) * CGFloat(screen.focusColumns)) + 1
          let row = Int((value.location.y / proxy.size.height) * CGFloat(screen.focusRows)) + 1
          let clampedCol = UInt8(min(max(col, 1), Int(screen.focusColumns)))
          let clampedRow = UInt8(min(max(row, 1), Int(screen.focusRows)))
          session.record(.command(.focus(column: clampedCol, row: clampedRow)))
        }
      )
    }
    .ignoresSafeArea(edges: [.leading, .trailing])
  }

  private func assistMarksOverlay(in rect: CGRect) -> some View {
    Canvas { context, size in
      let bounds = CGRect(origin: .zero, size: size)
      if showGrid {
        let segments = MonitorGridGeometry.segments(in: bounds, thirds: true, phi: false, diagonal: false)
        var path = Path()
        for seg in segments {
          path.move(to: seg.from)
          path.addLine(to: seg.to)
        }
        context.stroke(path, with: .color(.white.opacity(0.22)), lineWidth: 0.75)
      }
      if showGuides {
        let guideWidth = bounds.width * 0.92
        let guideHeight = min(bounds.height * 0.72, guideWidth / 2.39)
        let guideRect = CGRect(
          x: bounds.midX - guideWidth / 2,
          y: bounds.midY - guideHeight / 2,
          width: guideWidth,
          height: guideHeight
        )
        context.stroke(
          Path(guideRect),
          with: .color(MonitorTheme.accent.opacity(0.6)),
          style: StrokeStyle(lineWidth: 1, dash: [6, 4])
        )
      }
      if showCrosshair {
        let arm: CGFloat = 12
        var cross = Path()
        cross.move(to: CGPoint(x: bounds.midX - arm, y: bounds.midY))
        cross.addLine(to: CGPoint(x: bounds.midX + arm, y: bounds.midY))
        cross.move(to: CGPoint(x: bounds.midX, y: bounds.midY - arm))
        cross.addLine(to: CGPoint(x: bounds.midX, y: bounds.midY + arm))
        context.stroke(cross, with: .color(.white.opacity(0.65)), lineWidth: 1)
      }
    }
  }

  private var focusReticle: some View {
    ZStack {
      RoundedRectangle(cornerRadius: 3)
        .stroke(MonitorTheme.digitalCrop, lineWidth: 1.5)
        .frame(width: 48, height: 48)
      Circle()
        .fill(MonitorTheme.digitalCrop)
        .frame(width: 4, height: 4)
    }
    .shadow(color: .black.opacity(0.8), radius: 2)
  }

  private func hudOverlay(_ screen: RecordScreen) -> some View {
    VStack(spacing: 0) {
      topStatusRow(screen)

      if frameBuffer.policy.image.falseColor {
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
        MonitorFalseColorReference(values: values, inspector: false)
          .padding(.horizontal, 14)
          .padding(.top, 8)
      }

      Spacer(minLength: 0)

      if frameBuffer.policy.needsScopes && frameBuffer.image != nil {
        scopeOverlayDeck
          .padding(.horizontal, 12)
          .padding(.bottom, 8)
      }

      if showAssistDrawer {
        assistDrawer
          .padding(.horizontal, 14)
          .padding(.bottom, 10)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      } else if let code = selectedControlCode,
                let control = screen.controls.first(where: { $0.code == code }),
                let step = stepCommands(for: code),
                control.writable
      {
        stepDrawer(control: control, step: step, enabled: screen.canShoot)
          .padding(.horizontal, 14)
          .padding(.bottom, 10)
          .transition(.move(edge: .bottom).combined(with: .opacity))
      }

      bottomDeck(screen)
    }
    .animation(.snappy(duration: 0.2), value: selectedControlCode)
    .animation(.snappy(duration: 0.2), value: showAssistDrawer)
  }

  private var scopeOverlayDeck: some View {
    let bundle = frameBuffer.scopeBundle
    let revision = frameBuffer.scopeRevision
    let policy = frameBuffer.policy
    return HStack(alignment: .bottom, spacing: 8) {
      if policy.waveform {
        let size = CGSize(width: 152, height: 86)
        MonitorScopePanelPlate(title: "WAVEFORM", chip: "LUMA", size: size, opacity: 0.88) {
          MonitorWaveformScopePlot(
            samples: bundle.samples,
            trail: bundle.trailSamples,
            mode: .waveform(.luma),
            transfer: bundle.transfer,
            clipByte: bundle.clipByte,
            revision: revision,
            intensity: 0.9,
            size: size
          )
        }
      }

      if policy.parade {
        let size = CGSize(width: 152, height: 86)
        MonitorScopePanelPlate(title: "PARADE", chip: "RGB", size: size, opacity: 0.88) {
          MonitorWaveformScopePlot(
            samples: bundle.samples,
            trail: bundle.trailSamples,
            mode: .parade(.rgb),
            transfer: bundle.transfer,
            clipByte: bundle.clipByte,
            revision: revision,
            intensity: 0.9,
            size: size
          )
        }
      }

      if policy.histogram {
        let size = CGSize(width: 136, height: 86)
        MonitorScopePanelPlate(title: "HISTOGRAM", chip: "RGB", size: size, opacity: 0.88) {
          MonitorHistogramScopePlot(
            display: bundle.histogramDisplay,
            traffic: bundle.traffic,
            showTrafficLights: policy.trafficLights,
            axis: bundle.levelAxis
          )
        }
      }

      if policy.vectorscope {
        let size = CGSize(width: 92, height: 92)
        MonitorScopePanelPlate(title: "VECTOR", chip: "1x", size: size, opacity: 0.88) {
          MonitorVectorscopeScopePlot(
            points: bundle.vectorscopePoints,
            trail: bundle.trailVectorscopePoints,
            revision: revision
          )
        }
      }

      Spacer(minLength: 0)

      if policy.trafficLights {
        let size = CGSize(width: 56, height: 86)
        MonitorScopePanelPlate(title: "", chip: "", size: size, opacity: 0.88) {
          MonitorTrafficLightsMeter(reading: bundle.traffic)
        }
      }
    }
    .allowsHitTesting(false)
  }

  private func topStatusRow(_ screen: RecordScreen) -> some View {
    HStack(alignment: .center, spacing: 10) {
      HStack(spacing: 8) {
        Circle()
          .fill(screen.isRecording ? MonitorTheme.recording : (screen.canShoot ? Color.green : MonitorTheme.muted))
          .frame(width: 8, height: 8)
        Text(screen.isRecording ? "REC" : (screen.canShoot ? "STBY" : "IDLE"))
          .font(MonitorTheme.font(11, weight: .semibold))
          .tracking(1.1)
          .foregroundStyle(screen.isRecording ? MonitorTheme.recording : MonitorTheme.secondary)
        MonitorClock(formatTimecode(screen.recordingSeconds), fontSize: 17)
      }
      .monitorReadoutShadow()

      Spacer(minLength: 4)

      Menu {
        Section("Connection") {
          Button {
            session.record(.selectTransport(.personalHotspot))
          } label: {
            Label(
              "Personal Hotspot",
              systemImage: screen.transport == .personalHotspot ? "checkmark" : "personalhotspot"
            )
          }
          .disabled(!screen.canSelectTransport)

          Button {
            session.record(.selectTransport(.cameraRemoteAp))
          } label: {
            Label(
              "Camera Remote AP",
              systemImage: screen.transport == .cameraRemoteAp ? "checkmark" : "wifi"
            )
          }
          .disabled(!screen.canSelectTransport)
        }
        Divider()
        if screen.canStop {
          Button("Disconnect", role: .destructive) {
            session.record(.stop)
          }
        } else if screen.canStart {
          Button("Connect") {
            session.record(.start)
          }
        }
      } label: {
        HStack(spacing: 6) {
          Image(systemName: screen.transport == .personalHotspot ? "personalhotspot" : "wifi")
            .font(.system(size: 11, weight: .semibold))
          Text(screen.camera ?? (screen.transport == .personalHotspot ? "Hotspot" : "Camera AP"))
            .font(MonitorTheme.font(12, weight: .semibold))
        }
        .foregroundStyle(MonitorTheme.text)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .monitorGlass(in: Capsule())
      }
      .accessibilityLabel("Connection")

      MonitorChromeButton("Display Mode", size: CGSize(width: 36, height: 36), active: false) {
        cleanFeed = true
      } label: {
        Text("DISP")
          .font(MonitorTheme.font(9, weight: .semibold))
          .tracking(0.6)
      }
    }
    .padding(.horizontal, 14)
    .padding(.top, 8)
    .overlay(alignment: .bottomLeading) {
      if let error = screen.error {
        Text(error)
          .font(MonitorTheme.font(11, weight: .medium))
          .foregroundStyle(MonitorTheme.digitalCrop)
          .monitorReadoutShadow()
          .padding(.horizontal, 14)
          .offset(y: 20)
      }
    }
  }

  private func bottomDeck(_ screen: RecordScreen) -> some View {
    VStack(spacing: 10) {
      if !screen.controls.isEmpty {
        MonitorControlGrid(columns: min(5, max(1, screen.controls.count)), spacing: 6, equalColumns: false) {
          ForEach(screen.controls, id: \.code) { control in
            let isSelected = selectedControlCode == control.code
            let isEditable = control.writable && stepCommands(for: control.code) != nil
            Button {
              if isEditable {
                showAssistDrawer = false
                selectedControlCode = isSelected ? nil : control.code
              }
            } label: {
              MonitorReadout(control.label.uppercased(), active: isSelected) {
                Text(control.value)
              }
            }
            .buttonStyle(.plain)
            .disabled(!screen.canShoot || !isEditable)
          }
        }
        .padding(.horizontal, 10)
      }

      HStack(spacing: 10) {
        assistStrip(screen)

        Spacer(minLength: 4)

        Button {
          session.record(.command(.shutter))
        } label: {
          MonitorRecordLamp(diameter: 54, recording: false, photo: true)
            .contentShape(Circle())
        }
        .buttonStyle(MonitorButtonStyle())
        .disabled(!screen.canShoot || screen.isRecording)
        .opacity(screen.canShoot && !screen.isRecording ? 1 : 0.35)
        .accessibilityLabel("Shutter")

        Button {
          session.record(.command(.toggleMovie))
        } label: {
          MonitorRecordLamp(diameter: 62, recording: screen.isRecording, photo: false)
            .contentShape(Circle())
        }
        .buttonStyle(MonitorButtonStyle())
        .disabled(!screen.canShoot)
        .opacity(screen.canShoot ? 1 : 0.35)
        .accessibilityLabel(screen.isRecording ? "Stop Recording" : "Start Recording")
      }
      .padding(.horizontal, 14)
      .padding(.bottom, 10)
    }
    .padding(.top, 8)
    .background(
      LinearGradient(
        colors: [.clear, Color.black.opacity(0.75)],
        startPoint: .top,
        endPoint: .bottom
      )
      .allowsHitTesting(false)
    )
  }

  private func assistStrip(_ screen: RecordScreen) -> some View {
    HStack(spacing: 6) {
      assistButton(
        title: "Scopes & Assists",
        icon: .waveform,
        active: showAssistDrawer || frameBuffer.policy.needsScopes || frameBuffer.policy.needsGPUFeed
      ) {
        selectedControlCode = nil
        showAssistDrawer.toggle()
      }
      assistButton(title: "False Color", icon: .falseColor, active: frameBuffer.policy.image.falseColor) {
        frameBuffer.policy.image.falseColor.toggle()
      }
      assistButton(title: "Focus Peaking", icon: .peaking, active: frameBuffer.policy.image.peaking) {
        frameBuffer.policy.image.peaking.toggle()
      }
      assistButton(title: "Zebras", icon: .zebra, active: frameBuffer.policy.image.zebra) {
        frameBuffer.policy.image.zebra.toggle()
      }
      if screen.focusPoint != nil {
        MonitorChromeButton("Unlock Focus", size: CGSize(width: 38, height: 38), active: true) {
          session.record(.command(.unlockFocus))
        } label: {
          Image(systemName: "viewfinder")
            .font(.system(size: 15, weight: .semibold))
        }
      }
    }
  }

  private var assistDrawer: some View {
    VStack(alignment: .leading, spacing: 10) {
      HStack {
        Text("MONITOR ASSISTS")
          .font(MonitorTheme.font(10, weight: .semibold))
          .tracking(1.1)
          .foregroundStyle(MonitorTheme.muted)
        Spacer()
        Button("Done") { showAssistDrawer = false }
          .font(MonitorTheme.font(12, weight: .semibold))
          .foregroundStyle(MonitorTheme.accent)
          .buttonStyle(.plain)
      }

      LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 5), spacing: 8) {
        drawerTile("WAVE", icon: .waveform, active: frameBuffer.policy.waveform) {
          frameBuffer.policy.waveform.toggle()
        }
        drawerTile("PARADE", icon: .rgbParade, active: frameBuffer.policy.parade) {
          frameBuffer.policy.parade.toggle()
        }
        drawerTile("HISTO", icon: .histogram, active: frameBuffer.policy.histogram) {
          frameBuffer.policy.histogram.toggle()
        }
        drawerTile("VECTOR", icon: .vectorscope, active: frameBuffer.policy.vectorscope) {
          frameBuffer.policy.vectorscope.toggle()
        }
        drawerTile("LIGHTS", icon: .trafficLights, active: frameBuffer.policy.trafficLights) {
          frameBuffer.policy.trafficLights.toggle()
        }
        drawerTile("FALSE", icon: .falseColor, active: frameBuffer.policy.image.falseColor) {
          frameBuffer.policy.image.falseColor.toggle()
        }
        drawerTile("ZEBRA", icon: .zebra, active: frameBuffer.policy.image.zebra) {
          frameBuffer.policy.image.zebra.toggle()
        }
        drawerTile("PEAK", icon: .peaking, active: frameBuffer.policy.image.peaking) {
          frameBuffer.policy.image.peaking.toggle()
        }
        drawerTile("GRID", icon: .grid, active: showGrid) {
          showGrid.toggle()
        }
        drawerTile("GUIDES", icon: .frameGuide, active: showGuides) {
          showGuides.toggle()
        }
      }
    }
    .padding(12)
    .monitorGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  private func drawerTile(
    _ label: String,
    icon: MonitorAssistIcon,
    active: Bool,
    action: @escaping () -> Void
  ) -> some View {
    Button(action: action) {
      VStack(spacing: 4) {
        icon.frame(width: 18, height: 18)
        Text(label)
          .font(MonitorTheme.font(9, weight: .semibold))
          .tracking(0.5)
      }
      .foregroundStyle(active ? MonitorTheme.accent : MonitorTheme.secondary)
      .frame(maxWidth: .infinity)
      .padding(.vertical, 8)
      .background(
        active ? MonitorTheme.accent.opacity(0.16) : Color.white.opacity(0.05),
        in: RoundedRectangle(cornerRadius: 10, style: .continuous)
      )
      .overlay {
        if active {
          RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(MonitorTheme.accent.opacity(0.6), lineWidth: 1)
        }
      }
    }
    .buttonStyle(.plain)
  }

  private func assistButton(
    title: String,
    icon: MonitorAssistIcon,
    active: Bool,
    action: @escaping () -> Void
  ) -> some View {
    MonitorChromeButton(title, size: CGSize(width: 38, height: 38), active: active, action: action) {
      icon.frame(width: 18, height: 18)
    }
  }

  private func stepDrawer(
    control: RecordControl,
    step: (decrement: RecordCommand, increment: RecordCommand),
    enabled: Bool
  ) -> some View {
    HStack(spacing: 16) {
      Text(control.label.uppercased())
        .font(MonitorTheme.font(11, weight: .semibold))
        .tracking(1.0)
        .foregroundStyle(MonitorTheme.muted)
      Spacer()
      Button {
        session.record(.command(step.decrement))
      } label: {
        Image(systemName: "minus")
          .font(.system(size: 15, weight: .semibold))
          .frame(width: 40, height: 36)
      }
      .buttonStyle(.plain)
      .disabled(!enabled)
      .foregroundStyle(MonitorTheme.text)
      .monitorGlass(in: RoundedRectangle(cornerRadius: 10, style: .continuous))

      Text(control.value)
        .font(MonitorTheme.font(17, weight: .medium))
        .monospacedDigit()
        .foregroundStyle(MonitorTheme.accent)
        .frame(minWidth: 64)

      Button {
        session.record(.command(step.increment))
      } label: {
        Image(systemName: "plus")
          .font(.system(size: 15, weight: .semibold))
          .frame(width: 40, height: 36)
      }
      .buttonStyle(.plain)
      .disabled(!enabled)
      .foregroundStyle(MonitorTheme.text)
      .monitorGlass(in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .monitorGlass(in: RoundedRectangle(cornerRadius: 16, style: .continuous))
  }

  private var cleanFeedExitButton: some View {
    VStack {
      HStack {
        Spacer()
        MonitorChromeButton("Show Controls", size: CGSize(width: 40, height: 36), active: true) {
          cleanFeed = false
        } label: {
          Text("DISP")
            .font(MonitorTheme.font(9, weight: .semibold))
            .tracking(0.6)
        }
      }
      .padding(.horizontal, 14)
      .padding(.top, 8)
      Spacer()
    }
  }

  private func stepCommands(for code: UInt16) -> (decrement: RecordCommand, increment: RecordCommand)? {
    switch code {
    case 0x500d, 0xd219: (.stepShutter(false), .stepShutter(true))
    case 0x5007, 0xd218: (.stepAperture(false), .stepAperture(true))
    case 0x5010: (.stepCompensation(false), .stepCompensation(true))
    default: nil
    }
  }

  private func formatTimecode(_ seconds: UInt32) -> String {
    let hrs = seconds / 3600
    let mins = (seconds % 3600) / 60
    let secs = seconds % 60
    return String(format: "%02d:%02d:%02d", hrs, mins, secs)
  }
}
#else
struct RecordView: View {
  @ObservedObject var frameBuffer: LiveFrameBuffer
  @EnvironmentObject private var session: Session

  var body: some View {
    let screen = session.view.record
    VStack(spacing: 0) {
      HStack {
        Picker(
          "Connection",
          selection: Binding(
            get: { screen.transport },
            set: { session.record(.selectTransport($0)) }
          )
        ) {
          Text("Hotspot").tag(RecordTransport.personalHotspot)
          Text("Camera AP").tag(RecordTransport.cameraRemoteAp)
        }
        .pickerStyle(.segmented)
        .disabled(!screen.canSelectTransport)
        Spacer()
        Button(screen.canStop ? "Disconnect" : "Connect") {
          session.record(screen.canStop ? .stop : .start)
        }
      }
      .padding()
      ZStack {
        Color.black
        if let cgImage = frameBuffer.image {
          Image(decorative: cgImage, scale: 1.0).resizable().scaledToFit()
        } else {
          ContentUnavailableView("Live View", systemImage: "camera.viewfinder")
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }
}
#endif
