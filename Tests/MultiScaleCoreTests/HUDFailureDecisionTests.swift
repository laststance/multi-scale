import Foundation
import Testing

@testable import MultiScaleCore

// What a failure becomes in the interface, as unit tests (issue #21): which
// HUD line, whether the percentage hides, and when a failure is the notice.
@Suite("The failure presentations")
struct HUDFailureDecisionTests {
  func failure(_ code: MSCode, report: RestoreReport? = nil, fix: String? = nil) -> MSFailure {
    MSFailure(code, what: "test", fix: fix ?? code.defaultFix, restore: report)
  }

  @Test("A failure with a window away always becomes the notice")
  func aFailureWithAWindowAwayAlwaysBecomesTheNotice() {
    // Arrange: a window still away, whatever the failure was — even a trivial one.
    let report = RestoreReport(restored: 1, missing: [RestoreReport.Missing(appName: "Safari", bundleID: "com.apple.Safari", title: "")])

    // Act + Assert: the notice names the windows; the HUD line never shows instead.
    for code in [MSCode.appWillNotShrink, .windowInFullScreen, .appDidNotAnswer, .unexpected, .captureFailed] {
      #expect(HUDFailureDecision.make(failure: failure(code, report: report), appName: "Safari", currentPercent: 125, levelsInUse: 1) == .restoreNotice)
    }
    // A complete restore is not a notice.
    #expect(
      HUDFailureDecision.make(
        failure: failure(.appWillNotShrink, report: RestoreReport(restored: 2, missing: [])), appName: "Safari", currentPercent: 125, levelsInUse: 1)
        != .restoreNotice)
  }

  @Test("A window too large at the base says so, and at a zoomed step names the largest instead")
  func windowTooLargeLines() {
    // Arrange + Act + Assert
    #expect(
      HUDFailureDecision.make(failure: failure(.appWillNotShrink), appName: "Safari", currentPercent: 100, levelsInUse: 1)
        == .hud(line: Strings.HUD.windowTooLarge("Safari"), percent: 100, nudge: true))
    #expect(
      HUDFailureDecision.make(failure: failure(.appWillNotShrink), appName: "Safari", currentPercent: 140, levelsInUse: 1)
        == .hud(line: Strings.HUD.atLargest("Safari"), percent: 140, nudge: true))
    #expect(
      HUDFailureDecision.make(failure: failure(.appWillNotShrink), appName: "Safari", currentPercent: ZoomSteps.maximum, levelsInUse: 1)
        == .hud(line: Strings.HUD.atLargestStep("Safari"), percent: ZoomSteps.maximum, nudge: true))
  }

  @Test("Lines where no zoom happened hide the percentage")
  func linesWhereNoZoomHappenedHideThePercentage() {
    // Arrange + Act + Assert
    #expect(HUDFailureDecision.make(failure: failure(.appDidNotAnswer), appName: "Safari", currentPercent: 125, levelsInUse: 1).hudPercent == nil)
    #expect(HUDFailureDecision.make(failure: failure(.captureFailed), appName: "Safari", currentPercent: 125, levelsInUse: 1).hudPercent == nil)
    #expect(HUDFailureDecision.make(failure: failure(.sizeStillOwed), appName: "Safari", currentPercent: 125, levelsInUse: 1).hudPercent == nil)
  }

  @Test("A command line's mistakes never become a HUD")
  func aCommandLinesMistakesNeverBecomeAHUD() {
    // Arrange + Act + Assert
    for code in [MSCode.usage, .noSuchApp, .notAZoomStep, .agentNotRunning] {
      #expect(HUDFailureDecision.make(failure: failure(code), appName: "Safari", currentPercent: 100, levelsInUse: 1) == .nothing)
    }
  }

  @Test("A damaged record with nothing to name becomes the record notice")
  func aDamagedRecordBecomesTheRecordNotice() {
    // Arrange: partialRestore without a report — the journal could not be read.
    let damaged = HUDFailureDecision.make(failure: failure(.partialRestore), appName: "Safari", currentPercent: 100, levelsInUse: 1)
    let outOfReach = HUDFailureDecision.make(
      failure: failure(.partialRestore, fix: Strings.Failures.recordOutOfReachFix), appName: "Safari", currentPercent: 100, levelsInUse: 1)

    // Assert
    #expect(damaged == .recordNotice(outOfReach: false))
    #expect(outOfReach == .recordNotice(outOfReach: true))
  }
}

extension FailurePresentation {
  /// The percent of the HUD case, for expectations.
  var hudPercent: Int? {
    guard case .hud(_, let percent, _) = self else { return -1 }
    return percent
  }
}
