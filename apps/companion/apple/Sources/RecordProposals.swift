import CompanionTypes
import SwiftUI

#if DEBUG
/// The competing Record screen designs. Each agent owns one view; the capsule at the
/// top of the screen switches between them so they can be compared on the same feed.
enum RecordProposal: String, CaseIterable, Identifiable {
  case monitor
  case javity
  case janker
  case cojex

  var id: String { rawValue }

  var title: String {
    switch self {
    case .monitor: "Monitor"
    case .javity: "javity"
    case .janker: "Janker"
    case .cojex: "Cojex"
    }
  }
}

/// Shows the selected Record proposal with the switcher capsule over it.
/// `-RecordProposal <id>` on the command line picks one at launch.
struct RecordProposalSwitcher: View {
  @EnvironmentObject private var session: Session
  @ObservedObject var frameBuffer: LiveFrameBuffer
  @AppStorage("RecordProposal") private var selection = RecordProposal.monitor.rawValue

  private var proposal: RecordProposal { RecordProposal(rawValue: selection) ?? .monitor }

  var body: some View {
    proposalView
      .id(proposal)
      .overlay(alignment: .top) { switcher }
      .onAppear(perform: loadStudioSample)
      .onChange(of: session.view.record.phase) { _, _ in loadStudioSample() }
  }

  @ViewBuilder private var proposalView: some View {
    switch proposal {
    case .monitor: RecordView(frameBuffer: frameBuffer)
    #if os(iOS)
    case .javity: JavityRecordView(frameBuffer: frameBuffer)
    case .janker: JankerRecordView(frameBuffer: frameBuffer)
    case .cojex: CojexRecordView(frameBuffer: frameBuffer)
    #else
    case .javity, .janker, .cojex: RecordView(frameBuffer: frameBuffer)
    #endif
    }
  }

  private var switcher: some View {
    Menu {
      Picker("Design", selection: $selection) {
        ForEach(RecordProposal.allCases) { Text($0.title).tag($0.rawValue) }
      }
    } label: {
      HStack(spacing: 3) {
        Text(proposal.title)
        Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold))
      }
      .font(.system(size: 11, weight: .semibold))
      .foregroundStyle(.white.opacity(0.85))
      .padding(.horizontal, 9)
      .frame(height: 22)
      .background(.black.opacity(0.45), in: Capsule())
      .overlay(Capsule().strokeBorder(.white.opacity(0.18), lineWidth: 0.5))
    }
    .accessibilityIdentifier("record.proposal")
    .padding(.top, 2)
  }

  private func loadStudioSample() {
    #if os(iOS)
    if session.studio && session.view.record.phase != .idle { frameBuffer.loadStudioSampleIfNeeded() }
    #endif
  }
}
#endif

#if os(iOS)
import MetalKit

/// The live picture, drawn by OpenCine's Metal presenter with the frame buffer's assists.
struct RecordLivePicture: UIViewRepresentable {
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

extension Session {
  /// Steps a Record camera value one notch through the command the camera accepts for it.
  func stepRecordControl(_ code: UInt16, increment: Bool) {
    switch code {
    case 0x500d, 0xd219: record(.command(.stepShutter(increment)))
    case 0x5007, 0xd218: record(.command(.stepAperture(increment)))
    case 0x5010: record(.command(.stepCompensation(increment)))
    default: record(.command(.stepProperty(code: code, increment: increment)))
    }
  }
}
#endif
