import Foundation

// What a failure becomes in the interface, as a pure function (issue #21):
// which line the HUD shows, whether the percentage stays, and when a failure
// becomes the notice instead. The app target presents what this returns.

/// What the interface should do with a failure, decided.
public enum FailurePresentation: Equatable, Sendable {
  /// The restore notice names the windows that are still away and stays until
  /// the user has dealt with it. Windows come first, whatever the failure was.
  case restoreNotice
  /// The record-unreadable notice: nothing to name, nothing to try again from.
  /// The boolean is whether the record was out of reach rather than damaged.
  case recordNotice(outOfReach: Bool)
  /// A HUD line. `percent` is `nil` where no zoom happened, so the number hides.
  case hud(line: String, percent: Int?, nudge: Bool)
  /// Nothing for the interface: a mistake of a command line, said there already.
  case nothing
}

public enum HUDFailureDecision {
  /// Decides what a failure becomes in the interface.
  ///
  /// - Parameters:
  ///   - failure: The failure that arrived.
  ///   - appName: The name the line names, or the product's when no app is meant.
  ///   - currentPercent: The app's applied percentage, or the base when it is
  ///     not zoomed: "at its largest zoom" is true and useless then.
  ///   - levelsInUse: How many levels are in use, for the too-many line.
  public static func make(failure: MSFailure, appName: String, currentPercent: Int, levelsInUse: Int) -> FailurePresentation {
    // Windows that are still away come first, whatever the failure was.
    if let report = failure.restore, !report.isComplete {
      return .restoreNotice
    }
    switch failure.code {
    case .appWillNotShrink:
      let line: String
      if currentPercent <= ZoomSteps.base {
        line = Strings.HUD.windowTooLarge(appName)
      } else {
        line = currentPercent >= ZoomSteps.maximum ? Strings.HUD.atLargestStep(appName) : Strings.HUD.atLargest(appName)
      }
      // The picture nudges, as a still would have.
      return .hud(line: line, percent: currentPercent, nudge: true)
    case .windowInFullScreen:
      return .hud(line: Strings.HUD.fullScreen(appName), percent: currentPercent, nudge: false)
    case .appDidNotAnswer:
      return .hud(line: Strings.HUD.notResponding(appName), percent: nil, nudge: false)
    case .sizeStillOwed:
      return .hud(line: Strings.HUD.sizeStillOwed(appName), percent: nil, nudge: false)
    case .tooManyLevels:
      return .hud(line: Strings.HUD.tooManyLevels(max(1, levelsInUse)), percent: currentPercent, nudge: false)
    case .virtualDisplayUnavailable:
      // A fix of its own means: not this macOS, but something in the way
      // that the user can end.
      let line = failure.fix == MSCode.virtualDisplayUnavailable.defaultFix ? Strings.HUD.notAvailable : Strings.HUD.blocked
      return .hud(line: line, percent: nil, nudge: false)
    case .captureFailed:
      return .hud(line: Strings.HUD.captureEnded, percent: nil, nudge: false)
    case .displaysChanging:
      return .hud(line: Strings.HUD.displaysChanging, percent: currentPercent, nudge: false)
    case .accessibilityNotGranted, .screenRecordingNotGranted:
      return .hud(line: Strings.HUD.needsPermissions, percent: nil, nudge: false)
    case .grantRefusedForThisBuild:
      return .hud(line: Strings.HUD.keysNotFollowed, percent: nil, nudge: false)
    case .partialRestore:
      // Without a report there is nothing to name: the journal could not be
      // read. There is nothing to try again from either, so the notice says
      // what happened and what is left to do by hand.
      return .recordNotice(outOfReach: failure.fix == Strings.Failures.recordOutOfReachFix)
    case .unexpected:
      // "Your windows are back" is not known beside a record that was out of
      // reach at the start, and the next start is the way out.
      let line = failure.fix == Strings.Failures.recordOutOfReachFix ? Strings.HUD.recordOutOfReach : Strings.HUD.unexpected
      return .hud(line: line, percent: nil, nudge: false)
    case .usage, .noSuchApp, .notAZoomStep, .agentNotRunning, .agentUnreachableAfterUpgrade, .buildToolTooOld:
      // Mistakes of a command line: the terminal has said it.
      return .nothing
    }
  }
}
