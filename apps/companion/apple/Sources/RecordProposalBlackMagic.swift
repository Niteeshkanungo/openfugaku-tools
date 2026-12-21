#if os(iOS)
import CompanionTypes
import MonitorUI
import OpenCineApple
import SwiftUI

struct BlackMagicRecordView: View {
  @EnvironmentObject private var session: Session
  @ObservedObject var frameBuffer: LiveFrameBuffer
  @Binding var clean: Bool
  @State private var selected: UInt16?
  @State private var previous: MonitorAssistPolicy?
  @State private var assists = MonitorAssistPolicy()
  @State private var photo = false

  private let yellow = Color(red: 1, green: 225.0 / 255, blue: 0)
  private var screen: RecordScreen { session.view.record }
  private var current: RecordControl? { screen.controls.first { $0.code == selected && $0.writable } }
  private var policy: MonitorAssistPolicy {
    var result = clean ? MonitorAssistPolicy() : assists
    result.histogram = !clean
    return result
  }

  var body: some View {
    GeometryReader { proxy in
      let safe = proxy.safeAreaInsets
      let width = proxy.size.width + safe.leading + safe.trailing
      let height = proxy.size.height + safe.top + safe.bottom
      let wide = width > height
      let aspect = max(0.01, frameBuffer.sourceAspect)
      let w = min(width, height * aspect)
      let h = w / aspect
      let top = wide ? (height - h) / 2 : min(safe.top + 84, height - h)
      ZStack {
        finder.frame(width: w, height: h)
          .position(x: width / 2, y: top + h / 2)
        if !clean && screen.canShoot {
          if wide {
            landscape(safe: safe, margin: (width - w) / 2)
          } else {
            VStack(spacing: 0) {
              values(wide: false).frame(height: 52).padding(.top, safe.top + 29)
              Spacer()
            }
            let room = max(186, height - top - h - safe.bottom)
            portrait(compact: room < 254).frame(height: room)
              .position(x: width / 2, y: height - safe.bottom - room / 2)
          }
        }
        if !screen.canShoot {
          connection
        }
        if let error = screen.error {
          Text(error).font(.callout).padding(10).background(.black.opacity(0.85))
            .allowsHitTesting(false)
        }
      }
      .frame(width: width, height: height)
      .offset(x: -safe.leading, y: -safe.top)
    }
    .background(Color.black.ignoresSafeArea())
    .foregroundStyle(.white)
    .buttonStyle(.plain)
    .monospacedDigit()
    .statusBarHidden()
    .persistentSystemOverlays(.hidden)
    .onChange(of: policy, initial: true) { _, value in
      if previous == nil { previous = frameBuffer.policy }
      frameBuffer.policy = value
    }
    .onChange(of: screen.isRecording, initial: true) { _, rolling in
      if rolling { photo = false }
    }
    .onChange(of: screen.canShoot) { _, ready in
      if !ready { clean = false; selected = nil }
    }
    .onDisappear {
      if let previous { frameBuffer.policy = previous }
      previous = nil
    }
  }

  private var connection: some View {
    VStack(spacing: 20) {
      if screen.canStart {
        Picker("Connection", selection: Binding(get: { screen.transport }, set: {
          session.record(.selectTransport($0))
        })) {
          Text("Hotspot").tag(RecordTransport.personalHotspot)
          Text("Camera AP").tag(RecordTransport.cameraRemoteAp)
        }.pickerStyle(.segmented).frame(width: 240)
        Button("Connect Live View") { session.record(.start) }.foregroundStyle(yellow)
      } else {
        Text(screen.status)
      }
      if screen.canStop { Button("Disconnect") { session.record(.stop) } }
    }
  }

  private var finder: some View {
    GeometryReader { proxy in
      let cols = max(1, Int(screen.focusColumns))
      let rows = max(1, Int(screen.focusRows))
      RecordLivePicture(frameBuffer: frameBuffer)
        .overlay {
          if let point = screen.focusPoint, !clean {
            RoundedRectangle(cornerRadius: 6).stroke(yellow, lineWidth: 1.5)
              .frame(width: 46, height: 38)
              .position(x: (CGFloat(point.column) - 0.5) * proxy.size.width / CGFloat(cols),
                        y: (CGFloat(point.row) - 0.5) * proxy.size.height / CGFloat(rows))
          }
        }
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 20).onEnded { drag in
          let delta = drag.translation
          if screen.canShoot && abs(delta.height) > max(36, abs(delta.width)) {
            clean.toggle()
          }
        })
        .onTapGesture { point in
          if clean { clean = false; return }
          if selected != nil { selected = nil; return }
          guard frameBuffer.hasFrame, screen.canShoot, screen.focusColumns > 0, screen.focusRows > 0 else { return }
          let column = min(cols, max(1, Int(point.x / proxy.size.width * CGFloat(cols)) + 1))
          let row = min(rows, max(1, Int(point.y / proxy.size.height * CGFloat(rows)) + 1))
          session.record(.command(.focus(column: UInt8(column), row: UInt8(row))))
        }
        .accessibilityElement()
        .accessibilityLabel("Viewfinder")
        .accessibilityIdentifier("blackmagic.finder")
    }
  }

  private func values(wide: Bool) -> some View {
    HStack(spacing: 2) {
      ForEach(Array(screen.controls.enumerated()), id: \.element.code) { index, control in
        if wide && index == 2 { Color.clear.frame(width: 160) }
        let active = selected == control.code
        Button { selected = active ? nil : control.code } label: {
          VStack(spacing: 2) {
            Text(control.label == "Aperture" ? "IRIS" : control.label.uppercased())
              .font(.system(size: 10, weight: .semibold)).tracking(0.7)
            Text(control.value).font(.system(size: 17, weight: .semibold))
          }
          .lineLimit(1).minimumScaleFactor(0.55)
          .frame(maxWidth: .infinity, minHeight: 44)
          .foregroundStyle(active ? .black : .white)
          .background(active ? yellow : .clear, in: RoundedRectangle(cornerRadius: 5))
          .contentShape(Rectangle())
        }
        .disabled(!control.writable)
        .opacity(control.writable ? 1 : 0.55)
        .accessibilityIdentifier("blackmagic." + control.label)
        .accessibilityValue(control.value)
      }
    }
  }

  private func landscape(safe: EdgeInsets, margin: CGFloat) -> some View {
    let left = max(margin, safe.leading + 52)
    let right = max(margin, safe.trailing + 72)
    return ZStack {
      VStack(spacing: 0) {
        values(wide: true).frame(height: 54)
          .padding(.horizontal, max(left, right))
          .background(LinearGradient(colors: [.black.opacity(0.85), .clear], startPoint: .top, endPoint: .bottom))
        Spacer()
        HStack {
          histogram
          Spacer()
          time
        }.padding(.leading, left + 10).padding(.trailing, right + 10)
          .padding(.bottom, 14)
      }
      HStack(spacing: 0) {
        VStack(spacing: 12) { tools }.frame(width: left - safe.leading)
        Spacer()
        if let current {
          scale(current, vertical: true).frame(width: 96, height: 224)
        }
        VStack(spacing: 24) { mode; shutter; menu }.frame(width: right - safe.trailing)
      }.padding(.leading, safe.leading).padding(.trailing, safe.trailing)
    }
  }

  private func portrait(compact: Bool) -> some View {
    VStack(spacing: 0) {
      HStack {
        histogram
        Spacer()
        if compact { HStack(spacing: 0) { tools } } else { time }
      }.padding(.horizontal, 12)
      Spacer(minLength: 0)
      if !compact {
        HStack(spacing: 24) { tools }
        Spacer(minLength: 0)
      }
      if let current {
        scale(current, vertical: false).frame(height: compact ? 48 : 66)
        Spacer(minLength: 0)
      }
      HStack {
        mode.frame(width: 80)
        Spacer()
        shutter
        Spacer()
        menu.frame(width: 80)
      }.padding(.horizontal, 14)
    }.padding(.vertical, compact ? 2 : 10)
      .overlay(alignment: .topTrailing) {
        if compact { time.offset(y: -42).padding(.trailing, 10) }
      }
  }

  private var histogram: some View {
    let bundle = frameBuffer.scopeBundle
    return MonitorHistogramScopePlot(display: bundle.histogramDisplay, traffic: bundle.traffic,
                                      showTrafficLights: false, axis: bundle.levelAxis)
      .padding(4).frame(width: 130, height: 54)
      .background(.black.opacity(0.64), in: RoundedRectangle(cornerRadius: 6))
      .allowsHitTesting(false)
  }

  private var time: some View {
    let t = Int(screen.recordingSeconds)
    return HStack(spacing: 7) {
      if screen.isRecording { Circle().fill(.red).frame(width: 9, height: 9) }
      Text(String(format: "%02d:%02d:%02d", t / 3600, t / 60 % 60, t % 60))
        .font(.system(size: 16, weight: .medium))
    }.padding(7).background(.black.opacity(0.6), in: Capsule())
  }

  @ViewBuilder private var tools: some View {
    tool(.peaking, $assists.image.peaking)
    tool(.zebra, $assists.image.zebra)
    tool(.falseColor, $assists.image.falseColor)
  }

  private func tool(_ tool: MonitorAssistTool, _ enabled: Binding<Bool>) -> some View {
    Button { enabled.wrappedValue.toggle() } label: {
      MonitorAssistToolGlyph(tool: tool, size: 24).frame(width: 46, height: 44)
        .foregroundStyle(enabled.wrappedValue ? yellow : .white)
    }.accessibilityLabel(tool.title).accessibilityValue(enabled.wrappedValue ? "On" : "Off")
  }

  private var menu: some View {
    Menu {
      Button("Review") { session.send(.navigate(.review)) }.disabled(screen.isRecording)
      Button("Clean") { clean = true }
      if screen.canStop {
        Button("Disconnect", role: .destructive) { session.record(.stop) }.disabled(screen.isRecording)
      }
    } label: { Image(systemName: "ellipsis.circle").font(.title2).frame(width: 44, height: 44) }
  }

  private var mode: some View {
    Button(photo ? "PHOTO" : "VIDEO") { photo.toggle() }
      .font(.system(size: 12, weight: .bold)).frame(height: 44).disabled(screen.isRecording)
  }

  private var shutter: some View {
    Button { session.record(.command(photo ? .shutter : .toggleMovie)) } label: {
      Circle().strokeBorder(.white, lineWidth: 2).frame(width: 66, height: 66)
        .overlay {
          let size: CGFloat = screen.isRecording ? 26 : 54
          RoundedRectangle(cornerRadius: screen.isRecording ? 5 : 27)
            .fill(photo ? .white : .red).frame(width: size, height: size)
        }
    }.accessibilityLabel(photo ? "Take photo" : screen.isRecording ? "Stop recording" : "Record video")
      .accessibilityIdentifier("blackmagic.shutter")
  }

  private func scale(_ control: RecordControl, vertical: Bool) -> some View {
    BlackMagicScale(control: control, vertical: vertical, yellow: yellow) { direction in
      guard current?.code == control.code, screen.canShoot else { return }
      session.stepRecordControl(control.code, increment: direction > 0)
    }.id(control.code)
  }
}

private struct BlackMagicScale: View {
  let control: RecordControl
  let vertical: Bool
  let yellow: Color
  let step: (Int) -> Void
  @State private var lastTick = 0

  private var index: Int? { control.options.firstIndex { $0.label == control.value } }

  private func neighbor(_ direction: Int) -> String? {
    guard let index else { return direction > 0 ? "+" : "−" }
    let next = index + direction
    return control.options.indices.contains(next) ? control.options[next].label : nil
  }

  var body: some View {
    let layout = vertical ? AnyLayout(VStackLayout(spacing: 0)) : AnyLayout(HStackLayout(spacing: 0))
    layout {
      stop(vertical ? 1 : -1)
      stop(0)
      stop(vertical ? -1 : 1)
    }
    .background(.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 10))
    .contentShape(Rectangle())
    .simultaneousGesture(DragGesture(minimumDistance: 10).onChanged { drag in
      let distance = vertical ? -drag.translation.height : drag.translation.width
      let tick = Int(distance / 36)
      if tick != lastTick {
        let direction = tick > lastTick ? 1 : -1
        if neighbor(direction) != nil { step(direction) }
        lastTick = tick
      }
    }.onEnded { _ in lastTick = 0 })
    .accessibilityElement(children: .contain)
    .accessibilityIdentifier("blackmagic.scale")
  }

  private func stop(_ direction: Int) -> some View {
    let active = direction == 0
    let label = active ? control.value : neighbor(direction)
    return Button { if !active { step(direction) } } label: {
      VStack(spacing: 5) {
        Text(label ?? "").font(.system(size: active ? 20 : 16, weight: .semibold))
          .lineLimit(1).minimumScaleFactor(0.5)
        if label != nil {
          HStack(spacing: 5) {
            ForEach(-3...3, id: \.self) { tick in
              Rectangle().frame(width: tick == 0 ? 2 : 1, height: tick == 0 ? 12 : 5)
            }
          }
        }
      }
      .foregroundStyle(active ? yellow : .white)
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
    }.disabled(label == nil)
      .accessibilityIdentifier(active ? "blackmagic.current" : "blackmagic.stop.\(direction)")
  }
}
#endif
