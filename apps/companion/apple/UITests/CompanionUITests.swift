import XCTest

@MainActor final class CompanionUITests: XCTestCase {
  private func capture(_ name: String) {
    let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
    attachment.name = "Companion-" + name
    attachment.lifetime = .keepAlways
    add(attachment)
  }

  func testLiveActivityTapDestinations() {
    let app = XCUIApplication()
    app.launchArguments = ["-LiveTestPeer", "YES", "-receive", "NO", "-FugakuLink Personal Hotspot Settings", "NO"]
    app.open(URL(string: "fujimod://camera")!)
    XCTAssertTrue(app.navigationBars["Camera"].waitForExistence(timeout: 10))
    capture("ActivityCamera")

    app.open(URL(string: "fujimod://personal-hotspot")!)
    let setup = app.alerts["FugakuLink Personal Hotspot Settings"]
    XCTAssertTrue(setup.waitForExistence(timeout: 10))
    XCTAssertTrue(setup.buttons["Run Shortcut"].exists)
    capture("ActivitySettings")
    setup.buttons["Add Shortcut"].tap()
    let shortcuts = XCUIApplication(bundleIdentifier: "com.apple.shortcuts")
    XCTAssertTrue(shortcuts.wait(for: .runningForeground, timeout: 30))
    XCTAssertTrue(shortcuts.staticTexts["FugakuLink Personal Hotspot Settings"].firstMatch.waitForExistence(timeout: 20))
    XCTAssertTrue(shortcuts.buttons["Add Shortcut"].waitForExistence(timeout: 10))
    capture("HotspotImport")
  }

  func testStudioApplyAndClear() {
    let app = XCUIApplication()
    app.launchArguments = ["-Studio", "success"]
    app.launch()
    let apply = app.buttons["Set as Current"].firstMatch
    XCTAssertTrue(apply.waitForExistence(timeout: 10))
    apply.tap()
    let clear = app.buttons["Current on X70"].firstMatch
    XCTAssertTrue(clear.waitForExistence(timeout: 5))
    capture("Applied")
    clear.tap()
    XCTAssertTrue(apply.waitForExistence(timeout: 5))
  }

  func testTimeoutRecovery() {
    let app = XCUIApplication()
    app.launchArguments = ["-Studio", "timeout"]
    app.launch()
    let apply = app.buttons["Set as Current"].firstMatch
    XCTAssertTrue(apply.waitForExistence(timeout: 10))
    apply.tap()
    let refresh = app.buttons["Refresh Camera"].firstMatch
    XCTAssertTrue(refresh.waitForExistence(timeout: 5))
    capture("Timeout")
    refresh.tap()
    XCTAssertTrue(apply.waitForExistence(timeout: 5))
  }

  func testStudioLibraryAndFavorites() {
    let app = XCUIApplication()
    app.launchArguments = ["-Studio", "success"]
    app.launch()
    XCTAssertTrue(app.buttons["Set as Current"].firstMatch.waitForExistence(timeout: 10))
    capture("Evergreen")
    let back = app.navigationBars.buttons.element(boundBy: 0)
    back.tap()
    let filter = app.buttons["On Camera"].firstMatch
    XCTAssertTrue(filter.waitForExistence(timeout: 5))
    capture("Collection")
    filter.tap()
    XCTAssertTrue(app.staticTexts["9 settings"].firstMatch.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["setting-1"].firstMatch.exists)
    back.tap()
    let favorite = app.buttons["C1"].firstMatch
    XCTAssertTrue(favorite.waitForExistence(timeout: 5))
    capture("Favorites")
    favorite.tap()
    let remix = app.buttons["Remix"].firstMatch
    XCTAssertTrue(remix.waitForExistence(timeout: 5))
    XCTAssertFalse(app.buttons["Edit"].firstMatch.exists)
    capture("Protected")
    remix.tap()
    XCTAssertTrue(app.textFields["remixed_by"].firstMatch.waitForExistence(timeout: 5))
    app.buttons["Cancel"].firstMatch.tap()
    XCTAssertTrue(remix.waitForExistence(timeout: 5))
    back.tap()
    XCTAssertTrue(favorite.waitForExistence(timeout: 5))
    app.buttons["C3"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Edit"].firstMatch.waitForExistence(timeout: 5))
    capture("Remix")
    remix.tap()
    XCTAssertTrue(app.textFields["remixed_by"].firstMatch.waitForExistence(timeout: 5))
    app.buttons["Cancel"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Edit"].firstMatch.waitForExistence(timeout: 5))
  }

  func testCameraAndGallery() {
    let app = XCUIApplication()
    app.launchArguments = ["-Studio", "success"]
    app.launch()
    XCTAssertTrue(app.buttons["Set as Current"].firstMatch.waitForExistence(timeout: 10))
    app.tabBars.buttons["Camera"].firstMatch.tap()
    let transfer = app.buttons["transfer"].firstMatch
    XCTAssertTrue(transfer.waitForExistence(timeout: 5))
    XCTAssertEqual(transfer.label, "Pause import")
    transfer.tap()
    XCTAssertTrue(app.staticTexts["Import paused"].waitForExistence(timeout: 4))
    XCTAssertEqual(transfer.label, "Resume import")
    capture("Incoming")
    app.buttons["Review"].firstMatch.tap()
    let first = app.buttons["DSCF0428"].firstMatch
    XCTAssertTrue(first.waitForExistence(timeout: 6))
    XCTAssertTrue(transfer.waitForExistence(timeout: 5))
    capture("Gallery")
    first.tap()
    XCTAssertTrue(app.buttons["Protect"].firstMatch.waitForExistence(timeout: 5))
    app.buttons["Protect"].firstMatch.tap()
    app.buttons["4 stars"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Unprotect"].firstMatch.waitForExistence(timeout: 4))
    XCTAssertFalse(app.buttons["Flag"].exists)
    XCTAssertFalse(app.buttons["Reject"].exists)
    capture("Inspect")
    app.navigationBars.buttons.element(boundBy: 0).tap()
    XCTAssertTrue(first.waitForExistence(timeout: 4))
    transfer.tap()
    XCTAssertTrue(app.buttons["Import Unsaved (5)"].firstMatch.waitForExistence(timeout: 12))
    capture("Unsaved")
    app.buttons["selectPhotos"].firstMatch.tap()
    app.buttons["DSCF0426"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Import 1"].firstMatch.waitForExistence(timeout: 4))
    capture("Selected")
    app.buttons["Import 1"].firstMatch.tap()
    XCTAssertTrue(transfer.waitForExistence(timeout: 4))
    app.tabBars.buttons["Camera"].firstMatch.tap()
    XCTAssertTrue(app.staticTexts["1 photo saved"].firstMatch.waitForExistence(timeout: 12))
    capture("Dashboard")

    app.buttons["Review"].firstMatch.tap()
    app.buttons["Unsaved"].firstMatch.tap()
    app.buttons["selectPhotos"].firstMatch.tap()
    let trash = app.buttons["Trash"].firstMatch
    XCTAssertTrue(trash.waitForExistence(timeout: 4))
    XCTAssertFalse(trash.isEnabled)
    app.buttons["Select All"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Import 4"].firstMatch.waitForExistence(timeout: 4))
    trash.tap()
    let prompt = app.alerts["Delete 3 sample photos?"].firstMatch
    XCTAssertTrue(prompt.waitForExistence(timeout: 4))
    capture("Trash")
    prompt.buttons["Cancel"].tap()
    XCTAssertTrue(app.buttons["Import 4"].firstMatch.waitForExistence(timeout: 4))
    trash.tap()
    prompt.buttons["Delete"].tap()
    XCTAssertTrue(app.buttons["Import Unsaved (1)"].firstMatch.waitForExistence(timeout: 4))
    XCTAssertTrue(app.buttons["DSCF0424"].firstMatch.exists)
    XCTAssertFalse(app.buttons["DSCF0422"].exists)
  }

  func testOfflineLibrary() {
    let app = XCUIApplication()
    app.launchArguments = [
      "-TestRecipeLibrary", UUID().uuidString, "-ShowTab", "3", "-camera", " ", "-receive", "NO",
      "-pairedReceive", "NO",
    ]
    app.launch()
    XCTAssertTrue(app.buttons["Library"].firstMatch.waitForExistence(timeout: 10))
    app.buttons["Library"].firstMatch.tap()
    let add = app.buttons["New Custom Setting"].firstMatch
    XCTAssertTrue(add.waitForExistence(timeout: 4))
    capture("Library")
    add.tap()
    let name = app.textFields["name"].firstMatch
    XCTAssertTrue(name.waitForExistence(timeout: 5))
    capture("Editor")
    name.tap()
    name.typeText("Rain")
    app.buttons["Done"].firstMatch.tap()
    XCTAssertTrue(app.buttons["Edit"].firstMatch.waitForExistence(timeout: 5))
  }

  func testRecordTab() {
    XCUIDevice.shared.orientation = .portrait
    let app = XCUIApplication()
    app.launchArguments = ["-Studio", "success"]
    app.launch()
    let tab = app.tabBars.buttons["Record"].firstMatch
    XCTAssertTrue(tab.waitForExistence(timeout: 10))
    tab.tap()

    // Tab bar is hidden while monitoring.
    let movie = app.buttons["record.movie"].firstMatch
    XCTAssertTrue(movie.waitForExistence(timeout: 5))
    XCTAssertFalse(app.tabBars.firstMatch.isHittable)
    sleep(1)
    capture("RecordPortraitLiveScopes")

    // Exposure drawer open (MonitorCapturePanel) + writable Shutter & ISO stepping.
    let shutterCell = app.buttons["record.control.shutter"].firstMatch
    XCTAssertTrue(shutterCell.waitForExistence(timeout: 5))
    shutterCell.tap()
    let plusBtn = app.buttons["record.step.plus"].firstMatch
    XCTAssertTrue(plusBtn.waitForExistence(timeout: 5))
    plusBtn.tap()
    sleep(1)
    capture("RecordExposureDrawer")
    // Also verify writable ISO steps cleanly, then close the drawer.
    let isoCell = app.buttons["record.control.iso"].firstMatch
    if isoCell.waitForExistence(timeout: 2) {
      isoCell.tap()
      if plusBtn.waitForExistence(timeout: 2) { plusBtn.tap() }
      isoCell.tap()
    } else {
      shutterCell.tap()
    }
    sleep(1)

    // Open MonitorAssistPalette and toggle Parade + Vectorscope.
    let expandAssists = app.buttons["record.assist.expand"].firstMatch
    XCTAssertTrue(expandAssists.waitForExistence(timeout: 5))
    expandAssists.tap()
    sleep(1)

    let parade = app.buttons["record.assist.parade"].firstMatch
    let vectorscope = app.buttons["record.assist.vectorscope"].firstMatch
    let waveform = app.buttons["record.assist.waveform"].firstMatch
    let histogram = app.buttons["record.assist.histogram"].firstMatch
    let traffic = app.buttons["record.assist.traffic"].firstMatch
    XCTAssertTrue(parade.waitForExistence(timeout: 5))
    waveform.tap()
    histogram.tap()
    traffic.tap()
    parade.tap()
    vectorscope.tap()
    let collapseAssists = app.buttons["record.assist.collapse"].firstMatch
    if collapseAssists.waitForExistence(timeout: 2) { collapseAssists.tap() }
    sleep(1)
    capture("RecordParadeVectorscope")

    // False Color (GPU 64^3 scene-stop LUT + calibrated legend).
    XCTAssertTrue(expandAssists.waitForExistence(timeout: 5))
    expandAssists.tap()
    sleep(1)
    let falseColor = app.buttons["record.assist.falseColor"].firstMatch
    XCTAssertTrue(falseColor.waitForExistence(timeout: 5))
    parade.tap()
    vectorscope.tap()
    falseColor.tap()
    if collapseAssists.waitForExistence(timeout: 2) { collapseAssists.tap() }
    sleep(2)
    capture("RecordFalseColor")

    // Focus Peaking + Zebras + Grid + 2.39:1 Frame Guides (clipped to picture).
    XCTAssertTrue(expandAssists.waitForExistence(timeout: 5))
    expandAssists.tap()
    sleep(1)
    falseColor.tap()
    let peaking = app.buttons["record.assist.peaking"].firstMatch
    let zebras = app.buttons["record.assist.zebras"].firstMatch
    let grid = app.buttons["record.assist.grid"].firstMatch
    let guides = app.buttons["record.assist.guides"].firstMatch
    peaking.tap()
    zebras.tap()
    grid.tap()
    guides.tap()
    if collapseAssists.waitForExistence(timeout: 2) { collapseAssists.tap() }
    sleep(1)
    capture("RecordPeakingZebrasGrid")

    // Turn overlays back off, restore Waveform + Histogram + Traffic, and test Recording tally.
    XCTAssertTrue(expandAssists.waitForExistence(timeout: 5))
    expandAssists.tap()
    sleep(1)
    peaking.tap()
    zebras.tap()
    grid.tap()
    guides.tap()
    waveform.tap()
    histogram.tap()
    traffic.tap()
    if collapseAssists.waitForExistence(timeout: 2) { collapseAssists.tap() }

    movie.tap()
    let timecode = app.otherElements["record.timecode"].firstMatch
    XCTAssertTrue(timecode.waitForExistence(timeout: 5) || app.staticTexts["00:00:00"].waitForExistence(timeout: 2))
    sleep(1)
    capture("RecordPortraitRecording")
    movie.tap()
    sleep(1)

    // Landscape live scopes + recording.
    XCUIDevice.shared.orientation = .landscapeLeft
    sleep(2)
    capture("RecordLandscapeLiveScopes")
    movie.tap()
    sleep(1)
    capture("RecordLandscapeRecording")
    movie.tap()
    XCUIDevice.shared.orientation = .portrait
  }
}
