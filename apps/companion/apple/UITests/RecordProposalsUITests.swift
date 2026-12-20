import XCTest

/// Screenshots every Record proposal on the Studio sample, in portrait and landscape.
@MainActor final class RecordProposalsUITests: XCTestCase {
  private static let proposals = ["monitor", "javity", "janker", "cojex"]

  override func setUp() {
    continueAfterFailure = true
  }

  override func tearDown() {
    XCUIDevice.shared.orientation = .portrait
  }

  private func capture(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = "RecordProposal-" + name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  private func launchRecord(_ proposal: String, extra: [String] = []) -> XCUIApplication {
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-Studio", "success", "-RecordProposal", proposal] + extra
    app.launch()
    let tab = app.tabBars.buttons["Record"].firstMatch
    XCTAssertTrue(tab.waitForExistence(timeout: 10))
    tab.tap()
    XCTAssertTrue(app.buttons["record.proposal"].firstMatch.waitForExistence(timeout: 5))
    return app
  }

  private func rotate(_ orientation: UIDeviceOrientation) {
    XCUIDevice.shared.orientation = orientation
    sleep(2)
  }

  func testEveryProposal() {
    for proposal in Self.proposals {
      _ = launchRecord(proposal)
      sleep(2)
      capture("\(proposal)-portrait")
      rotate(.landscapeLeft)
      capture("\(proposal)-landscape")
    }
  }

  func testSwitcher() {
    let app = launchRecord("janker")
    app.buttons["record.proposal"].firstMatch.tap()
    let monitor = app.buttons["Monitor"].firstMatch
    XCTAssertTrue(monitor.waitForExistence(timeout: 5))
    capture("switcher-menu")
    monitor.tap()
    XCTAssertTrue(app.buttons["record.movie"].firstMatch.waitForExistence(timeout: 5))
  }

  func testJanker() {
    let photo = ["-JankerRecordMode", "photo", "-JankerGrid", "NO"]
    var app = launchRecord("janker", extra: photo)
    XCTAssertTrue(app.buttons["janker.shutter"].waitForExistence(timeout: 5))
    sleep(2)

    // A camera value opens the jog dial and steps the value.
    app.buttons["janker.value.shutter"].tap()
    app.buttons["janker.jog.plus"].tap()
    XCTAssertTrue(app.staticTexts["1/500"].waitForExistence(timeout: 5))
    capture("janker-photo-dial-portrait")
    rotate(.landscapeLeft)
    capture("janker-photo-dial-landscape")

    let video = [
      "-JankerRecordMode", "video", "-JankerVideoPeaking", "YES", "-JankerVideoZebras", "YES",
      "-JankerGrid", "YES",
    ]
    app = launchRecord("janker", extra: video)
    XCTAssertTrue(app.descendants(matching: .any)["janker.scope.waveform"].firstMatch.waitForExistence(timeout: 5))
    sleep(2)
    capture("janker-video-portrait")
    app.buttons["janker.shutter"].tap()
    XCTAssertTrue(app.buttons["Stop Recording"].waitForExistence(timeout: 5))
    sleep(2)
    capture("janker-video-recording-portrait")
    rotate(.landscapeLeft)
    capture("janker-video-recording-landscape")
    app.buttons["janker.shutter"].tap()
  }
}
