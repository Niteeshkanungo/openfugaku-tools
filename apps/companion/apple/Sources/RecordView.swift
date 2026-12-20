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
  @State private var tools = RecordTools()
  @State private var showTabs = false
  @Environment(\.verticalSizeClass) private var verticalSize
  private var compact: Bool { verticalSize == .compact }

  var body: some View {
    let screen = session.view.record
    GeometryReader { proxy in
      let size = proxy.size
      let extent = frameBuffer.picture?.image.extent.size ?? CGSize(width: 4, height: 3)
      let layout = LiveMonitorLayout.fieldMonitor(
        size: size, safeArea: EdgeInsets(), sourceAspect: extent.width / max(1, extent.height),
        fill: false, showsValues: !screen.controls.isEmpty, showsBottomBars: !frameBuffer.cleanFeed,
        valueCount: screen.controls.count)
      ZStack {
        MonitorTheme.canvas.ignoresSafeArea()
        viewfinder(screen, rect: pictureRect(layout, extent: extent))
        if let geometry = layout.presentation, !frameBuffer.cleanFeed {
          controls(screen, layout: geometry)
        }
        displayButton.inSlot(layout.disp)
        if screen.isRecording {
          MonitorRecordingBorder().ignoresSafeArea().allowsHitTesting(false)
        }
      }
      .frame(width: size.width, height: size.height)
    }
    .environment(\.colorScheme, .dark)
    .toolbar(.hidden, for: .navigationBar)
    .toolbar(frameBuffer.cleanFeed || (compact && !showTabs) ? .hidden : .automatic, for: .tabBar)
    .onAppear { MonitorTheme.prepareResources() }
    .onDisappear { frameBuffer.cleanFeed = false }
    .onChange(of: screen.canShoot) {
      if !screen.canShoot {
        frameBuffer.cleanFeed = false
        selectedControlCode = nil
      }
    }
    #if DEBUG
    .task { if session.studio { await frameBuffer.playStudioSample() } }
    #endif
  }

  private func pictureRect(_ layout: LiveMonitorLayout, extent: CGSize) -> CGRect {
    let canvas = CGRect(origin: .zero, size: layout.viewport)
    let well = frameBuffer.cleanFeed ? canvas : layout.picture.intersection(canvas)
    guard !well.isEmpty else { return .zero }
    let scale = min(well.width / max(1, extent.width), well.height / max(1, extent.height))
    let size = CGSize(width: extent.width * scale, height: extent.height * scale)
    return CGRect(x: well.midX - size.width / 2, y: well.midY - size.height / 2,
                  width: size.width, height: size.height)
  }

  @ViewBuilder private func viewfinder(_ screen: RecordScreen, rect: CGRect) -> some View {
    if let picture = frameBuffer.picture, screen.canShoot {
      let grid = RecordFocusGrid(size: rect.size, columns: screen.focusColumns, rows: screen.focusRows,
                                 mirror: tools.mirror, flip: tools.flip)
      ZStack {
        RecordMonitor(picture: picture)
          .scaleEffect(x: tools.mirror ? -1 : 1, y: tools.flip ? -1 : 1)
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Live View")
          .accessibilityIdentifier("record.picture")
        if !frameBuffer.cleanFeed {
          assistMarksOverlay.allowsHitTesting(false)
          if let point = screen.focusPoint,
             let center = grid.center(column: point.column, row: point.row) {
            focusReticle.position(center).allowsHitTesting(false)
          }
        }
      }
      .contentShape(Rectangle())
      .gesture(SpatialTapGesture().onEnded { tap in
        if tools.expanded || selectedControlCode != nil {
          selectedControlCode = nil
          tools.expanded = false
        } else if let point = grid.cell(at: tap.location) {
          session.record(.command(.focus(column: point.column, row: point.row)))
        }
      })
      .inSlot(rect)
    } else if screen.canStart {
      Button("Connect Live View") { session.record(.start) }
        .font(MonitorTheme.font(13, weight: .semibold))
        .foregroundStyle(MonitorTheme.onAccent)
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .background(MonitorTheme.accent, in: Capsule())
        .buttonStyle(.plain)
    } else {
      ProgressView().tint(MonitorTheme.secondary)
    }
  }

  private var assistMarksOverlay: some View {
    Canvas { context, size in
      let bounds = CGRect(origin: .zero, size: size)
      if tools.grid {
        let segments = MonitorGridGeometry.segments(in: bounds, thirds: true, phi: false, diagonal: false)
        var path = Path()
        for seg in segments {
          path.move(to: seg.from)
          path.addLine(to: seg.to)
        }
        context.stroke(path, with: .color(.white.opacity(0.22)), lineWidth: 0.75)
      }
      if tools.guides {
        let guideWidth = min(bounds.width, bounds.height * tools.guideAspect)
        let guideHeight = guideWidth / tools.guideAspect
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
      if tools.crosshair {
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

  @ViewBuilder private func controls(_ screen: RecordScreen, layout: FieldMonitorLayout) -> some View {
    let legend = frameBuffer.policy.image.falseColor && screen.canShoot
    if frameBuffer.policy.needsScopes, frameBuffer.picture != nil, screen.canShoot {
      RecordScopes(frames: frameBuffer, layout: layout, legend: legend)
    }
    topStatusRow(screen).inSlot(layout.status.cgRect)
    if legend {
      falseColorLegend
        .position(x: layout.viewport.midX, y: layout.status.maxY + 28)
        .allowsHitTesting(false)
    }
    if let error = screen.error {
      Text(error)
        .font(MonitorTheme.font(12, weight: .medium))
        .foregroundStyle(MonitorTheme.digitalCrop)
        .padding(8)
        .background(.black.opacity(0.75), in: Capsule())
        .frame(maxWidth: layout.status.width)
        .position(x: layout.viewport.midX, y: layout.status.maxY + 20)
    }
    if !screen.controls.isEmpty {
      let columns = FieldMonitorLayout.valueColumns(
        count: screen.controls.count, portrait: layout.portrait, tablet: layout.tablet)
      MonitorControlGrid(columns: columns, spacing: 6) {
        ForEach(screen.controls, id: \.code) { control in
          let isSelected = selectedControlCode == control.code
          let isEditable = control.writable && stepCommands(for: control.code) != nil
          Button {
            if isEditable {
              tools.expanded = false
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
      .inSlot(layout.values.cgRect)
    }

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
    .inSlot(layout.settings.cgRect)

    Button {
      session.record(.command(.toggleMovie))
    } label: {
      MonitorRecordLamp(diameter: layout.record.width, recording: screen.isRecording, photo: false)
        .contentShape(Circle())
    }
    .buttonStyle(MonitorButtonStyle())
    .disabled(!screen.canShoot)
    .opacity(screen.canShoot ? 1 : 0.35)
    .accessibilityLabel(screen.isRecording ? "Stop Recording" : "Start Recording")
    .inSlot(layout.record.cgRect)

    if screen.focusPoint != nil && screen.canShoot {
      MonitorChromeButton("Unlock Focus", size: layout.lock.cgRect.size, active: true) {
        session.record(.command(.unlockFocus))
      } label: {
        Image(systemName: "viewfinder")
      }
      .inSlot(layout.lock.cgRect)
    }

    if let code = selectedControlCode,
       let control = screen.controls.first(where: { $0.code == code }),
       let step = stepCommands(for: code), control.writable {
      stepDrawer(control: control, step: step, enabled: screen.canShoot)
        .frame(width: min(380, max(1, layout.viewport.width - 24)))
        .position(x: layout.viewport.midX, y: layout.values.y - 40)
    } else {
      RecordAssists(frames: frameBuffer, tools: $tools, layout: layout)
    }
  }

  private var displayButton: some View {
    MonitorChromeButton(frameBuffer.cleanFeed ? "Show Controls" : "Display Mode",
                        size: CGSize(width: 44, height: 44), active: frameBuffer.cleanFeed) {
      tools.expanded = false
      selectedControlCode = nil
      frameBuffer.cleanFeed.toggle()
    } label: {
      Text("DISP").font(MonitorTheme.font(10, weight: .semibold)).tracking(0.6)
    }
  }

  private var falseColorLegend: some View {
    let mode = frameBuffer.policy.falseColorScale
    let scale = mode.usesSceneStops ? "SCENE STOPS" : mode.rawValue.uppercased()
    let plan = MonitorFalseColorReferencePlan(
      scale: frameBuffer.policy.falseColorScale,
      transfer: frameBuffer.scopeBundle.transfer,
      clipByte: max(1, min(255, frameBuffer.scopeBundle.clipByte))
    )
    let values = MonitorFalseColorReferenceValues(
      subtitle: scale + " · REC.709",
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
        if compact {
          Button(showTabs ? "Hide Tabs" : "Show Tabs") { showTabs.toggle() }
        }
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
        .lineLimit(1)
        .minimumScaleFactor(0.7)
        .foregroundStyle(MonitorTheme.text)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .monitorGlass(in: Capsule())
      }
      .accessibilityLabel("Connection")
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

private extension View {
  func inSlot(_ rect: CGRect) -> some View {
    frame(width: rect.width, height: rect.height).position(x: rect.midX, y: rect.midY)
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
