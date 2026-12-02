import Foundation
import Testing

@testable import MultiScaleCore

// The popover's rules as unit tests (issue #21): the decision is a pure
// function, so each rule the design names has a test here, and the app
// target only adds icons and actions.
@Suite("The popover's decisions")
struct PopoverDecisionTests {
  let safari = AppIdentity(pid: 100, bundleID: "com.apple.Safari", name: "Safari")
  let notes = AppIdentity(pid: 200, bundleID: "com.apple.Notes", name: "Notes")

  func inputs(
    snapshot: ZoomSnapshot = ZoomSnapshot(), settings: Settings = Settings(),
    accessibility: Bool = true, screenCapture: Bool = true, tapRunning: Bool = true, tapEnabled: Bool = true,
    frontmost: FrontmostFacts? = nil
  ) -> PopoverDecisionInputs {
    PopoverDecisionInputs(
      snapshot: snapshot, settings: settings, accessibilityTrusted: accessibility, screenCaptureAllowed: screenCapture,
      tapRunning: tapRunning, tapEnabled: tapEnabled, frontmost: frontmost)
  }

  func facts(
    _ app: AppIdentity, terminated: Bool = false, fullScreen: Bool = false,
    menuZoomKeys: MenuReading.Result = .free, scanning: Bool = false
  ) -> FrontmostFacts {
    FrontmostFacts(app: app, terminated: terminated, fullScreen: fullScreen, menuZoomKeys: menuZoomKeys, menuScanning: scanning)
  }

  @Test("A zoomed app in front has one row, and is not listed a second time below")
  func aZoomedAppInFrontHasOneRow() {
    // Arrange: Safari zoomed and in front, Notes zoomed besides.
    let snapshot = ZoomSnapshot(apps: [
      AppZoomSnapshot(app: safari, requestedStep: 125, appliedPercent: 125),
      AppZoomSnapshot(app: notes, requestedStep: 150, appliedPercent: 150),
    ])

    // Act
    let decision = PopoverDecision.make(inputs(snapshot: snapshot, frontmost: facts(safari)))

    // Assert: one row per app, the frontmost one above, exactly once each.
    #expect(decision.frontmost?.pid == 100)
    #expect(decision.zoomedApps.map(\.pid) == [200])
  }

  @Test("An app that is not zoomed offers no Reset")
  func anAppThatIsNotZoomedOffersNoReset() {
    // Arrange: Safari in front, zoomed nowhere.
    let decision = PopoverDecision.make(inputs(frontmost: facts(safari)))

    // Assert
    #expect(decision.frontmost?.canReset == false)
    #expect(decision.frontmost?.percent == 100)
  }

  @Test("A zoomed app in front offers Reset")
  func aZoomedAppInFrontOffersReset() {
    // Arrange
    let snapshot = ZoomSnapshot(apps: [AppZoomSnapshot(app: safari, requestedStep: 125, appliedPercent: 125)])

    // Act
    let decision = PopoverDecision.make(inputs(snapshot: snapshot, frontmost: facts(safari)))

    // Assert
    #expect(decision.frontmost?.canReset == true)
  }

  @Test("While zoom is paused the rows say nothing about keys, and no stepper offers a step")
  func whileZoomIsPausedTheRowsSayNothingAboutKeys() {
    // Arrange: Accessibility taken away — every zoom is refused, whatever else.
    let snapshot = ZoomSnapshot(apps: [AppZoomSnapshot(app: safari, requestedStep: 125, appliedPercent: 125)])

    // Act
    let decision = PopoverDecision.make(inputs(snapshot: snapshot, accessibility: false, frontmost: facts(safari)))

    // Assert: the detail line is empty, nothing zooms in or out, no owner to switch.
    #expect(decision.problem == .accessibilityOff)
    #expect(decision.frontmost?.detail == "")
    #expect(decision.frontmost?.canZoomIn == false)
    #expect(decision.frontmost?.canZoomOut == false)
    #expect(decision.frontmost?.ownerActionIsTake == nil)
    #expect(decision.zoomedApps.isEmpty || decision.zoomedApps.allSatisfy { !$0.canZoomIn && !$0.canZoomOut })
  }

  @Test("A tap that is off outranks windows away, and windows away outrank a clear state")
  func problemPrecedence() {
    // Arrange: both a dead tap and windows away.
    let snapshot = ZoomSnapshot(hasUnresolvedWindows: true)

    // Act + Assert: the tap comes first — with a tap that is off every zoom is refused.
    #expect(PopoverDecision.make(inputs(snapshot: snapshot, tapRunning: false)).problem == .keysNotFollowed)
    // A clear state with windows away says so, and zoom is not paused by it.
    let decision = PopoverDecision.make(inputs(snapshot: snapshot))
    #expect(decision.problem == .windowsAway)
    #expect(PopoverProblemKind.windowsAway.pausesZoom == false)
    #expect(PopoverProblemKind.keysNotFollowed.pausesZoom == true)
  }

  @Test("An app in full screen names no owner switch and cannot zoom")
  func anAppInFullScreenNamesNoOwnerSwitch() {
    // Arrange
    let decision = PopoverDecision.make(inputs(frontmost: facts(safari, fullScreen: true)))

    // Assert
    #expect(decision.frontmost?.ownerActionIsTake == nil)
    #expect(decision.frontmost?.canZoomIn == false)
    #expect(decision.frontmost?.detail == Strings.Popover.appInFullScreen("Safari"))
  }

  @Test("At the largest step the plus button stays but is disabled with the reason")
  func atTheLargestStepPlusIsDisabledWithTheReason() {
    // Arrange: fitted maximum — what the app allows can have changed since.
    let snapshot = ZoomSnapshot(apps: [AppZoomSnapshot(app: safari, requestedStep: 200, appliedPercent: ZoomSteps.maximum)])

    // Act
    let decision = PopoverDecision.make(inputs(snapshot: snapshot, frontmost: facts(safari)))

    // Assert
    #expect(decision.frontmost?.canZoomIn == false)
    #expect(decision.frontmost?.zoomInHelp == Strings.Popover.largestTooltip("Safari"))
  }

  @Test("While the menus are being read the detail says so, and only then")
  func whileTheMenusAreBeingReadTheDetailSaysSo() {
    // Arrange: no reading yet and the scanner at work.
    let scanning = PopoverDecision.make(inputs(frontmost: facts(safari, menuZoomKeys: .unknown, scanning: true)))
    // A finished unknown reading is not "being read".
    let done = PopoverDecision.make(inputs(frontmost: facts(safari, menuZoomKeys: .unknown, scanning: false)))

    // Assert
    #expect(scanning.frontmost?.detail == Strings.Popover.menusNotReadYet("Safari"))
    #expect(done.frontmost?.detail != Strings.Popover.menusNotReadYet("Safari"))
  }

  @Test("A chosen key owner outranks every menu reading")
  func aChosenKeyOwnerOutranksEveryMenuReading() {
    // Arrange: the user gave the key to Safari — the menus do not matter.
    var settings = Settings()
    settings.apps["com.apple.Safari"] = AppSettings(name: "Safari", keyOwner: .app)

    // Act
    let decision = PopoverDecision.make(inputs(settings: settings, frontmost: facts(safari, menuZoomKeys: .free)))

    // Assert: the app keeps the key although the menus leave it free.
    #expect(decision.frontmost?.detail == Strings.Popover.appKeepsKey("Safari"))
    #expect(decision.startKey == Strings.Keys.alwaysZoomIn)
  }

  @Test("An automatic owner follows the menu reading")
  func anAutomaticOwnerFollowsTheMenuReading() {
    // Arrange + Act + Assert: free menus mean the tool takes the key.
    #expect(PopoverDecision.toolTakesKeys(keyOwner: .automatic, menuZoomKeys: .free) == true)
    #expect(PopoverDecision.toolTakesKeys(keyOwner: .automatic, menuZoomKeys: .owns) == false)
    // Unknown is not free: the plain key stays with the app until a reading exists.
    #expect(PopoverDecision.toolTakesKeys(keyOwner: .automatic, menuZoomKeys: .unknown) == false)
    #expect(PopoverDecision.toolTakesKeys(keyOwner: .tool, menuZoomKeys: .owns) == true)
    #expect(PopoverDecision.toolTakesKeys(keyOwner: .app, menuZoomKeys: .free) == false)
  }

  @Test("A terminated frontmost app gets no row")
  func aTerminatedFrontmostAppGetsNoRow() {
    // Arrange + Act
    let decision = PopoverDecision.make(inputs(frontmost: facts(safari, terminated: true)))

    // Assert
    #expect(decision.frontmost == nil)
  }

  @Test("The footer does not name the restore key while nothing is zoomed: the key is passed on to the app")
  func theRestoreKeyLineNeedsSomethingToRestore() {
    // Arrange: one zoomed app, or none.
    let zoomed = ZoomSnapshot(apps: [AppZoomSnapshot(app: safari, requestedStep: 125, appliedPercent: 125)])

    // Act + Assert: with a zoomed app the key works when the tap is enabled, and only then.
    #expect(PopoverDecision.make(inputs(snapshot: zoomed, tapEnabled: true)).restoreKeyWorks == true)
    #expect(PopoverDecision.make(inputs(snapshot: zoomed, tapEnabled: false)).restoreKeyWorks == false)
    // With nothing zoomed and nothing missing the key would fall through to the app:
    // the footer names nothing.
    #expect(PopoverDecision.make(inputs(tapEnabled: true)).restoreKeyWorks == false)
    // A window that could not be brought back counts as something to restore.
    var missing = ZoomSnapshot()
    missing.hasUnresolvedWindows = true
    #expect(PopoverDecision.make(inputs(snapshot: missing, tapEnabled: true)).restoreKeyWorks == true)
  }
}
