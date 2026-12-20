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

/// Fujifilm film-box palette for the one-tap Film Simulation badge (`0xd001`).
private struct FilmSimPreset: Equatable {
  let code: String
  let name: String
  let shortName: String
  let swatch: Color

  static let all: [FilmSimPreset] = [
    FilmSimPreset(code: "STD", name: "PROVIA", shortName: "PROVIA", swatch: Color(red: 0.16, green: 0.72, blue: 0.44)),
    FilmSimPreset(code: "V", name: "VELVIA", shortName: "VELVIA", swatch: Color(red: 0.88, green: 0.24, blue: 0.32)),
    FilmSimPreset(code: "S", name: "ASTIA", shortName: "ASTIA", swatch: Color(red: 0.86, green: 0.44, blue: 0.68)),
    FilmSimPreset(code: "CC", name: "CLASSIC CHROME", shortName: "CHROME", swatch: Color(red: 0.56, green: 0.64, blue: 0.72)),
    FilmSimPreset(code: "ACROS", name: "ACROS", shortName: "ACROS", swatch: Color(red: 0.82, green: 0.84, blue: 0.86)),
  ]
}

/// Javity's Fujifilm Top-Plate & Director's Cine-Deck proposal:
/// - Photo mode: Fujifilm rangefinder deck with a Film Simulation badge (`0xd001`),
///   Self-Timer (`0x5012`), Flash (`0x500c`), AF Unlock (`0x9027`), a 2×4 `Q`-Menu tile grid
///   in the lower deck (never covering the photo), and tactile knurled exposure wheels.
/// - Video mode: Director's cinema deck with continuous phosphor Luma Waveform, RGB Histogram,
///   Traffic Lights, a 1-tap Cinema Assist Ribbon (`FALSE`, `PEAK`, `ZEBRA`, `2.39`, `PARADE`, `VECT`),
///   and bezel-only recording tally.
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
  @State private var showQMenu = false
  @State private var gridEnabled = true
  @State private var guidesEnabled = false
  @State private var selectedControlCode: UInt16?
  @State private var shutterFlash = false
  @State private var filmSimIndex = 3 // CLASSIC CHROME default in Studio preview
  @State private var timerIndex = 0   // OFF / 2s / 10s
  @State private var flashIndex = 0   // OFF / AUTO / ON
  @State private var dialDragAccum: CGFloat = 0

  private var screen: RecordScreen { session.view.record }
  private let dialAccent = Color(red: 0.96, green: 0.68, blue: 0.18)
  private let timerLabels = ["OFF", "2s", "10s"]
  private let flashLabels = ["OFF", "AUTO", "ON"]

  private var isStudioPreview: Bool {
    #if DEBUG
      return session.studio != nil
    #else
      return false
    #endif
  }

  private func reportedControl(_ code: UInt16) -> RecordControl? {
    screen.controls.first(where: { $0.code == code })
  }

  private var filmSimControl: RecordControl? { reportedControl(0xd001) }
  private var timerControl: RecordControl? { reportedControl(0x5012) }
  private var flashControl: RecordControl? { reportedControl(0x500c) }

  /// Primary exposure strip keeps SS/IRIS/EV/ISO/WB; Film Sim / Timer / Flash live in the Fujifilm ribbon & Q-Menu.
  private var exposureControls: [RecordControl] {
    screen.controls.filter { $0.code != 0xd001 && $0.code != 0x5012 && $0.code != 0x500c }
  }

  private var activeFilmSim: FilmSimPreset {
    FilmSimPreset.all[filmSimIndex % FilmSimPreset.all.count]
  }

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

        if mode == .photo {
          // Photo Mode: Fujifilm quick-status ribbon (Film Sim, Timer, Flash, AF Unlock) directly under the frame.
          photoQuickRibbon
            .padding(.horizontal, 14)
            .padding(.top, 10)

          if showQMenu {
            qMenuGrid
              .padding(.horizontal, 14)
              .padding(.top, 10)
              .transition(.opacity.combined(with: .move(edge: .top)))
          }
        } else {
          // Video Mode: Equal-height cinema scopes + 1-tap Cinema Assist Ribbon directly below.
          if hasActiveVideoScopes {
            portraitVideoScopeBand(totalWidth: size.width - 24)
              .padding(.top, 10)
              .padding(.horizontal, 12)
          }
          cinemaAssistRibbon
            .padding(.horizontal, 12)
            .padding(.top, 10)
        }

        Spacer(minLength: 6)

        // Tactile notched Fujifilm knurled dial wheel for the selected exposure parameter.
        if let code = selectedControlCode,
           let control = screen.controls.first(where: { $0.code == code })
        {
          knurledDialWheel(for: control)
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
            .transition(.move(edge: .bottom).combined(with: .opacity))
        }

        // Exposure dial strip.
        if !screen.controls.isEmpty && screen.phase != .idle {
          exposureStrip
            .padding(.horizontal, 14)
            .padding(.bottom, 10)
        }

        // Mode switcher (PHOTO / VIDEO) + primary trigger flanked by Q / Assists & Peer Quick-Action.
        modeSegmentedPill
          .padding(.bottom, 10)

        portraitTriggerDeck
          .padding(.horizontal, 24)
          .padding(.bottom, bottomPad + 8)
      }
    }
    .frame(width: size.width, height: size.height)
  }

  // MARK: - Landscape Layout (Full-Height Picture + Side Wings)

  private func landscapeLayout(size: CGSize, safe: EdgeInsets) -> some View {
    let aspect = max(0.5, frameBuffer.sourceAspect)
    let fitH = size.height
    let fitW = min(size.width, fitH * aspect)
    let actualH = fitW / aspect
    let leadPad = max(safe.leading, 14)
    let trailPad = max(safe.trailing, 14)

    return ZStack {
      // Full-height 3:2 live picture centered on the dark canvas.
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

        // Left wing: Film Sim + EVF mini histogram + Q button (Photo), or Waveform + Histogram + 1-tap Video assists (Video).
        HStack {
          VStack(alignment: .leading, spacing: 8) {
            Spacer()
            if mode == .video {
              if hasActiveVideoScopes {
                landscapeVideoScopes
              }
              HStack(spacing: 6) {
                assistChip("FALSE", active: frameBuffer.policy.image.falseColor) {
                  frameBuffer.policy.image.falseColor.toggle()
                }
                assistChip("PEAK", active: frameBuffer.policy.image.peaking) {
                  frameBuffer.policy.image.peaking.toggle()
                }
                assistChip("ZEBRA", active: frameBuffer.policy.image.zebra) {
                  frameBuffer.policy.image.zebra.toggle()
                }
              }
            } else {
              filmSimBadge(compact: true)
              if frameBuffer.policy.histogram {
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
              qMenuToggleButton
            }
          }
          .padding(.leading, leadPad)
          .padding(.bottom, max(safe.bottom, 12))
          Spacer()
        }

        // Bottom center: Knurled dial wheel (or Q-Menu sheet) + exposure dial strip.
        VStack(spacing: 8) {
          Spacer()
          if mode == .photo && showQMenu {
            qMenuGrid
              .frame(maxWidth: 380)
          } else if let code = selectedControlCode,
                    let control = screen.controls.first(where: { $0.code == code })
          {
            knurledDialWheel(for: control)
              .frame(maxWidth: 340)
          }
          if !screen.controls.isEmpty && screen.phase != .idle {
            exposureStrip
              .frame(maxWidth: 420)
          }
        }
        .padding(.bottom, max(safe.bottom, 10))

        // Right ergonomic thumb grip: Vertical mode toggle + Primary Shutter/Record + Peer Quick-Action.
        HStack {
          Spacer()
          VStack(spacing: 14) {
            landscapeModeStack
            primaryTriggerButton(diameter: 68)
            peerQuickActionButton
          }
          .padding(.trailing, trailPad)
        }
      } else {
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

      // Guaranteed 148 pt center gap for the proposal switcher capsule.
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
          showQMenu = false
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

  // MARK: - Fujifilm Photo Quick Ribbon & 2×4 Q-Menu

  @ViewBuilder
  private func filmSimBadge(compact: Bool = false) -> some View {
    if let live = filmSimControl {
      Button {
        withAnimation(.easeOut(duration: 0.16)) {
          selectedControlCode = selectedControlCode == live.code ? nil : live.code
          if selectedControlCode != nil { showQMenu = false }
        }
      } label: {
        HStack(spacing: 6) {
          Text("FILM")
            .font(MonitorTheme.font(8.5, weight: .bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(dialAccent, in: RoundedRectangle(cornerRadius: 4))
          Text(live.value.uppercased())
            .font(MonitorTheme.font(compact ? 9.5 : 10, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(.white)
            .lineLimit(1)
        }
        .padding(.horizontal, compact ? 8 : 9)
        .padding(.vertical, 6)
        .frame(maxWidth: compact ? 124 : nil, alignment: .leading)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(dialAccent.opacity(0.45), lineWidth: 0.75))
      }
      .buttonStyle(MonitorButtonStyle())
      .accessibilityIdentifier("javity.filmsim")
    } else if isStudioPreview {
      Button {
        filmSimIndex = (filmSimIndex + 1) % FilmSimPreset.all.count
      } label: {
        HStack(spacing: 6) {
          Text(activeFilmSim.code)
            .font(MonitorTheme.font(9, weight: .bold))
            .foregroundStyle(.black)
            .padding(.horizontal, 5)
            .padding(.vertical, 2)
            .background(activeFilmSim.swatch, in: RoundedRectangle(cornerRadius: 4))
          Text(compact ? activeFilmSim.shortName : activeFilmSim.name)
            .font(MonitorTheme.font(compact ? 9.5 : 10, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(.white)
            .lineLimit(1)
        }
        .padding(.horizontal, compact ? 8 : 9)
        .padding(.vertical, 6)
        .frame(maxWidth: compact ? 124 : nil, alignment: .leading)
        .background(.ultraThinMaterial, in: Capsule())
        .overlay(Capsule().stroke(activeFilmSim.swatch.opacity(0.45), lineWidth: 0.75))
      }
      .buttonStyle(MonitorButtonStyle())
      .accessibilityIdentifier("javity.filmsim")
    }
  }

  private var photoQuickRibbon: some View {
    HStack(spacing: 8) {
      filmSimBadge()

      Spacer(minLength: 4)

      // Self-timer (0x5012): live camera-confirmed readback opens dial; Studio preview cycles locally.
      if let liveTimer = timerControl {
        let active = liveTimer.value.uppercased() != "OFF"
        Button {
          withAnimation(.easeOut(duration: 0.16)) {
            selectedControlCode = selectedControlCode == liveTimer.code ? nil : liveTimer.code
            if selectedControlCode != nil { showQMenu = false }
          }
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "timer")
              .font(.system(size: 11, weight: .semibold))
            Text(liveTimer.value)
              .font(MonitorTheme.font(9.5, weight: .semibold))
          }
          .foregroundStyle(active ? dialAccent : .white.opacity(0.75))
          .padding(.horizontal, 9)
          .padding(.vertical, 6)
          .background(.ultraThinMaterial, in: Capsule())
        }
        .buttonStyle(MonitorButtonStyle())
        .accessibilityIdentifier("javity.timer")
      } else if isStudioPreview {
        Button {
          timerIndex = (timerIndex + 1) % timerLabels.count
        } label: {
          HStack(spacing: 4) {
            Image(systemName: "timer")
              .font(.system(size: 11, weight: .semibold))
            Text(timerLabels[timerIndex])
              .font(MonitorTheme.font(9.5, weight: .semibold))
          }
          .foregroundStyle(timerIndex > 0 ? dialAccent : .white.opacity(0.75))
          .padding(.horizontal, 9)
          .padding(.vertical, 6)
          .background(.ultraThinMaterial, in: Capsule())
        }
        .buttonStyle(MonitorButtonStyle())
        .accessibilityIdentifier("javity.timer")
      }

      // Flash (0x500c): live camera-confirmed readback opens dial; Studio preview cycles locally.
      if let liveFlash = flashControl {
        let active = liveFlash.value.uppercased() != "OFF"
        Button {
          withAnimation(.easeOut(duration: 0.16)) {
            selectedControlCode = selectedControlCode == liveFlash.code ? nil : liveFlash.code
            if selectedControlCode != nil { showQMenu = false }
          }
        } label: {
          HStack(spacing: 4) {
            Image(systemName: active ? "bolt.fill" : "bolt.slash")
              .font(.system(size: 11, weight: .semibold))
            Text(liveFlash.value)
              .font(MonitorTheme.font(9.5, weight: .semibold))
          }
          .foregroundStyle(active ? dialAccent : .white.opacity(0.75))
          .padding(.horizontal, 9)
          .padding(.vertical, 6)
          .background(.ultraThinMaterial, in: Capsule())
        }
        .buttonStyle(MonitorButtonStyle())
        .accessibilityIdentifier("javity.flash")
      } else if isStudioPreview {
        Button {
          flashIndex = (flashIndex + 1) % flashLabels.count
        } label: {
          HStack(spacing: 4) {
            Image(systemName: flashIndex == 0 ? "bolt.slash" : "bolt.fill")
              .font(.system(size: 11, weight: .semibold))
            Text(flashLabels[flashIndex])
              .font(MonitorTheme.font(9.5, weight: .semibold))
          }
          .foregroundStyle(flashIndex > 0 ? dialAccent : .white.opacity(0.75))
          .padding(.horizontal, 9)
          .padding(.vertical, 6)
          .background(.ultraThinMaterial, in: Capsule())
        }
        .buttonStyle(MonitorButtonStyle())
        .accessibilityIdentifier("javity.flash")
      }

      // AF Unlock (0x9027) when a touch-AF point is set
      if screen.focusPoint != nil {
        Button {
          session.record(.command(.unlockFocus))
        } label: {
          Text("AF CLR")
            .font(MonitorTheme.font(9, weight: .semibold))
            .tracking(0.6)
            .foregroundStyle(dialAccent)
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(.ultraThinMaterial, in: Capsule())
        }
        .buttonStyle(MonitorButtonStyle())
        .accessibilityIdentifier("javity.afUnlock")
      }
    }
  }

  /// Authentic Fujifilm 2×4 Q-Menu tile grid in the lower deck (never obscures the picture).
  /// Live sessions only render camera-confirmed controls and phone-side monitor assists.
  private var qMenuGrid: some View {
    let columns = Array(repeating: GridItem(.flexible(), spacing: 8), count: 4)
    return LazyVGrid(columns: columns, spacing: 8) {
      if let liveFilm = filmSimControl {
        qTile(title: "FILM", value: liveFilm.value.uppercased(), active: true) {
          withAnimation(.easeOut(duration: 0.16)) {
            selectedControlCode = liveFilm.code
            showQMenu = false
          }
        }
      } else if isStudioPreview {
        qTile(title: "FILM", value: activeFilmSim.code, active: true, tint: activeFilmSim.swatch) {
          filmSimIndex = (filmSimIndex + 1) % FilmSimPreset.all.count
        }
      }

      if let liveTimer = timerControl {
        qTile(title: "TIMER", value: liveTimer.value, active: liveTimer.value.uppercased() != "OFF") {
          withAnimation(.easeOut(duration: 0.16)) {
            selectedControlCode = liveTimer.code
            showQMenu = false
          }
        }
      } else if isStudioPreview {
        qTile(title: "TIMER", value: timerLabels[timerIndex], active: timerIndex > 0) {
          timerIndex = (timerIndex + 1) % timerLabels.count
        }
      }

      if let liveFlash = flashControl {
        qTile(title: "FLASH", value: liveFlash.value, active: liveFlash.value.uppercased() != "OFF") {
          withAnimation(.easeOut(duration: 0.16)) {
            selectedControlCode = liveFlash.code
            showQMenu = false
          }
        }
      } else if isStudioPreview {
        qTile(title: "FLASH", value: flashLabels[flashIndex], active: flashIndex > 0) {
          flashIndex = (flashIndex + 1) % flashLabels.count
        }
      }

      qTile(title: "AF", value: screen.focusPoint == nil ? "MULTI" : "CLEAR", active: screen.focusPoint != nil) {
        session.record(.command(.unlockFocus))
      }
      qTile(title: "GRID", value: gridEnabled ? "3×3" : "OFF", active: gridEnabled) {
        gridEnabled.toggle()
      }
      qTile(title: "HISTO", value: frameBuffer.policy.histogram ? "ON" : "OFF", active: frameBuffer.policy.histogram) {
        frameBuffer.policy.histogram.toggle()
      }
      qTile(title: "PEAK", value: frameBuffer.policy.image.peaking ? "ON" : "OFF", active: frameBuffer.policy.image.peaking) {
        frameBuffer.policy.image.peaking.toggle()
      }
      qTile(title: "ZEBRA", value: frameBuffer.policy.image.zebra ? "ON" : "OFF", active: frameBuffer.policy.image.zebra) {
        frameBuffer.policy.image.zebra.toggle()
      }
    }
    .padding(10)
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    .overlay(
      RoundedRectangle(cornerRadius: 16)
        .stroke(Color.white.opacity(0.12), lineWidth: 0.75)
    )
    .accessibilityIdentifier("javity.qMenu")
  }

  private func qTile(
    title: String,
    value: String,
    active: Bool,
    tint: Color? = nil,
    action: @escaping () -> Void
  ) -> some View {
    let accent = tint ?? dialAccent
    return Button(action: action) {
      VStack(spacing: 4) {
        Text(title)
          .font(MonitorTheme.font(8.5, weight: .semibold))
          .tracking(0.8)
          .foregroundStyle(.white.opacity(0.55))
        Text(value)
          .font(MonitorTheme.font(11.5, weight: .bold))
          .foregroundStyle(active ? accent : .white.opacity(0.85))
          .lineLimit(1)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, 10)
      .background(
        active ? accent.opacity(0.14) : Color.white.opacity(0.05),
        in: RoundedRectangle(cornerRadius: 10)
      )
      .overlay(
        RoundedRectangle(cornerRadius: 10)
          .stroke(active ? accent.opacity(0.45) : Color.white.opacity(0.08), lineWidth: 0.75)
      )
    }
    .buttonStyle(MonitorButtonStyle())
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
        if selectedControlCode != nil || showQMenu {
          withAnimation(.easeOut(duration: 0.14)) {
            selectedControlCode = nil
            showQMenu = false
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
      p.move(to: CGPoint(x: 0, y: arm)); p.addLine(to: .zero); p.addLine(to: CGPoint(x: arm, y: 0))
      p.move(to: CGPoint(x: rect.width - arm, y: 0)); p.addLine(to: CGPoint(x: rect.width, y: 0)); p.addLine(to: CGPoint(x: rect.width, y: arm))
      p.move(to: CGPoint(x: 0, y: rect.height - arm)); p.addLine(to: CGPoint(x: 0, y: rect.height)); p.addLine(to: CGPoint(x: arm, y: rect.height))
      p.move(to: CGPoint(x: rect.width - arm, y: rect.height)); p.addLine(to: CGPoint(x: rect.width, y: rect.height)); p.addLine(to: CGPoint(x: rect.width, y: rect.height - arm))
      ctx.stroke(p, with: .color(dialAccent), lineWidth: 2)
    }
    .frame(width: side, height: side)
    .position(x: x, y: y)
  }

  // MARK: - Video Mode Scopes & 1-Tap Cinema Assist Ribbon

  private var hasActiveVideoScopes: Bool {
    let p = frameBuffer.policy
    return p.waveform || p.parade || p.histogram || p.vectorscope || p.trafficLights
  }

  private func portraitVideoScopeBand(totalWidth: CGFloat) -> some View {
    let p = frameBuffer.policy
    var items: [String] = []
    if p.waveform { items.append("wave") }
    if p.parade { items.append("parade") }
    if p.histogram { items.append("histo") }
    if p.vectorscope { items.append("vect") }
    if p.trafficLights { items.append("tl") }
    let visible = Array(items.prefix(3))
    let gap: CGFloat = 8
    let panelW = floor((totalWidth - gap * CGFloat(max(visible.count - 1, 0))) / CGFloat(max(visible.count, 1)))
    let panelH: CGFloat = 86
    let size = CGSize(width: panelW, height: panelH)

    return HStack(spacing: gap) {
      ForEach(visible, id: \.self) { id in
        switch id {
        case "wave":
          waveformPlate(size: size)
        case "parade":
          MonitorScopePanelPlate(title: "PARADE", chip: "RGB", size: size) {
            MonitorWaveformScopePlot(
              samples: frameBuffer.scopeBundle.samples,
              trail: frameBuffer.scopeBundle.trailSamples,
              mode: .parade(.rgb),
              axis: frameBuffer.scopeBundle.levelAxis
                ?? ScopeLevelAxis(transfer: frameBuffer.scopeBundle.transfer, clipByte: frameBuffer.scopeBundle.clipByte),
              revision: frameBuffer.scopeRevision,
              intensity: 1,
              size: size
            )
          }
          .frame(width: panelW, height: panelH)
        case "histo":
          MonitorScopePanelPlate(title: "HISTO", chip: "RGBL", size: size) {
            MonitorHistogramScopePlot(
              display: frameBuffer.scopeBundle.histogramDisplay,
              traffic: frameBuffer.scopeBundle.traffic,
              showTrafficLights: false,
              axis: frameBuffer.scopeBundle.levelAxis
            )
          }
          .frame(width: panelW, height: panelH)
        case "vect":
          MonitorScopePanelPlate(title: "VECT", chip: "709", size: size) {
            MonitorVectorscopeScopePlot(
              points: frameBuffer.scopeBundle.vectorscopePoints,
              trail: frameBuffer.scopeBundle.trailVectorscopePoints,
              revision: frameBuffer.scopeRevision
            )
          }
          .frame(width: panelW, height: panelH)
        default:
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
  }

  /// Always-visible 1-tap cinema assist ribbon in Video mode — zero buried menus for video shooters.
  private var cinemaAssistRibbon: some View {
    ScrollView(.horizontal, showsIndicators: false) {
      HStack(spacing: 6) {
        assistChip("FALSE", active: frameBuffer.policy.image.falseColor) {
          frameBuffer.policy.image.falseColor.toggle()
        }
        assistChip("PEAK", active: frameBuffer.policy.image.peaking) {
          frameBuffer.policy.image.peaking.toggle()
        }
        assistChip("ZEBRA", active: frameBuffer.policy.image.zebra) {
          frameBuffer.policy.image.zebra.toggle()
        }
        assistChip("2.39:1", active: guidesEnabled) {
          guidesEnabled.toggle()
        }
        assistChip("WAVE", active: frameBuffer.policy.waveform) {
          frameBuffer.policy.waveform.toggle()
        }
        assistChip("PARADE", active: frameBuffer.policy.parade) {
          frameBuffer.policy.parade.toggle()
        }
        assistChip("VECT", active: frameBuffer.policy.vectorscope) {
          frameBuffer.policy.vectorscope.toggle()
        }
        assistChip("TL", active: frameBuffer.policy.trafficLights) {
          frameBuffer.policy.trafficLights.toggle()
        }
      }
      .padding(.horizontal, 4)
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

  // MARK: - Exposure Dial Strip & Tactile Knurled Dial Wheel

  private var exposureStrip: some View {
    HStack(spacing: 4) {
      ForEach(exposureControls, id: \.code) { control in
        let selected = selectedControlCode == control.code
        Button {
          withAnimation(.easeOut(duration: 0.16)) {
            selectedControlCode = selected ? nil : control.code
            if selectedControlCode != nil { showQMenu = false }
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

  /// Mechanical notched Fujifilm command dial: drag horizontally for detented clicks, or tap − / +.
  private func knurledDialWheel(for control: RecordControl) -> some View {
    VStack(spacing: 8) {
      HStack {
        Text(control.label.uppercased())
          .font(MonitorTheme.font(9.5, weight: .semibold))
          .tracking(1.1)
          .foregroundStyle(.white.opacity(0.6))
        Spacer()
        Text(control.value)
          .font(MonitorTheme.font(16, weight: .bold))
          .monospacedDigit()
          .foregroundStyle(dialAccent)
        Spacer()
        Button {
          withAnimation(.easeOut(duration: 0.14)) { selectedControlCode = nil }
        } label: {
          Image(systemName: "xmark")
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(.white.opacity(0.65))
            .frame(width: 24, height: 24)
        }
        .buttonStyle(MonitorButtonStyle())
      }

      if control.writable {
        HStack(spacing: 10) {
          Button { sendStep(for: control.code, increment: false) } label: {
            Image(systemName: "minus")
              .font(.system(size: 13, weight: .bold))
              .foregroundStyle(.white)
              .frame(width: 34, height: 30)
              .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
          }
          .buttonStyle(MonitorButtonStyle())

          // Knurled tick ruler with amber center index needle
          ZStack {
            Canvas { ctx, size in
              let step: CGFloat = 10
              let center = size.width / 2
              let phase = dialDragAccum.truncatingRemainder(dividingBy: step)
              var x = phase
              while x < size.width {
                let dist = abs(x - center) / max(center, 1)
                let isMajor = Int(((x - phase) / step).rounded()) % 3 == 0
                let h: CGFloat = isMajor ? 16 : 9
                let y = (size.height - h) / 2
                var p = Path()
                p.move(to: CGPoint(x: x, y: y))
                p.addLine(to: CGPoint(x: x, y: y + h))
                ctx.stroke(
                  p,
                  with: .color(Color.white.opacity(max(0.12, 0.72 * (1 - dist * 0.75)))),
                  lineWidth: isMajor ? 1.5 : 1)
                x += step
              }
            }
            .frame(height: 28)

            // Center index needle
            Capsule()
              .fill(dialAccent)
              .frame(width: 2.5, height: 24)
          }
          .contentShape(Rectangle())
          .gesture(
            DragGesture(minimumDistance: 2)
              .onChanged { value in
                let delta = value.translation.width - dialDragAccum
                let detent: CGFloat = 24
                if abs(delta) >= detent {
                  let steps = Int(delta / detent)
                  dialDragAccum += CGFloat(steps) * detent
                  sendStep(for: control.code, increment: steps > 0)
                }
              }
              .onEnded { _ in dialDragAccum = 0 }
          )

          Button { sendStep(for: control.code, increment: true) } label: {
            Image(systemName: "plus")
              .font(.system(size: 13, weight: .bold))
              .foregroundStyle(.white)
              .frame(width: 34, height: 30)
              .background(Color.white.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
          }
          .buttonStyle(MonitorButtonStyle())
        }
      } else {
        Label("\(control.value) · Camera dial is read-only", systemImage: "lock.fill")
          .font(MonitorTheme.font(11.5, weight: .medium))
          .foregroundStyle(.white.opacity(0.6))
          .padding(.vertical, 4)
      }
    }
    .padding(.horizontal, 14)
    .padding(.vertical, 10)
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    .overlay(
      RoundedRectangle(cornerRadius: 16)
        .stroke(dialAccent.opacity(0.4), lineWidth: 0.75)
    )
    .accessibilityIdentifier("javity.knurledDial")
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

  // MARK: - Mode Switcher, Q Button & Trigger Deck

  private var modeSegmentedPill: some View {
    HStack(spacing: 2) {
      ForEach(ShootMode.allCases, id: \.self) { candidate in
        let active = mode == candidate
        let blocked = screen.isRecording && candidate == .photo
        Button {
          guard !blocked else { return }
          withAnimation(.easeOut(duration: 0.18)) {
            mode = candidate
            showQMenu = false
          }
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

  /// Compact vertical mode selector for the landscape right thumb bezel so it never encroaches on the 3:2 picture.
  private var landscapeModeStack: some View {
    VStack(spacing: 2) {
      ForEach(ShootMode.allCases, id: \.self) { candidate in
        let active = mode == candidate
        let blocked = screen.isRecording && candidate == .photo
        Button {
          guard !blocked else { return }
          withAnimation(.easeOut(duration: 0.18)) {
            mode = candidate
            showQMenu = false
          }
        } label: {
          Text(candidate.rawValue)
            .font(MonitorTheme.font(9.5, weight: .semibold))
            .tracking(1.0)
            .foregroundStyle(active ? .black : .white.opacity(blocked ? 0.3 : 0.75))
            .frame(width: 62)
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
    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16))
    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.1), lineWidth: 0.75))
  }

  private var portraitTriggerDeck: some View {
    HStack {
      if mode == .photo {
        qMenuToggleButton
      } else {
        // In Video mode, quick-toggle Film Sim / LUT or Waveform right beside the record lamp.
        Button {
          frameBuffer.policy.image.falseColor.toggle()
        } label: {
          Text("FC")
            .font(MonitorTheme.font(12, weight: .bold))
            .foregroundStyle(frameBuffer.policy.image.falseColor ? .black : .white)
            .frame(width: 48, height: 48)
            .background(
              frameBuffer.policy.image.falseColor ? dialAccent : Color.white.opacity(0.1),
              in: Circle()
            )
            .overlay(Circle().stroke(Color.white.opacity(0.14), lineWidth: 1))
        }
        .buttonStyle(MonitorButtonStyle())
        .accessibilityLabel("Toggle False Color")
        .accessibilityIdentifier("javity.quickFalseColor")
      }
      Spacer()
      primaryTriggerButton(diameter: 74)
      Spacer()
      peerQuickActionButton
    }
  }

  private var qMenuToggleButton: some View {
    Button {
      withAnimation(.easeOut(duration: 0.16)) {
        showQMenu.toggle()
        if showQMenu { selectedControlCode = nil }
      }
    } label: {
      Text("Q")
        .font(MonitorTheme.font(16, weight: .bold))
        .foregroundStyle(showQMenu ? .black : .white)
        .frame(width: 48, height: 48)
        .background(showQMenu ? dialAccent : Color.white.opacity(0.1), in: Circle())
        .overlay(
          Circle().stroke(showQMenu ? dialAccent : Color.white.opacity(0.16), lineWidth: 1)
        )
    }
    .buttonStyle(MonitorButtonStyle())
    .accessibilityLabel("Quick Menu")
    .accessibilityIdentifier("javity.qButton")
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
        showQMenu = false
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
