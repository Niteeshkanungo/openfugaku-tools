import CompanionTypes
import SwiftUI

struct RecordView: View {
  @ObservedObject var frameBuffer: LiveFrameBuffer
  @EnvironmentObject private var session: Session

  var body: some View {
    let screen = session.view.record
    VStack(spacing: 0) {
      topBar(screen)
      viewfinder(screen)
      controlDeck(screen)
    }
    .background(Color.black.ignoresSafeArea())
    .navigationTitle("Record")
    #if os(iOS)
    .navigationBarTitleDisplayMode(.inline)
    #endif
  }

  private func topBar(_ screen: RecordScreen) -> some View {
    VStack(spacing: 8) {
      HStack(spacing: 12) {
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

        if screen.canStop {
          Button("Stop", role: .destructive) {
            session.record(.stop)
          }
          .buttonStyle(.bordered)
        } else {
          Button("Connect") {
            session.record(.start)
          }
          .buttonStyle(.borderedProminent)
          .disabled(!screen.canStart)
        }
      }

      if !screen.status.isEmpty || screen.error != nil || screen.isRecording {
        HStack(spacing: 8) {
          if screen.isRecording {
            HStack(spacing: 5) {
              Circle().fill(.red).frame(width: 8, height: 8)
              Text(formatDuration(screen.recordingSeconds))
                .monospacedDigit()
                .font(.caption.weight(.semibold))
                .foregroundStyle(.red)
            }
          }
          if let camera = screen.camera {
            Text(camera)
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
          }
          if let error = screen.error {
            Text(error)
              .font(.caption)
              .foregroundStyle(.orange)
              .lineLimit(2)
          } else if !screen.status.isEmpty {
            Text(screen.status)
              .font(.caption)
              .foregroundStyle(.secondary)
          }
          Spacer()
        }
      }
    }
    .padding(.horizontal)
    .padding(.vertical, 10)
    .background(.ultraThinMaterial)
  }

  private func viewfinder(_ screen: RecordScreen) -> some View {
    GeometryReader { proxy in
      ZStack {
        Color.black
        if let cgImage = frameBuffer.image {
          Image(decorative: cgImage, scale: 1.0)
            .resizable()
            .scaledToFit()
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if screen.phase == .live || screen.phase == .recording {
          ZStack {
            LinearGradient(
              colors: [Color(white: 0.14), Color(white: 0.08)],
              startPoint: .top,
              endPoint: .bottom
            )
            Image(systemName: "camera.viewfinder")
              .font(.system(size: 48, weight: .ultraLight))
              .foregroundStyle(.white.opacity(0.35))
          }
        } else {
          ContentUnavailableView(
            screen.phase == .connecting ? "Connecting…" : "Live View",
            systemImage: "camera.viewfinder"
          )
        }

        if let point = screen.focusPoint, screen.focusColumns > 0, screen.focusRows > 0 {
          let x = (CGFloat(point.column) - 0.5) / CGFloat(screen.focusColumns) * proxy.size.width
          let y = (CGFloat(point.row) - 0.5) / CGFloat(screen.focusRows) * proxy.size.height
          RoundedRectangle(cornerRadius: 4)
            .stroke(Color.yellow, lineWidth: 2)
            .frame(width: 44, height: 44)
            .position(x: x, y: y)
            .allowsHitTesting(false)
        }
      }
      .contentShape(Rectangle())
      .gesture(
        SpatialTapGesture().onEnded { value in
          let location = value.location
          guard screen.canShoot, proxy.size.width > 0, proxy.size.height > 0 else { return }
          let col = Int((location.x / proxy.size.width) * CGFloat(screen.focusColumns)) + 1
          let row = Int((location.y / proxy.size.height) * CGFloat(screen.focusRows)) + 1
          let clampedCol = UInt8(min(max(col, 1), Int(screen.focusColumns)))
          let clampedRow = UInt8(min(max(row, 1), Int(screen.focusRows)))
          session.record(.command(.focus(column: clampedCol, row: clampedRow)))
        }
      )
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
  }

  private func controlDeck(_ screen: RecordScreen) -> some View {
    VStack(spacing: 12) {
      if !screen.controls.isEmpty {
        ScrollView(.horizontal, showsIndicators: false) {
          HStack(spacing: 10) {
            ForEach(screen.controls, id: \.code) { control in
              exposureCell(control, enabled: screen.canShoot)
            }
          }
          .padding(.horizontal)
        }
      }

      HStack(spacing: 32) {
        if screen.focusPoint != nil {
          Button {
            session.record(.command(.unlockFocus))
          } label: {
            Image(systemName: "viewfinder.trianglebadge.exclamationmark")
              .font(.title3)
              .frame(width: 44, height: 44)
          }
          .buttonStyle(.bordered)
          .disabled(!screen.canShoot)
          .accessibilityLabel("Unlock Focus")
        } else {
          Color.clear.frame(width: 44, height: 44)
        }

        Button {
          session.record(.command(.shutter))
        } label: {
          ZStack {
            Circle()
              .stroke(.white, lineWidth: 3)
              .frame(width: 68, height: 68)
            Circle()
              .fill(.white)
              .frame(width: 56, height: 56)
          }
        }
        .buttonStyle(.plain)
        .disabled(!screen.canShoot || screen.isRecording)
        .opacity(screen.canShoot && !screen.isRecording ? 1 : 0.35)
        .accessibilityLabel("Shutter")

        Button {
          session.record(.command(.toggleMovie))
        } label: {
          ZStack {
            Circle()
              .stroke(.white.opacity(0.85), lineWidth: 2.5)
              .frame(width: 52, height: 52)
            if screen.isRecording {
              RoundedRectangle(cornerRadius: 5)
                .fill(.red)
                .frame(width: 22, height: 22)
            } else {
              Circle()
                .fill(.red)
                .frame(width: 38, height: 38)
            }
          }
        }
        .buttonStyle(.plain)
        .disabled(!screen.canShoot)
        .opacity(screen.canShoot ? 1 : 0.35)
        .accessibilityLabel(screen.isRecording ? "Stop Recording" : "Start Recording")
      }
      .padding(.bottom, 12)
    }
    .padding(.top, 12)
    .background(Color(white: 0.08))
  }

  private func exposureCell(_ control: RecordControl, enabled: Bool) -> some View {
    let steppable = stepCommands(for: control.code)
    return VStack(spacing: 4) {
      Text(control.label)
        .font(.caption2)
        .foregroundStyle(.secondary)
      HStack(spacing: 6) {
        if let step = steppable, control.writable {
          Button {
            session.record(.command(step.decrement))
          } label: {
            Image(systemName: "minus.circle.fill")
              .font(.caption)
          }
          .buttonStyle(.plain)
          .disabled(!enabled)
        }
        Text(control.value)
          .font(.callout.monospacedDigit().weight(.medium))
          .foregroundStyle(.white)
        if let step = steppable, control.writable {
          Button {
            session.record(.command(step.increment))
          } label: {
            Image(systemName: "plus.circle.fill")
              .font(.caption)
          }
          .buttonStyle(.plain)
          .disabled(!enabled)
        }
      }
    }
    .padding(.horizontal, 10)
    .padding(.vertical, 6)
    .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
  }

  private func stepCommands(for code: UInt16) -> (decrement: RecordCommand, increment: RecordCommand)? {
    switch code {
    case 0x500d, 0xd219: (.stepShutter(false), .stepShutter(true))
    case 0x5007, 0xd218: (.stepAperture(false), .stepAperture(true))
    case 0x5010: (.stepCompensation(false), .stepCompensation(true))
    default: nil
    }
  }

  private func formatDuration(_ seconds: UInt32) -> String {
    let mins = seconds / 60
    let secs = seconds % 60
    return String(format: "%02d:%02d", mins, secs)
  }
}
