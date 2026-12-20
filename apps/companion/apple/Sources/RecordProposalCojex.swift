import CompanionTypes
import SwiftUI

#if os(iOS)
struct CojexRecordView: View {
  @ObservedObject var frameBuffer: LiveFrameBuffer
  @EnvironmentObject private var session: Session

  var body: some View {
    TwinShutter(
      screen: session.view.record, aspect: frameBuffer.sourceAspect,
      live: frameBuffer.hasFrame, fps: frameBuffer.frameRate,
      peaking: $frameBuffer.policy.image.peaking, zebra: $frameBuffer.policy.image.zebra,
      send: session.send, adjust: session.stepRecordControl
    ) {
      RecordLivePicture(frameBuffer: frameBuffer)
    }
    .statusBarHidden()
    .persistentSystemOverlays(.hidden)
  }
}
#endif

/// One finder with fixed positions for both releases. Keep the frame intact when recording.
private struct TwinShutter<Picture: View>: View {
  let screen: RecordScreen
  let aspect: CGFloat
  let live: Bool
  let fps: Double?
  @Binding var peaking: Bool
  @Binding var zebra: Bool
  let send: (CompanionTypes.Event) -> Void
  let adjust: (UInt16, Bool) -> Void
  @ViewBuilder let picture: () -> Picture

  @State private var grid = false
  @State private var selected: UInt16?
  @State private var detent = 0
  @GestureState private var travel: CGFloat = 0
  @State private var shutterPress = 0
  private let gold = Color(red: 1, green: 0.79, blue: 0.29)
  private let red = Color(red: 1, green: 0.25, blue: 0.22)
  private let ink = Color(white: 0.055)
  private var current: RecordControl? {
    screen.controls.first { $0.code == (selected ?? 0x5010) } ?? screen.controls.first
  }

  var body: some View {
    GeometryReader { proxy in
      let wide = proxy.size.width > proxy.size.height
      let compact = proxy.size.height < (wide ? 375 : 680)
      let portraitHeight = min(proxy.size.width / max(aspect, 0.1),
                               max(0, proxy.size.height - (compact ? 310 : 382)))
      VStack(spacing: 0) {
        header
        // Keep one MTKView attached to the presenter as the controls move around it.
        HStack(spacing: 6) {
          if wide { settings(vertical: true).frame(width: 86) }
          finder
            .frame(maxHeight: wide ? .infinity : portraitHeight)
            .overlay(alignment: .bottom) {
              if wide, selected != nil, let current {
                wheel(current).background(ink.opacity(0.92), in: Capsule()).padding(10)
              }
            }
          if wide { releases(vertical: true, compact: compact).frame(width: 92) }
        }
        if !wide {
          tools
          Spacer(minLength: 0)
          settings(vertical: false)
          if let current { wheel(current).padding(.horizontal, 14) }
          Spacer(minLength: 0)
          releases(vertical: false, compact: compact)
          Spacer(minLength: 0)
        }
      }
      .frame(width: proxy.size.width, height: proxy.size.height)
      .overlay(alignment: .top) {
        if let error = screen.error {
          Text(error).font(.callout).padding(10)
            .background(ink.opacity(0.94), in: RoundedRectangle(cornerRadius: 10))
            .padding(.top, 44).allowsHitTesting(false)
        }
      }
    }
    .background(ink.ignoresSafeArea())
    .foregroundStyle(.white)
    .buttonStyle(.plain)
    .onChange(of: screen.phase) { _, phase in
      if phase == .idle || phase == .recording { selected = nil }
    }
  }

  private var header: some View {
    HStack(spacing: 4) {
      Button { send(.navigate(.camera)) } label: { icon("xmark") }
        .accessibilityLabel("Close monitor")
        .disabled(screen.isRecording)
      HStack(spacing: 6) {
        Circle().fill(screen.canShoot ? Color.mint : .gray).frame(width: 7, height: 7)
        Text(screen.camera ?? "Camera").lineLimit(1).minimumScaleFactor(0.7)
      }
      Spacer(minLength: 140)
      if screen.isRecording {
        Text(String(format: "%02d:%02d", screen.recordingSeconds / 60, screen.recordingSeconds % 60))
          .monospacedDigit().foregroundStyle(.white).minimumScaleFactor(0.7).lineLimit(1)
          .padding(.horizontal, 7).padding(.vertical, 4)
          .background(Color(red: 0.78, green: 0.09, blue: 0.12), in: Capsule())
      } else if let fps, live && screen.canShoot {
        Text("\(Int(fps.rounded())) FPS").monospacedDigit().lineLimit(1).minimumScaleFactor(0.7)
          .foregroundStyle(.white.opacity(0.7))
      }
      Menu {
        if screen.canStop {
          Button("Disconnect", systemImage: "wifi.slash", role: .destructive) { send(.record(.stop)) }
            .disabled(screen.isRecording)
        }
        Toggle("Grid", isOn: $grid)
        Toggle("Focus peaking", isOn: $peaking)
        Toggle("Zebras", isOn: $zebra)
      } label: { icon("ellipsis.circle") }
      .fixedSize()
      .accessibilityLabel("Monitor options")
    }
    .font(.system(size: 13, weight: .semibold))
    .padding(.horizontal, 4)
    .frame(height: 48)
  }

  private func icon(_ name: String) -> some View {
    Image(systemName: name).font(.system(size: 18, weight: .medium))
      .frame(width: 44, height: 44).contentShape(Rectangle())
  }

  private var finder: some View {
    GeometryReader { proxy in
      let size = proxy.size
      let width = min(size.width, size.height * aspect)
      let height = width / max(0.1, aspect)
      ZStack {
        if live && !screen.canStart && screen.phase != .connecting {
          picture()
            .overlay {
              Color.black
                .keyframeAnimator(initialValue: 0.0, trigger: shutterPress) { view, opacity in
                  view.opacity(opacity)
                } keyframes: { _ in
                  LinearKeyframe(0.6, duration: 0.055)
                  LinearKeyframe(0.0, duration: 0.13)
                }
                .allowsHitTesting(false)
              marks
                .allowsHitTesting(false)
            }
            .frame(width: width, height: height)
            .clipped()
            .contentShape(Rectangle())
            .onTapGesture { point in
              selected = nil
              guard screen.canShoot, width > 0, height > 0 else { return }
              func cell(_ value: CGFloat, _ count: UInt8) -> UInt8 {
                UInt8(max(1, min(Int(count), 1 + Int(value * CGFloat(count)))))
              }
              send(.record(.command(.focus(
                column: cell(point.x / width, screen.focusColumns),
                row: cell(point.y / height, screen.focusRows)))))
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Viewfinder")
            .accessibilityIdentifier("record.viewfinder")
        } else {
          VStack(spacing: 12) {
            if screen.canSelectTransport {
              Picker("Connection", selection: Binding(
                get: { screen.transport }, set: { send(.record(.selectTransport($0))) }
              )) {
                Text("Hotspot").tag(RecordTransport.personalHotspot)
                Text("Camera AP").tag(RecordTransport.cameraRemoteAp)
              }.pickerStyle(.segmented).frame(maxWidth: 260)
            }
            if screen.canStart {
              Button("Connect") { send(.record(.start)) }
                .buttonStyle(.borderedProminent).tint(gold).foregroundStyle(.black)
            } else {
              ProgressView()
              Text(screen.status).font(.callout).multilineTextAlignment(.center)
            }
          }
        }
      }
      .frame(width: size.width, height: size.height)
      .background(.black)
    }
  }

  private var marks: some View {
    Canvas { context, size in
      if grid {
        var thirds = Path()
        for i in 1...2 {
          let x = size.width * CGFloat(i) / 3
          let y = size.height * CGFloat(i) / 3
          thirds.move(to: .init(x: x, y: 0))
          thirds.addLine(to: .init(x: x, y: size.height))
          thirds.move(to: .init(x: 0, y: y))
          thirds.addLine(to: .init(x: size.width, y: y))
        }
        context.stroke(thirds, with: .color(.white.opacity(0.55)), lineWidth: 0.6)
      }
      guard let focus = screen.focusPoint else { return }
      let w = size.width / CGFloat(max(1, screen.focusColumns))
      let h = size.height / CGFloat(max(1, screen.focusRows))
      let x = w * (CGFloat(focus.column) - 0.5)
      let y = h * (CGFloat(focus.row) - 0.5)
      var corners = Path()
      for dx: CGFloat in [-1, 1] {
        for dy: CGFloat in [-1, 1] {
          let a = x + dx * min(22, w * 0.46)
          let b = y + dy * min(19, h * 0.46)
          corners.move(to: .init(x: a - dx * 8, y: b))
          corners.addLine(to: .init(x: a, y: b))
          corners.addLine(to: .init(x: a, y: b - dy * 8))
        }
      }
      context.stroke(corners, with: .color(.black.opacity(0.45)), lineWidth: 3)
      context.stroke(corners, with: .color(gold), lineWidth: 1.8)
    }
  }

  private var tools: some View {
    HStack(spacing: 4) {
      Image(systemName: "wifi")
      Text(screen.transport == .personalHotspot ? "HOTSPOT" : "CAMERA AP")
        .font(.system(size: 10, weight: .semibold)).tracking(1)
      Spacer()
      Button { grid.toggle() } label: { icon("grid") }
        .foregroundStyle(grid ? gold : .white).accessibilityLabel("Grid")
      Button { peaking.toggle() } label: { icon("viewfinder") }
        .foregroundStyle(peaking ? gold : .white).accessibilityLabel("Focus peaking")
      Button { zebra.toggle() } label: { icon("circle.lefthalf.striped.horizontal") }
        .foregroundStyle(zebra ? gold : .white).accessibilityLabel("Zebras")
    }
    .font(.system(size: 13))
    .padding(.leading, 20).padding(.trailing, 10)
    .frame(height: 48)
  }

  private func settings(vertical: Bool) -> some View {
    let stack = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    return stack {
      ForEach(screen.controls, id: \.code) { control in
        let active = (selected != nil || !vertical) && current?.code == control.code
        Button {
          selected = selected == control.code && vertical ? nil : control.code
        } label: {
          VStack(spacing: 5) {
            Text(control.label.uppercased())
              .font(.system(size: 10, weight: .semibold)).tracking(0.6)
              .foregroundStyle(active ? gold : .white.opacity(0.62))
            Text(control.value)
              .font(.system(size: 17, weight: .semibold, design: .rounded)).monospacedDigit()
              .foregroundStyle(active ? gold : .white)
          }
          .lineLimit(1).minimumScaleFactor(0.62)
          .frame(maxWidth: .infinity, maxHeight: .infinity)
          .background(active ? gold.opacity(0.1) : Color.clear, in: RoundedRectangle(cornerRadius: 10))
          .contentShape(Rectangle())
        }
        .accessibilityIdentifier("record.control.\(control.label.lowercased())")
        .accessibilityAddTraits(active ? .isSelected : [])
      }
    }
    .frame(height: vertical ? nil : 62)
    .padding(vertical ? .vertical : .horizontal, 8)
    .disabled(!screen.canShoot)
  }

  private func step(_ control: RecordControl, up: Bool) {
    guard screen.canShoot, control.writable else { return }
    adjust(control.code, up)
  }

  private func wheel(_ control: RecordControl) -> some View {
    HStack(spacing: 8) {
      if control.writable {
        Button { step(control, up: false) } label: { icon("minus") }
          .accessibilityLabel("Decrease \(control.label)").accessibilityIdentifier("record.step.minus")
        Canvas { context, size in
          let offset = travel.truncatingRemainder(dividingBy: 18) * 8 / 18
          for i in -24...24 {
            let x = size.width / 2 + CGFloat(i) * 8 + offset
            let height: CGFloat = i == 0 ? 32 : (i.isMultiple(of: 4) ? 21 : 12)
            let tick = CGRect(x: x - 1, y: (size.height - height) / 2, width: 2, height: height)
            context.fill(Path(roundedRect: tick, cornerRadius: 1),
                         with: .color(i == 0 ? gold : .white.opacity(0.54)))
          }
        }
        .frame(height: 48)
        .mask(LinearGradient(colors: [.clear, .white, .white, .clear],
                             startPoint: .leading, endPoint: .trailing))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 5)
          .updating($travel) { value, position, _ in position = value.translation.width }
          .onChanged { drag in
            let next = Int(drag.translation.width / 18)
            guard next != detent else { return }
            step(control, up: next > detent)
            detent = next
          }
          .onEnded { _ in detent = 0 })
        .accessibilityElement()
        .accessibilityLabel(control.label).accessibilityValue(control.value)
        .accessibilityAdjustableAction { direction in step(control, up: direction == .increment) }
        Button { step(control, up: true) } label: { icon("plus") }
          .accessibilityLabel("Increase \(control.label)").accessibilityIdentifier("record.step.plus")
      } else {
        Label("Set on camera", systemImage: "lock").font(.subheadline)
      }
    }
    .frame(maxWidth: 360, minHeight: 52)
    .disabled(!screen.canShoot)
    .sensoryFeedback(.selection, trigger: control.value)
  }

  private func releases(vertical: Bool, compact: Bool) -> some View {
    let diameter: CGFloat = compact ? 60 : 76
    let stack = vertical ? AnyLayout(VStackLayout(spacing: 4)) : AnyLayout(HStackLayout(spacing: 4))
    return stack {
      Button { send(.navigate(.review)) } label: { icon("photo.on.rectangle") }
        .disabled(screen.isRecording).accessibilityLabel("Review")
      Spacer(minLength: 0)
      Button {
        shutterPress += 1
        send(.record(.command(.shutter)))
      } label: {
        release(diameter, movie: false)
      }
      .sensoryFeedback(.impact(weight: .medium), trigger: shutterPress)
      .accessibilityLabel("Take photo").accessibilityIdentifier("record.shutter")
      .disabled(!screen.canShoot || screen.isRecording)
      .opacity(screen.isRecording ? 0.58 : 1)
      Spacer(minLength: 0)
      Button { send(.record(.command(.toggleMovie))) } label: {
        release(diameter, movie: true)
      }
      .accessibilityLabel(screen.isRecording ? "Stop recording" : "Record video")
      .accessibilityIdentifier("record.movie")
      .disabled(!screen.canShoot)
      Spacer(minLength: 0)
      Button { send(.record(.command(.unlockFocus))) } label: {
        icon(screen.focusPoint == nil ? "scope" : "lock.fill")
      }
      .accessibilityLabel("Unlock focus")
      .disabled(!screen.canShoot || screen.focusPoint == nil)
    }
    .padding(vertical ? .vertical : .horizontal, compact ? 4 : 16)
    .sensoryFeedback(.impact(weight: .heavy), trigger: screen.isRecording)
  }

  private func release(_ diameter: CGFloat, movie: Bool) -> some View {
    let stop = movie && screen.isRecording
    let size = stop ? diameter * 0.4 : diameter - 13
    return VStack(spacing: 7) {
      ZStack {
        Circle().strokeBorder(stop ? red : .white.opacity(0.9), lineWidth: 2.5)
        RoundedRectangle(cornerRadius: stop ? 5 : size / 2)
          .fill(movie ? red : .white)
          .frame(width: size, height: size)
      }
      .frame(width: diameter, height: diameter)
      Text(movie ? (stop ? "STOP" : "VIDEO") : "PHOTO")
        .font(.system(size: 10, weight: .bold)).tracking(1.6)
        .foregroundStyle(stop ? red : .white)
    }
    .contentShape(Rectangle())
  }
}
