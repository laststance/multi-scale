import CoreGraphics
import Foundation

/// Every sentence the tool shows, in one place.
///
/// The first version is English only. Keeping all text here means a second
/// language starts from one file (issue #9), and tests can read the text the
/// user sees. Views and errors take their words from this type and contain no
/// literals of their own.
public enum Strings {
  /// The tool's name as shown to people.
  public static let productName = "multi-scale"

  // MARK: Keys, as shown in text

  public enum Keys {
    public static let zoomIn = "⌘ +"
    public static let zoomOut = "⌘ −"
    public static let reset = "⌘ 0"
    public static let alwaysZoomIn = "⌃ ⌘ +"
    public static let alwaysZoomOut = "⌃ ⌘ −"
    public static let alwaysReset = "⌃ ⌘ 0"
    public static let restoreAll = "⌃ ⌥ ⌘ 0"
  }

  // MARK: HUD

  public enum HUD {
    public static func percent(_ value: Int) -> String { "\(value)%" }
    /// The HUD's line under the large percentage, which already shows the number.
    public static let fittedMaximumLine = "Largest for this window"
    /// What VoiceOver says for a HUD: the app, the percentage and the line, as shown.
    public static func spoken(app: String, percent: Int?, line: String?) -> String {
      var parts = [app]
      if let percent { parts.append("\(percent) percent") }
      if let line { parts.append(line) }
      return parts.joined(separator: ", ")
    }
    public static func takeoverSpoken(_ app: String) -> String {
      "\(takeover(app)). To give it back, open multi-scale in the menu bar."
    }
    public static func giveItBackLabel(_ app: String) -> String { "Give \(Keys.zoomIn) back to \(app)" }
    public static func atLargest(_ app: String) -> String { "\(app) is at its largest zoom for this window" }
    /// The app is not zoomed and its window cannot shrink enough for the
    /// first step. The window's smallest size is what stands in the way, so
    /// nothing the user does to the window changes it: the line says what
    /// is so, and asks for nothing.
    public static func windowTooLarge(_ app: String) -> String { "\(app)'s window can't get small enough to zoom here" }
    public static func atLargestStep(_ app: String) -> String { "\(app) is at the largest zoom" }
    public static func fullScreen(_ app: String) -> String { "Leave full screen to zoom \(app)" }
    public static let notAvailable = "Zoom isn't available on this macOS version. Nothing was moved."
    /// A display cannot be made right now, for a reason the user can end.
    public static let blocked = "Zoom can't start right now. Choose Restore all windows in the menu bar, then try again."
    public static let captureEnded = "Zoom stopped: screen capture ended. Your windows are back."
    public static let displaysChanging = "The displays are changing. Try again in a moment."
    public static func notResponding(_ app: String) -> String { "\(app) isn't responding. Nothing was moved." }
    public static func sizeStillOwed(_ app: String) -> String {
      "\(app)'s window is still smaller than it was. Resize it by hand, then zoom."
    }
    public static let needsPermissions = "multi-scale needs two permissions. Open it from the menu bar."
    /// Both permissions are granted, and macOS still does not hand the keys
    /// and the pointer to the tool (MS1003). The menu bar item shows that
    /// state with a "Restart" button (``Popover/keysNotFollowed``), so the
    /// line sends the user there and names the step.
    public static let keysNotFollowed = "Zoom can't start right now. Restart multi-scale from the menu bar."
    public static func selfZoomHint(_ app: String) -> String {
      "\(app) zooms itself. \(Keys.alwaysZoomIn) zooms the whole app."
    }
    public static func takeover(_ app: String) -> String { "\(Keys.zoomIn) now zooms \(app)" }
    public static let giveItBack = "Give it back"
    public static func fullScreenTurnedOff(_ app: String) -> String {
      "\(app) went full screen. Its zoom is off."
    }
    public static let unexpected = "Something went wrong. Your windows are back."
    /// The record of moved windows was out of reach when the tool started, so
    /// nothing is zoomed until the next start. It may name windows that are
    /// not back.
    public static let recordOutOfReach = "Zoom can't start right now. Quit multi-scale and open it again."
    public static func tooManyLevels(_ room: Int) -> String {
      room == 1
        ? "Only one zoom size fits at once here. Reset another app first."
        : "Only \(room) different zoom sizes fit at once. Reset another app first."
    }
    public static func partialRestore(restored: Int, total: Int) -> String {
      "\(restored) of \(total) windows restored."
    }
  }

  // MARK: Menu bar item and popover

  public enum Popover {
    public static func toolTakesKey(_ app: String) -> String { "\(Keys.zoomIn) zooms \(app)." }
    public static func appKeepsKey(_ app: String) -> String {
      "\(app) keeps \(Keys.zoomIn). \(Keys.alwaysZoomIn) zooms it."
    }
    public static func appInFullScreen(_ app: String) -> String {
      "\(app) is in full screen. Leave full screen to zoom."
    }
    public static func menusNotReadYet(_ app: String) -> String {
      "Reading \(app)'s menus. \(Keys.alwaysZoomIn) zooms it."
    }
    public static let takeKeyHere = "Take \(Keys.zoomIn) here"
    public static let giveKeyBack = "Give \(Keys.zoomIn) back"
    public static let zoomedApps = "Zoomed apps"
    /// The heading when the app in front is zoomed too and has its own row above.
    public static let otherZoomedApps = "Other zoomed apps"
    public static let windowsAway = "A window is still away from its place."
    public static let restoreNow = "Restore"
    public static func fixLabel(_ permission: String) -> String { "Fix \(permission)" }
    public static func takeKeyLabel(_ app: String) -> String { "Take \(Keys.zoomIn) for \(app)" }
    public static func giveKeyBackLabel(_ app: String) -> String { "Give \(Keys.zoomIn) back to \(app)" }
    public static let pausedHint = "Zoom starts again once the permission is on."
    public static let reset = "Reset"
    public static let restoreAllWindows = "Restore all windows"
    public static let settings = "Settings…"
    public static let quit = "Quit"
    public static let nothingZoomed = "Nothing is zoomed"
    public static func howToStart(key: String) -> String { "Click an app and press \(key)" }
    public static let screenRecordingOff = "Screen Recording is off. Zoom is paused."
    public static let accessibilityOff = "Accessibility is off. Zoom is paused."
    /// Both permissions are on, and the keys and clicks still do not reach
    /// the tool: the event tap is off. A restart is the first thing to try.
    public static let keysNotFollowed = "macOS isn't passing keys and clicks to multi-scale. Zoom is paused."
    public static let restart = "Restart"
    public static let restartLabel = "Restart multi-scale"
    public static let pausedUntilRestart = "Restart multi-scale to zoom again. If a restart does not bring it back, `multi-scale doctor` says why."
    public static let fix = "Fix…"
    public static func largestTooltip(_ app: String) -> String { HUD.atLargest(app) }
    public static let noFrontmostApp = "No app is in front"

    // Spoken by VoiceOver.
    public static func statusTitle(zoomedApps: Int) -> String {
      switch zoomedApps {
      case 0: return "\(productName), no apps zoomed"
      case 1: return "\(productName), 1 app zoomed"
      default: return "\(productName), \(zoomedApps) apps zoomed"
      }
    }
    public static func needsAttention(_ reason: String) -> String { "\(productName) needs attention: \(reason)" }
    public static func zoomInLabel(_ app: String) -> String { "Zoom in \(app)" }
    public static func zoomOutLabel(_ app: String) -> String { "Zoom out \(app)" }
    public static func resetLabel(_ app: String) -> String { "Reset \(app) to 100 percent" }
  }

  // MARK: Setup window and demo

  public enum Setup {
    public static let windowTitle = "Set up multi-scale"
    public static let heading = "Zoom one app with \(Keys.zoomIn)"
    public static let subheading = "Two permissions make it work."
    public static let accessibilityName = "Accessibility"
    public static let accessibilityReason = "Moves the window and passes your pointer to it."
    public static let screenRecordingName = "Screen Recording"
    public static let screenRecordingReason =
      "Shows the zoomed window. Frames stay in memory on this Mac and are never saved."
    public static let indicatorNote = "While a window is zoomed, macOS shows its capture indicator in the menu bar."
    public static func footer(granted: Int) -> String { "\(granted) of 2 granted" }
    public static let footerRestart = "2 of 2 granted. Restart to finish."
    public static let openSystemSettings = "Open System Settings"
    public static let waiting = "Waiting for macOS…"
    public static let granted = "Granted"
    public static let notGranted = "Not granted"
    public static let restart = "Restart multi-scale"
    /// The heading while keys cannot reach the tool although both permissions
    /// are granted (MS1003): the demo waits for the event tap (issue #33).
    public static let tapOffHeading = "Zoom is not listening yet"
    public static let alreadyEnabled = "Already enabled in System Settings? Reset it for this build:"
    public static func resetCommand(service: String) -> String {
      "tccutil reset \(service) \(MultiScaleVersion.bundleIdentifier)"
    }
    public static let copy = "Copy"
    // Spoken by VoiceOver.
    public static func openSystemSettingsLabel(_ permission: String) -> String { "Open System Settings for \(permission)" }
    public static func copyLabel(_ permission: String) -> String { "Copy the reset command for \(permission)" }

    public static let demoInstruction = "Press \(Keys.zoomIn)"
    /// The word before the keycaps of the demo instruction.
    public static let demoPress = "Press"
    /// The keys drawn as keycaps after "Press".
    public static let demoKeycaps = ["⌘", "+"]
    public static let demoBody =
      "This window is an app like any other. Press Command-plus and everything in it gets larger. Command-minus brings it back."
    public static let demoRows = ["Installed", "Upgrades", "Services"]
    public static let demoDone = "That's it."
    public static let demoRule =
      "Works in any app. Apps with their own \(Keys.zoomIn) keep it. Use \(Keys.alwaysZoomIn) there."
    public static let demoSoftness = "Zoomed text is slightly soft, like the display's Larger Text setting."
    public static let done = "Done"
    public static let demoFailedHeading = "Zoom failed here"
    public static let demoNotPutBackHeading = "This window could not be put back"
    public static let demoNotPutBack = "It is still zoomed. Press Done to try again."
    public static func demoFailed(code: String) -> String { "Error \(code). Run `\(doctorCommand)` to see why." }
    public static let doctorCommand = "multi-scale doctor"
    public static let copyDoctorLabel = "Copy the doctor command"
  }

  // MARK: Settings

  public enum SettingsText {
    public static let windowTitle = "multi-scale Settings"
    public static let general = "General"
    public static let launchAtLogin = "Launch at login"
    /// Under the switch in a development build, which cannot be a login item.
    public static let launchAtLoginUnavailable = "Available once multi-scale is installed as an app."
    public static let launchAtLoginNeedsApproval = "Waiting for you to allow it in System Settings, under General, Login Items."
    public static let showHUD = "Show the zoom HUD"
    public static let showHint = "Show a hint in apps that zoom themselves"
    public static let keepPointerSpeed = "Keep the pointer's speed inside zoomed windows"
    public static let showDemo = "Show the demo"
    public static let shortcuts = "Shortcuts"
    public static let zoomIn = "Zoom in"
    public static let zoomOut = "Zoom out"
    public static let reset = "Reset"
    public static let restoreAll = "Restore all windows"
    /// Two shortcuts that do the same thing, for example "⌘ + and ⌃ ⌘ +".
    public static func either(_ first: String, _ second: String) -> String { "\(first) and \(second)" }
    public static let ownershipRule =
      "\(Keys.zoomIn) and \(Keys.zoomOut) belong to an app when its menus have their own \(Keys.zoomIn) or \(Keys.zoomOut)."
    public static let resetRule =
      "\(Keys.reset) and \(Keys.alwaysReset) are taken only while the app in front is zoomed, "
      + "and \(Keys.reset) only when the app's menus have no \(Keys.reset) of their own."
    public static let restoreRule = "\(Keys.restoreAll) is taken only while something is zoomed."
    public static let apps = "Apps"
    public static let columnApp = "App"
    public static let columnZoom = "Zoom"
    public static let columnOwner = "\(Keys.zoomIn) belongs to"
    public static func owner(_ owner: KeyOwner) -> String {
      switch owner {
      case .automatic: return "Automatic"
      case .tool: return productName
      case .app: return "The app"
      }
    }
    public static let remove = "Remove"
    // Spoken by VoiceOver.
    public static func removeLabel(_ app: String) -> String { "Remove \(app)" }
    public static func ownerLabel(_ app: String) -> String { "\(Keys.zoomIn) belongs to, for \(app)" }
    public static let noApps = "No apps yet. Zoom an app and it appears here."
    public static let about = "About"
    public static func version(_ value: String) -> String { "Version \(value)" }
    public static let noTelemetry = "No telemetry"
    public static let repository = "Repository"
    public static let reportProblem = "Report a problem"
    /// Under the two links: what "Report a problem" does besides opening the page.
    public static let reportProblemHint =
      "Report a problem copies the doctor report for you to paste into the issue. It holds no window title, and nothing is sent for you."
  }

  // MARK: Notices

  public enum Notices {
    public static let unexpectedQuit = "multi-scale quit unexpectedly. Your windows are back."
    /// The longest window title a notice shows, in characters. A browser's
    /// window is called after its page, and a title of a thousand characters
    /// would make the notice higher than the screen, with its buttons out
    /// of reach.
    public static let longestTitle = 60

    public static func partialRestore(restored: Int, total: Int, app: String, title: String) -> String {
      let shown = title.count > longestTitle ? title.prefix(longestTitle - 1) + "…" : title
      let named = shown.isEmpty ? "a window" : "'\(shown)'"
      return "\(restored) of \(total) windows restored. \(app): \(named) was not found."
    }
    public static let restoreFailed = "multi-scale ended unexpectedly and could not put your windows back."
    /// A restore that failed, with nothing said about how the agent ended.
    public static let restoreFailedWithoutACrash = "multi-scale could not put your windows back."
    /// The first line of the notice about a restore that failed.
    ///
    /// Only the run after a crash speaks of an unexpected end. The run after
    /// a quit the user chose, and the second try of any run, say what did
    /// not work and nothing more: "ended unexpectedly" would tell of a crash
    /// to a user who chose Quit. Called by restore-only mode when it shows
    /// the notice.
    ///
    /// - Parameter afterCrash: Whether this run tells of an agent that ended
    ///   unexpectedly.
    public static func restoreFailed(afterCrash: Bool) -> String {
      afterCrash ? restoreFailed : restoreFailedWithoutACrash
    }
    public static func restoreFailedDetail(_ code: MSCode) -> String {
      // This process holds the journal for as long as the notice is up: a
      // restore that is started before the notice is closed finds it taken.
      "\(code.title) (\(code.rawValue)). Close this notice, then run `multi-scale restore` in a terminal to see the fix."
    }
    /// Every window is where it belongs, and the record of moved windows
    /// could not be written. Not "could not put your windows back": they
    /// are back, by the agent's own quit or by this restore.
    public static let recordNotSaved = "multi-scale could not save its record of moved windows."
    public static let recordNotSavedDetail =
      "Your windows are back. The record still lists them as moved, so multi-scale may put them back once more. "
      + "Make sure the disk has free space, close this notice, then run `multi-scale restore` in a terminal to save the record."
    public static let restartByHand = "multi-scale could not restart itself. Quit it from its menu bar item and open it again."
    public static let tryAgain = "Try again"
    public static let lookOnFirstDesktop = "A window that is still missing may be on your first desktop."
    public static let recordUnreadable = "multi-scale could not read its record of moved windows."
    /// Without the record nobody knows which windows were away: the tool
    /// brings back what it finds on its displays and cannot say that this
    /// is all of them.
    public static let recordUnreadableDetail =
      "It brought back the windows it found on its displays, and cannot tell whether that is all of them. "
      + "Resize one that is too small by hand; one that is missing may be on your first desktop."
    /// The same when its folder was gone at the start, with its disk: the
    /// record is whole, and the next start puts back the windows it names.
    public static let recordOutOfReachDetail =
      "Its folder was not there when multi-scale started. Connect the disk that holds it, then quit multi-scale and open it again. "
      + "Nothing is zoomed until then."
    public static let dismiss = "Dismiss"
  }

  // MARK: Doctor report

  public enum Doctor {
    public static func displays(real: Int, virtual: Int, main: String) -> String { "\(real) real (main \(main)), \(virtual) virtual" }
    /// macOS gave no list of displays: a number would be a guess.
    public static func displaysNotListed(main: String) -> String { "macOS did not list the displays (main \(main))" }
    public static func cornerWithoutAction(_ corner: String) -> String { "\(corner), the first without a hot-corner action" }
    /// Every corner has an action: the one that is used is not a free one.
    public static func cornerAlthoughAllHaveActions(_ corner: String) -> String { "\(corner), although every corner has a hot-corner action" }
    public static let eventTap = "Event tap"
    public static let on = "on"
    public static let off = "off"
    public static let eventTapOffAlthoughGranted = "off, although Accessibility is granted"
    public static let eventTapNeedsAccessibility = "grant Accessibility, then restart multi-scale"
  }

  // MARK: Failures: what failed, with the real values

  public enum Failures {
    static func named(_ app: AppIdentity) -> String { "\(app.name) (\(app.bundleID))" }
    static func size(_ size: CGSize) -> String { "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))" }

    public static let accessibilityMissing = "zoom needs Accessibility, which is not granted to multi-scale"
    public static let screenRecordingMissing = "zoom needs Screen Recording, which is not granted to multi-scale"
    public static let inputNotFollowed =
      "zoom needs the event tap, which is off although Accessibility is granted: macOS does not hand the zoom keys and the pointer to multi-scale"
    public static let inputNotFollowedFix =
      "run `multi-scale quit`, then `open -a multi-scale`, and zoom again; if `multi-scale doctor` still shows the event tap as off, run "
      + "`tccutil reset Accessibility \(MultiScaleVersion.bundleIdentifier)` and enable multi-scale again"

    public static func willNotShrink(_ app: AppIdentity, percent: Int, minimum: CGSize, needed: CGSize) -> String {
      "zoom \(named(app)) to \(percent)% refused: the app will not shrink below \(size(minimum)), and \(percent)% needs \(size(needed))"
    }
    public static func alreadyLargest(_ app: AppIdentity, requested: Int, current: Int) -> String {
      "zoom \(named(app)) to \(requested)% refused: \(current)% is already the largest zoom its windows allow"
    }
    public static func atLargestStep(_ app: AppIdentity) -> String {
      "zoom \(named(app)) refused: \(ZoomSteps.maximum)% is the largest step"
    }
    public static func backAtSize(_ size: CGSize) -> String {
      "nothing; the window is back at \(Failures.size(size))"
    }
    /// The fix for an app that is not zoomed and cannot take the step that
    /// was asked for. A larger window would not help: the app's smallest
    /// window has to fit the level's display, whatever size it has on screen.
    public static func useSmallerStep(_ bundleID: String, step: Int) -> String {
      "run `multi-scale zoom \(bundleID) \(step)`, the largest step at which the window fits"
    }
    /// The fix for an app that is at the largest zoom its windows allow.
    public static func stayAtLargest(_ current: Int) -> String {
      "nothing to do: \(current)% is the largest zoom at which the app's windows fit this display"
    }
    public static func fullScreen(_ app: AppIdentity) -> String {
      "zoom \(named(app)) refused: its window is in native full screen"
    }
    public static func noSuchApp(_ query: String) -> String { "no running app matches \"\(query)\"" }
    public static func closestApp(_ app: AppIdentity) -> String {
      "the closest running app is \(named(app)); or use `frontmost`"
    }
    public static let noFrontmostApp = "no app is in front"
    public static func notAStep(_ text: String) -> String { "\(text) is not a zoom step" }
    public static func tooManyLevels(_ app: AppIdentity, percent: Int, inUse: [Int], room: Int) -> String {
      let used = inUse.sorted().map { "\($0)%" }.joined(separator: " and ")
      return "zoom \(named(app)) to \(percent)% refused: this display already carries \(inUse.count) zoom levels (\(used)) and has room for \(room)"
    }
    public static func useLevelInUse(_ bundleID: String, percent: Int) -> String {
      "reset another zoomed app, or use a percentage that is already in use: `multi-scale zoom \(bundleID) \(percent)`"
    }
    /// The fix for too many levels when no level in use is at a step.
    public static let resetAnotherApp = "reset another zoomed app"
    public static func didNotAnswer(_ app: AppIdentity, percent: Int) -> String {
      "zoom \(named(app)) to \(percent)% stopped: the app did not answer within 1 second"
    }
    public static func displayUnavailable(_ app: AppIdentity, percent: Int, detail: String) -> String {
      "zoom \(named(app)) to \(percent)% failed: a virtual display could not be created (\(detail))"
    }
    // Why a level's display could not be made: the detail of the line above.
    public static let slotsTooSmall = "the display slots were made before this display was connected and are too small for it"
    public static let slotsHaveNoRoom =
      "the display slots hang from corners where a level of this display would reach over another display"
    /// The fix for the two lines above: with nothing zoomed, a new set of slots is made.
    public static let resetZoomedAppsFix = "reset the zoomed apps once (`multi-scale restore` resets all), then zoom again"
    public static let slotsStillHoldAWindow =
      "a window is still on one of the display slots that have to be made again for this display"
    public static let zoomAgainSoonFix =
      "zoom again in a moment; `multi-scale restore` tries that window once more, and names it when it cannot be moved"
    public static func levelDisplayDidNotAppear(_ percent: Int) -> String { "the display for \(percent)% did not appear within 3 seconds" }
    public static let noCornerFree = "no corner of the display is free"
    public static let keeperGaveNoDisplays = "the keeper gave no displays"
    public static let noDisplayCreated = "macOS refused to create any virtual display"
    /// The keeper still holds displays this run did not make, and they could not be let go.
    public static let earlierDisplaysInTheWay =
      "displays of an earlier run are still there, with a window on one of them or without an answer about them"
    public static let earlierDisplaysFix =
      "run `multi-scale restore`, which brings such a window back and says so when it cannot, then zoom again"
    public static func captureFailed(_ app: AppIdentity, detail: String) -> String {
      "zoom \(named(app)) stopped: the capture stream failed (\(detail))"
    }
    public static func displaysChanging(_ app: AppIdentity) -> String {
      "zoom \(named(app)) refused: the displays or the login session are changing right now"
    }
    public static let streamStopped = "the stream stopped"
    /// A capture that ended between its start and its first use.
    public static let captureEndedAtStart = "the capture ended as it started"
    public static func captureFailedOnLevel(percent: Int, detail: String) -> String {
      "zoom at \(percent)% stopped: the capture stream failed (\(detail))"
    }
    public static func partialRestore(_ report: RestoreReport) -> String {
      let apps = Dictionary(grouping: report.missing, by: \.appName)
        .map { "\($0.value.count) of \($0.key)" }.sorted().joined(separator: ", ")
      return "restore finished for \(report.restored) of \(report.total) windows; not back yet: \(apps)"
    }
    public static func rollbackIncomplete(_ app: AppIdentity, windows: Int) -> String {
      "zoom \(named(app)) failed and \(windows) of its windows could not be put back"
    }
    public static func unexpected(_ detail: String) -> String { "unexpected failure: \(detail)" }
    /// `open` itself could not be run for an installed app that was started from a terminal.
    public static func launchServicesStartFailed(_ detail: String) -> String {
      unexpected("the app could not be started through Launch Services: \(detail)")
    }
    public static let agentNotRunning = "the multi-scale agent is not running"
    public static let agentUnreachableAfterUpgrade =
      "a previous-version multi-scale agent is running, but its control endpoint cannot be verified after the upgrade"
    /// The fix for a build that is not an installed app.
    public static let startDevelopmentAgent = "run `make run` in the checkout, in another terminal, then rerun"
    public static func journalUnreadable(_ path: String) -> String {
      "the record of moved windows could not be read; it was kept at \(path)"
    }
    /// What an unreadable record leaves: the tool no longer knows the windows'
    /// real sizes. (macOS often puts such a window back by itself once the
    /// tool's displays are gone, as seen in the virtual machine; the tool
    /// cannot promise it.)
    public static let journalUnreadableLeft =
      "windows that were zoomed are brought back onto the screen; one may still have its zoomed size, because the real sizes were in the record"
    public static let journalUnreadableFix =
      "resize a window that is too small by hand; if one is missing, look on your first desktop, and attach the kept file to an issue"
    /// The fix when a restore left no result: another process holds the lock.
    public static let restoreLeftNoResultFix =
      "another multi-scale process may be at work: close its notice or wait a moment, then run `multi-scale restore` again"
    /// The client could not read the record, and it is not the one to move it.
    public static func journalUnreadableInPlace(_ path: String) -> String {
      "the record of moved windows at \(path) could not be read"
    }
    /// Preserved recovery evidence that would not decode: the restore brought
    /// back what every readable copy held, and cannot say what was only here.
    public static func displacedEvidenceUnreadable(names: [String], restored: Int) -> String {
      "recovery evidence that could not be read is preserved as \(names.joined(separator: ", ")); \(restored) windows came back, and whether more are still away is unknown"
    }
    /// Two valid recovery copies that disagree on where a window belongs:
    /// one frame won the merge, and nothing can prove it is the right one.
    public static func displacedEvidenceConflicting(names: [String], restored: Int) -> String {
      "recovery copies that disagree on a window's place are preserved as \(names.joined(separator: ", ")); \(restored) windows came back, and at least one contested frame may be wrong"
    }
    /// What the user does about conflicting recovery copies.
    public static let recordConflictedFix = "check that every window sits where it belongs; the copies are kept beside the record and can be removed then"
    /// What the user does about preserved evidence that will not decode.
    public static let recordUnreadableFix = "the damaged copy is kept beside the record; if every window is back, it can be removed"
    /// The state folder went away with its volume in the moment between the
    /// agent's lock, which lies in it, and the read of the record.
    public static let recordOutOfReach = "the record of moved windows could not be read when multi-scale started: its folder was not there"
    public static let recordOutOfReachFix =
      "connect the disk that holds the state folder (`multi-scale doctor` shows where the folder is), then quit multi-scale and open it again"
    public static let couldNotStart = "multi-scale could not start"
    // What a failure left changed, where the code's own statement says too little.
    public static let nothingChanged = "nothing"
    public static let noWindowMoved = "nothing; no window was moved"
    public static let didNotStart = "nothing; multi-scale did not start"
    public static let recordNotClaimed = "unknown; the record of moved windows could not be claimed"
    public static let agentMayStillWork = "unknown; the agent may still be at work"
    public static let recordUnreadableLeft = "unknown; the record cannot be read"
    public static let recordUnreadableNoRestoreLeft = "unknown; the record cannot be read and the restore did not run"
    /// The fix when `multi-scale status` finds a record it cannot read.
    public static let recordUnreadableStatusFix =
      "run `multi-scale restore`, which brings back every window it finds on the tool's displays"
    /// A command the command line does not know.
    public static func unknownCommand(_ name: String) -> String { "unknown command \"\(name)\"" }
    public static let unknownCommandFix = "run `multi-scale --help` to list the commands"
    public static func stateFolderUnusable(_ detail: String) -> String { "multi-scale cannot use its folder: \(detail)" }
    public static func stateFolderUnusableFix(_ folder: String) -> String {
      "check that \(folder) exists, belongs to you, can be written to, and is on a filesystem that supports extended attributes, then start multi-scale again"
    }
    /// The lock was taken, and the socket the command line talks to could
    /// not be opened: the folder is fine, the socket is not.
    public static func controlSocketUnusable(_ detail: String) -> String {
      "multi-scale cannot open the socket its command line talks to: \(detail)"
    }
    public static func controlSocketUnusableFix(_ folder: String) -> String {
      "check that \(folder) exists, belongs to you and can be written to, and that no other program uses a socket in it, then start multi-scale again"
    }
    public static let agentQuitting = "the multi-scale agent is quitting"
    /// `multi-scale restore` found a record it could not read, the run moved
    /// it aside, and the run left no result.
    public static let journalSetAsideNoResult =
      "the record of moved windows could not be read and was moved aside; the restore did not say what it brought back"
    public static let journalSetAsideNoResultLeft =
      "unknown; windows on the tool's displays were brought back as far as the restore got"
    /// Windows without a record that could not be brought off the tool's displays.
    public static func windowsLeftOnDisplays(_ count: Int) -> String {
      count == 1
        ? "a window is still on one of multi-scale's displays, and could not be moved"
        : "\(count) windows are still on multi-scale's displays, and could not be moved"
    }
    /// Nothing is left on the displays, and the keeper did not confirm that they went.
    public static let displaysNotConfirmedGone =
      "multi-scale's displays are empty, and the keeper did not confirm that it removed them"
    public static let displaysNotConfirmedGoneLeft = "every window is on the screen; the empty displays may still be there"
    public static let displaysNotConfirmedGoneFix = "run `multi-scale restore` once more: it removes displays that are still there"
    public static let windowsLeftOnDisplaysLeft =
      "the displays are kept, so the windows stay where a later restore finds them; their record is gone, so they may keep their zoomed size"
    public static let windowsLeftOnDisplaysFix =
      "bring the app forward so that its desktop shows, or wait until it answers again, then run `multi-scale restore` once more; "
      + "resize a window that came back too small by hand"
    /// The restore is still running after the time a request may take.
    public static let restoreDidNotFinish = "the restore did not finish within 60 seconds"
    public static let restoreDidNotFinishLeft = "unknown; the restore is still running"
    public static let restoreDidNotFinishFix = "run `multi-scale status` to see which windows are still away"
    /// A zoom is still running after the time a request may take.
    public static let zoomDidNotFinishLeft = "unknown; the step may still finish"
    public static let zoomDidNotFinishFix =
      "run `multi-scale status` to see where the app is; `multi-scale restore` puts every window back"
    /// More requests are waiting than the agent takes at once.
    public static let agentBusy = "the multi-scale agent has too many requests waiting"
    /// A second `multi-scale quit` while the first is at work.
    public static let quitUnderWay = "the multi-scale agent is already quitting, and putting its windows back"
    public static let quitUnderWayLeft = "nothing; the first quit goes on"
    public static let quitUnderWayFix = "wait for the first `multi-scale quit` to end; its answer says which windows are back"
    /// A window that came back with the smaller size of an earlier zoom and
    /// does not take its real size: the app is not zoomed from that size.
    public static func sizeStillOwed(_ app: AppIdentity, percent: Int) -> String {
      "zoom \(named(app)) to \(percent)% stopped: a window still has the smaller size of an earlier zoom, and did not take its real size back"
    }
    /// `multi-scale restore` ran for a keeper's displays alone, and the run left no result.
    public static let restoreLeftNoResult = "the restore ended without saying what it did"
    public static let restoreLeftNoResultLeft =
      "unknown; a window without a record may still be on one of multi-scale's displays"
    /// Restore-only could not ask the keeper which displays it holds.
    public static let displaysNotLookedAt =
      "nobody could say what is on multi-scale's displays: the keeper or the window server did not answer"
    public static let displaysNotLookedAtLeft =
      "the displays are kept; a window without a record may still be on one of them"
    /// A damaged record that could not be moved aside: nothing is written over it.
    public static func journalInTheWay(_ path: String) -> String {
      "the damaged record of moved windows at \(path) could not be moved aside, and nothing is written over it"
    }
    public static func journalInTheWayFix(_ path: String) -> String {
      "move \(path) to another folder (it holds where windows belong that are away), then zoom again"
    }
    /// The fix when a restore finds that file still in the way.
    public static func journalInTheWayRestoreFix(_ path: String) -> String {
      "move \(path) to another folder and run `multi-scale restore` again; resize a window that kept its zoomed size by hand"
    }
    /// A window that fits its level by size but did not move inside the usable area.
    public static func windowDidNotMoveIn(_ app: AppIdentity, percent: Int) -> String {
      "zoom \(named(app)) to \(percent)% stopped: a window did not move to where all of it can be shown"
    }
    /// - Parameter cause: What the system said about the write, when it said anything.
    public static func journalNotWritten(cause: String?) -> String {
      "the record of moved windows could not be written" + (cause.map { ": \($0)" } ?? "")
    }
    public static let journalNotWrittenLeft =
      "your windows are where they should be; the record on disk is older, and is written again every two seconds"
    public static let journalNotWrittenFix =
      "free some disk space, or run `multi-scale doctor` to check the state folder; until then, quit multi-scale with its own Quit command"
    /// The same when the state folder is gone, with its volume: free space does not bring it back.
    public static let journalNotWrittenWhileFolderGoneFix =
      "connect the disk that holds the state folder again (`multi-scale doctor` shows where the folder is); "
      + "until then, quit multi-scale with its own Quit command"
    /// - Parameters:
    ///   - path: The journal file.
    ///   - cause: What the system said about the write, when it said anything.
    public static func journalNotWrittenAtQuit(path: String, cause: String?) -> String {
      "the record of moved windows (\(path)) could not be written before multi-scale quit" + (cause.map { ": \($0)" } ?? "")
    }
    /// Why nothing is written while a record that cannot be read is still
    /// where the new one would go.
    public static let journalInTheWayOfAWrite = "a record that cannot be read is in its place, and is not written over"
    /// Why nothing is written while the state folder is gone with its volume.
    public static let journalFolderGone = "its folder is not there"
    /// The same for restore-only mode, which ends right after its restore.
    public static func journalNotWrittenAfterRestore(path: String, cause: String?) -> String {
      "the record of moved windows (\(path)) could not be written after the restore" + (cause.map { ": \($0)" } ?? "")
    }
    public static let journalNotWrittenAfterRestoreLeft =
      "the windows on record are back; the record on disk still lists them as moved, so multi-scale puts them back once more when it starts"
    public static let journalNotWrittenAtQuitLeft =
      "the windows on record are back; the record on disk still lists them as moved, so they are put back once more "
      + "by multi-scale's helper now, or by multi-scale when it starts"
    public static let journalNotWrittenAtQuitFix =
      "make sure the disk has free space and the state folder can be written to (`multi-scale doctor` shows where it is), "
      + "then run `multi-scale restore`"
    /// The same when the state folder is gone, with its volume.
    public static let journalNotWrittenFolderGoneFix =
      "connect the disk that holds the state folder again (`multi-scale doctor` shows where the folder is), then run `multi-scale restore`"
    public static let zoomDidNotFinish = "the zoom did not finish within 30 seconds"
    public static let agentDidNotAnswer = "the multi-scale agent took the request and did not answer within 60 seconds"
    public static let agentDidNotAnswerFix =
      "run `multi-scale status` in a moment; if the agent stays silent, quit it from its menu bar item and run `multi-scale restore`"
  }
}
