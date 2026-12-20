import CompanionTypes
import SwiftUI

#if os(iOS)
/// Javity's Record proposal. Placeholder until Javity replaces this body.
struct JavityRecordView: View {
  @EnvironmentObject private var session: Session
  @ObservedObject var frameBuffer: LiveFrameBuffer

  var body: some View {
    ZStack {
      Color.black
      RecordLivePicture(frameBuffer: frameBuffer)
        .aspectRatio(frameBuffer.sourceAspect, contentMode: .fit)
      Text("Javity's proposal is on its way")
        .font(.footnote.weight(.semibold))
        .foregroundStyle(.white)
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(.black.opacity(0.6), in: Capsule())
    }
    .ignoresSafeArea()
    .statusBarHidden(true)
  }
}
#endif
