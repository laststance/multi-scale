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
    public static func percent(_ value: Int) -> String { L10n.format("{value}%", ["value": value]) }
    /// The HUD's line under the large percentage, which already shows the number.
    public static let fittedMaximumLine = L10n.text("Largest for this window")
    /// What VoiceOver says for a HUD: the app, the percentage and the line, as shown.
    public static func spoken(app: String, percent: Int?, line: String?) -> String {
      switch (percent, line) {
      case (let percent?, let line?):
        return L10n.format("{app}, {percent} percent, {line}", ["app": app, "percent": percent, "line": line])
      case (let percent?, nil):
        return L10n.format("{app}, {percent} percent", ["app": app, "percent": percent])
      case (nil, let line?):
        return L10n.format("{app}, {line}", ["app": app, "line": line])
      case (nil, nil): return app
      }
    }
    public static func takeoverSpoken(_ app: String) -> String {
      L10n.format("{takeover}. To give it back, open multi-scale in the menu bar.", ["takeover": takeover(app)])
    }
    public static func giveItBackLabel(_ app: String) -> String { L10n.format("Give {zoomIn} back to {app}", ["zoomIn": Keys.zoomIn, "app": app]) }
    public static func atLargest(_ app: String) -> String { L10n.format("{app} is at its largest zoom for this window", ["app": app]) }
    /// The app is not zoomed and its window cannot shrink enough for the
    /// first step. The window's smallest size is what stands in the way, so
    /// nothing the user does to the window changes it: the line says what
    /// is so, and asks for nothing.
    public static func windowTooLarge(_ app: String) -> String { L10n.format("{app}'s window can't get small enough to zoom here", ["app": app]) }
    public static func atLargestStep(_ app: String) -> String { L10n.format("{app} is at the largest zoom", ["app": app]) }
    public static func fullScreen(_ app: String) -> String { L10n.format("Leave full screen to zoom {app}", ["app": app]) }
    public static let notAvailable = L10n.text("Zoom isn't available on this macOS version. Nothing was moved.")
    /// A display cannot be made right now, for a reason the user can end.
    public static let blocked = L10n.text("Zoom can't start right now. Choose Restore all windows in the menu bar, then try again.")
    public static let captureEnded = L10n.text("Zoom stopped: screen capture ended. Your windows are back.")
    public static let displaysChanging = L10n.text("The displays are changing. Try again in a moment.")
    public static func notResponding(_ app: String) -> String { L10n.format("{app} isn't responding. Nothing was moved.", ["app": app]) }
    public static func sizeStillOwed(_ app: String) -> String {
      L10n.format("{app}'s window is still smaller than it was. Resize it by hand, then zoom.", ["app": app])
    }
    public static let needsPermissions = L10n.text("multi-scale needs two permissions. Open it from the menu bar.")
    /// Both permissions are granted, and macOS still does not hand the keys
    /// and the pointer to the tool (MS1003). The menu bar item shows that
    /// state with a "Restart" button (``Popover/keysNotFollowed``), so the
    /// line sends the user there and names the step.
    public static let keysNotFollowed = L10n.text("Zoom can't start right now. Restart multi-scale from the menu bar.")
    public static func selfZoomHint(_ app: String) -> String {
      L10n.format("{app} zooms itself. {alwaysZoomIn} zooms the whole app.", ["app": app, "alwaysZoomIn": Keys.alwaysZoomIn])
    }
    public static func takeover(_ app: String) -> String { L10n.format("{zoomIn} now zooms {app}", ["zoomIn": Keys.zoomIn, "app": app]) }
    public static let giveItBack = L10n.text("Give it back")
    public static func fullScreenTurnedOff(_ app: String) -> String {
      L10n.format("{app} went full screen. Its zoom is off.", ["app": app])
    }
    public static let unexpected = L10n.text("Something went wrong. Your windows are back.")
    /// The record of moved windows was out of reach when the tool started, so
    /// nothing is zoomed until the next start. It may name windows that are
    /// not back.
    public static let recordOutOfReach = L10n.text("Zoom can't start right now. Quit multi-scale and open it again.")
    public static func tooManyLevels(_ room: Int) -> String {
      room == 1
        ? L10n.text("Only one zoom size fits at once here. Reset another app first.")
        : L10n.format("Only {room} different zoom sizes fit at once. Reset another app first.", ["room": room])
    }
    public static func partialRestore(restored: Int, total: Int) -> String {
      L10n.format("{restored} of {total} windows restored.", ["restored": restored, "total": total])
    }
  }

  // MARK: Menu bar item and popover

  public enum Popover {
    public static func toolTakesKey(_ app: String) -> String { L10n.format("{zoomIn} zooms {app}.", ["zoomIn": Keys.zoomIn, "app": app]) }
    public static func appKeepsKey(_ app: String) -> String {
      L10n.format(
        "{app} keeps {zoomIn}. {alwaysZoomIn} zooms it.",
        ["app": app, "zoomIn": Keys.zoomIn, "alwaysZoomIn": Keys.alwaysZoomIn])
    }
    public static func appInFullScreen(_ app: String) -> String {
      L10n.format("{app} is in full screen. Leave full screen to zoom.", ["app": app])
    }
    public static func menusNotReadYet(_ app: String) -> String {
      L10n.format("Reading {app}'s menus. {alwaysZoomIn} zooms it.", ["app": app, "alwaysZoomIn": Keys.alwaysZoomIn])
    }
    public static let takeKeyHere = L10n.text("Take \(Keys.zoomIn) here")
    public static let giveKeyBack = L10n.text("Give \(Keys.zoomIn) back")
    public static let zoomedApps = L10n.text("Zoomed apps")
    /// The heading when the app in front is zoomed too and has its own row above.
    public static let otherZoomedApps = L10n.text("Other zoomed apps")
    public static let windowsAway = L10n.text("A window is still away from its place.")
    public static let restoreNow = L10n.text("Restore")
    public static func fixLabel(_ permission: String) -> String { L10n.format("Fix {permission}", ["permission": permission]) }
    public static func takeKeyLabel(_ app: String) -> String { L10n.format("Take {zoomIn} for {app}", ["zoomIn": Keys.zoomIn, "app": app]) }
    public static func giveKeyBackLabel(_ app: String) -> String { L10n.format("Give {zoomIn} back to {app}", ["zoomIn": Keys.zoomIn, "app": app]) }
    public static let pausedHint = L10n.text("Zoom starts again once the permission is on.")
    public static let reset = L10n.text("Reset")
    public static let restoreAllWindows = L10n.text("Restore all windows")
    public static let settings = L10n.text("Settings…")
    public static let quit = L10n.text("Quit")
    public static let nothingZoomed = L10n.text("Nothing is zoomed")
    public static func howToStart(key: String) -> String { L10n.format("Click an app and press {key}", ["key": key]) }
    public static let screenRecordingOff = L10n.text("Screen Recording is off. Zoom is paused.")
    public static let accessibilityOff = L10n.text("Accessibility is off. Zoom is paused.")
    /// Both permissions are on, and the keys and clicks still do not reach
    /// the tool: the event tap is off. A restart is the first thing to try.
    public static let keysNotFollowed = L10n.text("macOS isn't passing keys and clicks to multi-scale. Zoom is paused.")
    public static let restart = L10n.text("Restart")
    public static let restartLabel = L10n.text("Restart multi-scale")
    public static let pausedUntilRestart = L10n.text("Restart multi-scale to zoom again. If a restart does not bring it back, `multi-scale doctor` says why.")
    public static let fix = L10n.text("Fix…")
    public static func largestTooltip(_ app: String) -> String { HUD.atLargest(app) }
    public static let noFrontmostApp = L10n.text("No app is in front")

    // Spoken by VoiceOver.
    public static func statusTitle(zoomedApps: Int) -> String {
      switch zoomedApps {
      case 0: return L10n.format("{productName}, no apps zoomed", ["productName": productName])
      case 1: return L10n.format("{productName}, 1 app zoomed", ["productName": productName])
      default: return L10n.format("{productName}, {zoomedApps} apps zoomed", ["productName": productName, "zoomedApps": zoomedApps])
      }
    }
    public static func needsAttention(_ reason: String) -> String {
      L10n.format("{productName} needs attention: {reason}", ["productName": productName, "reason": reason])
    }
    public static func zoomInLabel(_ app: String) -> String { L10n.format("Zoom in {app}", ["app": app]) }
    public static func zoomOutLabel(_ app: String) -> String { L10n.format("Zoom out {app}", ["app": app]) }
    public static func resetLabel(_ app: String) -> String { L10n.format("Reset {app} to 100 percent", ["app": app]) }
  }

  // MARK: Setup window and demo

  public enum Setup {
    public static let windowTitle = L10n.text("Set up multi-scale")
    public static let heading = L10n.text("Zoom one app with \(Keys.zoomIn)")
    public static let subheading = L10n.text("Two permissions make it work.")
    public static let accessibilityName = L10n.text("Accessibility")
    public static let accessibilityReason = L10n.text("Moves the window and passes your pointer to it.")
    public static let screenRecordingName = L10n.text("Screen Recording")
    public static let screenRecordingReason = L10n.text(
      "Shows the zoomed window. Frames stay in memory on this Mac and are never saved.")
    public static let indicatorNote = L10n.text("While a window is zoomed, macOS shows its capture indicator in the menu bar.")
    public static func footer(granted: Int) -> String { L10n.format("{granted} of 2 granted", ["granted": granted]) }
    public static let footerRestart = L10n.text("2 of 2 granted. Restart to finish.")
    public static let openSystemSettings = L10n.text("Open System Settings")
    public static let waiting = L10n.text("Waiting for macOS…")
    public static let granted = L10n.text("Granted")
    public static let notGranted = L10n.text("Not granted")
    public static let restart = L10n.text("Restart multi-scale")
    /// The heading while keys cannot reach the tool although both permissions
    /// are granted (MS1003): the demo waits for the event tap (issue #33).
    public static let tapOffHeading = L10n.text("Zoom is not listening yet")
    public static let alreadyEnabled = L10n.text("Already enabled in System Settings? Reset it for this build:")
    public static func resetCommand(service: String) -> String {
      // A command is copied into a terminal verbatim: it stays English in every locale.
      "tccutil reset \(service) \(MultiScaleVersion.bundleIdentifier)"
    }
    public static let copy = L10n.text("Copy")
    // Spoken by VoiceOver.
    public static func openSystemSettingsLabel(_ permission: String) -> String {
      L10n.format("Open System Settings for {permission}", ["permission": permission])
    }
    public static func copyLabel(_ permission: String) -> String { L10n.format("Copy the reset command for {permission}", ["permission": permission]) }

    public static let demoInstruction = L10n.text("Press \(Keys.zoomIn)")
    /// The word before the keycaps of the demo instruction.
    public static let demoPress = L10n.text("Press")
    /// The keys drawn as keycaps after "Press".
    public static var demoKeycaps: [String] { L10n.usesJapanese ? [] : ["⌘", "+"] }
    public static let demoBody = L10n.text(
      "This window is an app like any other. Press Command-plus and everything in it gets larger. Command-minus brings it back.")
    public static let demoRows = [L10n.text("Installed"), L10n.text("Upgrades"), L10n.text("Services")]
    public static let demoDone = L10n.text("That's it.")
    public static let demoRule = L10n.text(
      "Works in any app. Apps with their own \(Keys.zoomIn) keep it. Use \(Keys.alwaysZoomIn) there.")
    public static let demoSoftness = L10n.text("Zoomed text is slightly soft, like the display's Larger Text setting.")
    public static let done = L10n.text("Done")
    public static let demoFailedHeading = L10n.text("Zoom failed here")
    public static let demoNotPutBackHeading = L10n.text("This window could not be put back")
    public static let demoNotPutBack = L10n.text("It is still zoomed. Press Done to try again.")
    public static func demoFailed(code: String) -> String {
      L10n.format("Error {code}. Run `{doctorCommand}` to see why.", ["code": code, "doctorCommand": doctorCommand])
    }
    public static let doctorCommand = "multi-scale doctor"
    public static let copyDoctorLabel = L10n.text("Copy the doctor command")
  }

  // MARK: Settings

  public enum SettingsText {
    public static let windowTitle = L10n.text("multi-scale Settings")
    public static let general = L10n.text("General")
    public static let launchAtLogin = L10n.text("Launch at login")
    /// Under the switch in a development build, which cannot be a login item.
    public static let launchAtLoginUnavailable = L10n.text("Available once multi-scale is installed as an app.")
    public static let launchAtLoginNeedsApproval = L10n.text("Waiting for you to allow it in System Settings, under General, Login Items.")
    public static let showHUD = L10n.text("Show the zoom HUD")
    public static let showHint = L10n.text("Show a hint in apps that zoom themselves")
    public static let keepPointerSpeed = L10n.text("Keep the pointer's speed inside zoomed windows")
    /// Under the switch while this version does not apply the setting.
    public static let keepPointerSpeedUnavailable = L10n.text(
      "Not applied in this version: it froze the pointer on real hardware, and returns once that is repaired.")
    public static let showDemo = L10n.text("Show the demo")
    public static let shortcuts = L10n.text("Shortcuts")
    public static let zoomIn = L10n.text("Zoom in")
    public static let zoomOut = L10n.text("Zoom out")
    public static let reset = L10n.text("Reset")
    public static let restoreAll = L10n.text("Restore all windows")
    /// Two shortcuts that do the same thing, for example "⌘ + and ⌃ ⌘ +".
    public static func either(_ first: String, _ second: String) -> String { L10n.format("{first} and {second}", ["first": first, "second": second]) }
    public static let ownershipRule = L10n.text(
      "\(Keys.zoomIn) and \(Keys.zoomOut) belong to an app when its menus have their own \(Keys.zoomIn) or \(Keys.zoomOut).")
    public static let resetRule = L10n.text(
      "\(Keys.reset) and \(Keys.alwaysReset) are taken only while the app in front is zoomed, "
        + "and \(Keys.reset) only when the app's menus have no \(Keys.reset) of their own.")
    public static let restoreRule = L10n.text("\(Keys.restoreAll) is taken only while something is zoomed.")
    public static let apps = L10n.text("Apps")
    public static let columnApp = L10n.text("App")
    public static let columnZoom = L10n.text("Zoom")
    public static let columnOwner = L10n.text("\(Keys.zoomIn) belongs to")
    public static func owner(_ owner: KeyOwner) -> String {
      switch owner {
      case .automatic: return L10n.text("Automatic")
      case .tool: return productName
      case .app: return L10n.text("The app")
      }
    }
    public static let remove = L10n.text("Remove")
    // Spoken by VoiceOver.
    public static func removeLabel(_ app: String) -> String { L10n.format("Remove {app}", ["app": app]) }
    public static func ownerLabel(_ app: String) -> String { L10n.format("{zoomIn} belongs to, for {app}", ["zoomIn": Keys.zoomIn, "app": app]) }
    public static let noApps = L10n.text("No apps yet. Zoom an app and it appears here.")
    public static let about = L10n.text("About")
    public static func version(_ value: String) -> String { L10n.format("Version {value}", ["value": value]) }
    public static let noTelemetry = L10n.text("No telemetry")
    public static let repository = L10n.text("Repository")
    public static let reportProblem = L10n.text("Report a problem")
    /// Under the two links: what "Report a problem" does besides opening the page.
    public static let reportProblemHint = L10n.text(
      "Report a problem copies the doctor report for you to paste into the issue. It holds no window title, and nothing is sent for you.")
  }

  // MARK: Notices

  public enum Notices {
    public static let unexpectedQuit = L10n.text("multi-scale quit unexpectedly. Your windows are back.")
    /// The longest window title a notice shows, in characters. A browser's
    /// window is called after its page, and a title of a thousand characters
    /// would make the notice higher than the screen, with its buttons out
    /// of reach.
    public static let longestTitle = 60

    public static func partialRestore(restored: Int, total: Int, app: String, title: String) -> String {
      let shown = title.count > longestTitle ? title.prefix(longestTitle - 1) + "…" : title
      let named = shown.isEmpty ? L10n.text("a window") : "'\(shown)'"
      return L10n.format(
        "{restored} of {total} windows restored. {app}: {named} was not found.",
        ["restored": restored, "total": total, "app": app, "named": named])
    }
    public static let restoreFailed = L10n.text("multi-scale ended unexpectedly and could not put your windows back.")
    /// A restore that failed, with nothing said about how the agent ended.
    public static let restoreFailedWithoutACrash = L10n.text("multi-scale could not put your windows back.")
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
      L10n.format(
        "{title} ({code}). Close this notice, then run `multi-scale restore` in a terminal to see the fix.",
        ["title": code.title, "code": code.rawValue])
    }
    /// Every window is where it belongs, and the record of moved windows
    /// could not be written. Not "could not put your windows back": they
    /// are back, by the agent's own quit or by this restore.
    public static let recordNotSaved = L10n.text("multi-scale could not save its record of moved windows.")
    public static let recordNotSavedDetail = L10n.text(
      "Your windows are back. The record still lists them as moved, so multi-scale may put them back once more. "
        + "Make sure the disk has free space, close this notice, then run `multi-scale restore` in a terminal to save the record.")
    public static let restartByHand = L10n.text("multi-scale could not restart itself. Quit it from its menu bar item and open it again.")
    public static let tryAgain = L10n.text("Try again")
    public static let lookOnFirstDesktop = L10n.text("A window that is still missing may be on your first desktop.")
    public static let recordUnreadable = L10n.text("multi-scale could not read its record of moved windows.")
    /// Without the record nobody knows which windows were away: the tool
    /// brings back what it finds on its displays and cannot say that this
    /// is all of them.
    public static let recordUnreadableDetail = L10n.text(
      "It brought back the windows it found on its displays, and cannot tell whether that is all of them. "
        + "Resize one that is too small by hand; one that is missing may be on your first desktop.")
    /// The same when its folder was gone at the start, with its disk: the
    /// record is whole, and the next start puts back the windows it names.
    public static let recordOutOfReachDetail = L10n.text(
      "Its folder was not there when multi-scale started. Connect the disk that holds it, then quit multi-scale and open it again. "
        + "Nothing is zoomed until then.")
    public static let dismiss = L10n.text("Dismiss")
  }

  // MARK: Doctor report

  public enum Doctor {
    public static func displays(real: Int, virtual: Int, main: String) -> String {
      L10n.format("{real} real (main {main}), {virtual} virtual", ["real": real, "main": main, "virtual": virtual])
    }
    /// macOS gave no list of displays: a number would be a guess.
    public static func displaysNotListed(main: String) -> String { L10n.format("macOS did not list the displays (main {main})", ["main": main]) }
    public static func cornerWithoutAction(_ corner: String) -> String { L10n.format("{corner}, the first without a hot-corner action", ["corner": corner]) }
    /// Every corner has an action: the one that is used is not a free one.
    public static func cornerAlthoughAllHaveActions(_ corner: String) -> String {
      L10n.format("{corner}, although every corner has a hot-corner action", ["corner": corner])
    }
    public static let eventTap = L10n.text("Event tap")
    public static let on = L10n.text("on")
    public static let off = L10n.text("off")
    public static let eventTapOffAlthoughGranted = L10n.text("off, although Accessibility is granted")
    public static let eventTapNeedsAccessibility = L10n.text("grant Accessibility, then restart multi-scale")
  }

  // MARK: Failures: what failed, with the real values

  public enum Failures {
    static func named(_ app: AppIdentity) -> String { "\(app.name) (\(app.bundleID))" }
    static func size(_ size: CGSize) -> String { "\(Int(size.width.rounded()))x\(Int(size.height.rounded()))" }

    public static let accessibilityMissing = L10n.text("zoom needs Accessibility, which is not granted to multi-scale")
    public static let screenRecordingMissing = L10n.text("zoom needs Screen Recording, which is not granted to multi-scale")
    public static let inputNotFollowed = L10n.text(
      "zoom needs the event tap, which is off although Accessibility is granted: macOS does not hand the zoom keys and the pointer to multi-scale")
    public static let inputNotFollowedFix = L10n.text(
      "run `multi-scale quit`, then `open -a multi-scale`, and zoom again; if `multi-scale doctor` still shows the event tap as off, run "
        + "`tccutil reset Accessibility \(MultiScaleVersion.bundleIdentifier)` and enable multi-scale again")

    public static func willNotShrink(_ app: AppIdentity, percent: Int, minimum: CGSize, needed: CGSize) -> String {
      L10n.format(
        "zoom {app} to {percent}% refused: the app will not shrink below {minimum}, and {percent}% needs {needed}",
        ["app": named(app), "percent": percent, "minimum": size(minimum), "needed": size(needed)])
    }
    public static func alreadyLargest(_ app: AppIdentity, requested: Int, current: Int) -> String {
      L10n.format(
        "zoom {app} to {requested}% refused: {current}% is already the largest zoom its windows allow",
        ["app": named(app), "requested": requested, "current": current])
    }
    public static func atLargestStep(_ app: AppIdentity) -> String {
      L10n.format("zoom {app} refused: {maximum}% is the largest step", ["app": named(app), "maximum": ZoomSteps.maximum])
    }
    public static func backAtSize(_ size: CGSize) -> String {
      L10n.format("nothing; the window is back at {size}", ["size": Failures.size(size)])
    }
    /// The fix for an app that is not zoomed and cannot take the step that
    /// was asked for. A larger window would not help: the app's smallest
    /// window has to fit the level's display, whatever size it has on screen.
    public static func useSmallerStep(_ bundleID: String, step: Int) -> String {
      L10n.format(
        "run `multi-scale zoom {bundleID} {step}`, the largest step at which the window fits", ["bundleID": bundleID, "step": step])
    }
    /// The fix for an app that is at the largest zoom its windows allow.
    public static func stayAtLargest(_ current: Int) -> String {
      L10n.format(
        "nothing to do: {current}% is the largest zoom at which the app's windows fit this display", ["current": current])
    }
    public static func fullScreen(_ app: AppIdentity) -> String {
      L10n.format("zoom {app} refused: its window is in native full screen", ["app": named(app)])
    }
    public static func noSuchApp(_ query: String) -> String { L10n.format("no running app matches \"{query}\"", ["query": query]) }
    public static func closestApp(_ app: AppIdentity) -> String {
      L10n.format("the closest running app is {app}; or use `frontmost`", ["app": named(app)])
    }
    public static let noFrontmostApp = L10n.text("no app is in front")
    public static func notAStep(_ text: String) -> String { L10n.format("{text} is not a zoom step", ["text": text]) }
    public static func tooManyLevels(_ app: AppIdentity, percent: Int, inUse: [Int], room: Int) -> String {
      let used = inUse.sorted().map { "\($0)%" }.joined(separator: " and ")
      return L10n.format(
        "zoom {app} to {percent}% refused: this display already carries {count} zoom levels ({used}) and has room for {room}",
        ["app": named(app), "percent": percent, "count": inUse.count, "used": used, "room": room])
    }
    public static func useLevelInUse(_ bundleID: String, percent: Int) -> String {
      L10n.format(
        "reset another zoomed app, or use a percentage that is already in use: `multi-scale zoom {bundleID} {percent}`",
        ["bundleID": bundleID, "percent": percent])
    }
    /// The fix for too many levels when no level in use is at a step.
    public static let resetAnotherApp = L10n.text("reset another zoomed app")
    public static func didNotAnswer(_ app: AppIdentity, percent: Int) -> String {
      L10n.format(
        "zoom {app} to {percent}% stopped: the app did not answer within 1 second", ["app": named(app), "percent": percent])
    }
    public static func displayUnavailable(_ app: AppIdentity, percent: Int, detail: String) -> String {
      L10n.format(
        "zoom {app} to {percent}% failed: a virtual display could not be created ({detail})",
        ["app": named(app), "percent": percent, "detail": detail])
    }
    // Why a level's display could not be made: the detail of the line above.
    public static let slotsTooSmall = L10n.text("the display slots were made before this display was connected and are too small for it")
    public static let slotsHaveNoRoom = L10n.text(
      "the display slots hang from corners where a level of this display would reach over another display")
    /// The fix for the two lines above: with nothing zoomed, a new set of slots is made.
    public static let resetZoomedAppsFix = L10n.text("reset the zoomed apps once (`multi-scale restore` resets all), then zoom again")
    public static let slotsStillHoldAWindow = L10n.text(
      "a window is still on one of the display slots that have to be made again for this display")
    public static let zoomAgainSoonFix = L10n.text(
      "zoom again in a moment; `multi-scale restore` tries that window once more, and names it when it cannot be moved")
    public static func levelDisplayDidNotAppear(_ percent: Int) -> String {
      L10n.format("the display for {percent}% did not appear within 3 seconds", ["percent": percent])
    }
    public static let noCornerFree = L10n.text("no corner of the display is free")
    public static let keeperGaveNoDisplays = L10n.text("the keeper gave no displays")
    public static let noDisplayCreated = L10n.text("macOS refused to create any virtual display")
    /// The keeper still holds displays this run did not make, and they could not be let go.
    public static let earlierDisplaysInTheWay = L10n.text(
      "displays of an earlier run are still there, with a window on one of them or without an answer about them")
    public static let earlierDisplaysFix = L10n.text(
      "run `multi-scale restore`, which brings such a window back and says so when it cannot, then zoom again")
    public static func captureFailed(_ app: AppIdentity, detail: String) -> String {
      L10n.format(
        "zoom {app} stopped: the capture stream failed ({detail})", ["app": named(app), "detail": detail])
    }
    public static func displaysChanging(_ app: AppIdentity) -> String {
      L10n.format(
        "zoom {app} refused: the displays or the login session are changing right now", ["app": named(app)])
    }
    public static let streamStopped = L10n.text("the stream stopped")
    /// A capture that ended between its start and its first use.
    public static let captureEndedAtStart = L10n.text("the capture ended as it started")
    public static func captureFailedOnLevel(percent: Int, detail: String) -> String {
      L10n.format(
        "zoom at {percent}% stopped: the capture stream failed ({detail})", ["percent": percent, "detail": detail])
    }
    public static func partialRestore(_ report: RestoreReport) -> String {
      let apps = Dictionary(grouping: report.missing, by: \.appName)
        .map { "\($0.value.count) of \($0.key)" }.sorted().joined(separator: ", ")
      return L10n.format(
        "restore finished for {restored} of {total} windows; not back yet: {apps}",
        ["restored": report.restored, "total": report.total, "apps": apps])
    }
    public static func rollbackIncomplete(_ app: AppIdentity, windows: Int) -> String {
      L10n.format(
        "zoom {app} failed and {windows} of its windows could not be put back", ["app": named(app), "windows": windows])
    }
    public static func unexpected(_ detail: String) -> String { L10n.format("unexpected failure: {detail}", ["detail": detail]) }
    /// `open` itself could not be run for an installed app that was started from a terminal.
    public static func launchServicesStartFailed(_ detail: String) -> String {
      L10n.format("unexpected failure: the app could not be started through Launch Services: {detail}", ["detail": detail])
    }
    public static let agentNotRunning = L10n.text("the multi-scale agent is not running")
    public static let agentUnreachableAfterUpgrade = L10n.text(
      "a previous-version multi-scale agent is running, but its control endpoint cannot be verified after the upgrade")
    /// The fix for a build that is not an installed app.
    public static let startDevelopmentAgent = L10n.text("run `make run` in the checkout, in another terminal, then rerun")
    public static func journalUnreadable(_ path: String) -> String {
      L10n.format("the record of moved windows could not be read; it was kept at {path}", ["path": path])
    }
    /// What an unreadable record leaves: the tool no longer knows the windows'
    /// real sizes. (macOS often puts such a window back by itself once the
    /// tool's displays are gone, as seen in the virtual machine; the tool
    /// cannot promise it.)
    public static let journalUnreadableLeft = L10n.text(
      "windows that were zoomed are brought back onto the screen; one may still have its zoomed size, because the real sizes were in the record")
    public static let journalUnreadableFix = L10n.text(
      "resize a window that is too small by hand; if one is missing, look on your first desktop, and attach the kept file to an issue")
    /// The fix when a restore left no result: another process holds the lock.
    public static let restoreLeftNoResultFix = L10n.text(
      "another multi-scale process may be at work: close its notice or wait a moment, then run `multi-scale restore` again")
    /// The client could not read the record, and it is not the one to move it.
    public static func journalUnreadableInPlace(_ path: String) -> String {
      L10n.format("the record of moved windows at {path} could not be read", ["path": path])
    }
    /// Preserved recovery evidence that would not decode: the restore brought
    /// back what every readable copy held, and cannot say what was only here.
    public static func displacedEvidenceUnreadable(names: [String], restored: Int) -> String {
      L10n.format(
        "recovery evidence that could not be read is preserved as {names}; {restored} windows came back, and whether more are still away is unknown",
        ["names": names.joined(separator: ", "), "restored": restored])
    }
    /// Two valid recovery copies that disagree on where a window belongs:
    /// one frame won the merge, and nothing can prove it is the right one.
    public static func displacedEvidenceConflicting(names: [String], restored: Int) -> String {
      L10n.format(
        "recovery copies that disagree on a window's place are preserved as {names}; {restored} windows came back, and at least one contested frame may be wrong",
        ["names": names.joined(separator: ", "), "restored": restored])
    }
    /// What the user does about conflicting recovery copies.
    public static let recordConflictedFix = L10n.text(
      "check that every window sits where it belongs; the copies are kept beside the record and can be removed then")
    /// What the user does about preserved evidence that will not decode.
    public static let recordUnreadableFix = L10n.text("the damaged copy is kept beside the record; if every window is back, it can be removed")
    /// The state folder went away with its volume in the moment between the
    /// agent's lock, which lies in it, and the read of the record.
    public static let recordOutOfReach = L10n.text("the record of moved windows could not be read when multi-scale started: its folder was not there")
    public static let recordOutOfReachFix = L10n.text(
      "connect the disk that holds the state folder (`multi-scale doctor` shows where the folder is), then quit multi-scale and open it again")
    public static let couldNotStart = L10n.text("multi-scale could not start")
    // What a failure left changed, where the code's own statement says too little.
    public static let nothingChanged = L10n.text("nothing")
    public static let noWindowMoved = L10n.text("nothing; no window was moved")
    public static let didNotStart = L10n.text("nothing; multi-scale did not start")
    public static let recordNotClaimed = L10n.text("unknown; the record of moved windows could not be claimed")
    public static let agentMayStillWork = L10n.text("unknown; the agent may still be at work")
    public static let recordUnreadableLeft = L10n.text("unknown; the record cannot be read")
    public static let recordUnreadableNoRestoreLeft = L10n.text("unknown; the record cannot be read and the restore did not run")
    /// The fix when `multi-scale status` finds a record it cannot read.
    public static let recordUnreadableStatusFix = L10n.text(
      "run `multi-scale restore`, which brings back every window it finds on the tool's displays")
    /// A command the command line does not know.
    public static func unknownCommand(_ name: String) -> String { L10n.format("unknown command \"{name}\"", ["name": name]) }
    public static let unknownCommandFix = L10n.text("run `multi-scale --help` to list the commands")
    public static func stateFolderUnusable(_ detail: String) -> String { L10n.format("multi-scale cannot use its folder: {detail}", ["detail": detail]) }
    public static func stateFolderUnusableFix(_ folder: String) -> String {
      L10n.format(
        "check that {folder} exists, belongs to you, can be written to, and is on a filesystem that supports extended attributes, then start multi-scale again",
        ["folder": folder])
    }
    /// The lock was taken, and the socket the command line talks to could
    /// not be opened: the folder is fine, the socket is not.
    public static func controlSocketUnusable(_ detail: String) -> String {
      L10n.format("multi-scale cannot open the socket its command line talks to: {detail}", ["detail": detail])
    }
    public static func controlSocketUnusableFix(_ folder: String) -> String {
      L10n.format(
        "check that {folder} exists, belongs to you and can be written to, and that no other program uses a socket in it, then start multi-scale again",
        ["folder": folder])
    }
    public static let agentQuitting = L10n.text("the multi-scale agent is quitting")
    /// `multi-scale restore` found a record it could not read, the run moved
    /// it aside, and the run left no result.
    public static let journalSetAsideNoResult = L10n.text(
      "the record of moved windows could not be read and was moved aside; the restore did not say what it brought back")
    public static let journalSetAsideNoResultLeft = L10n.text(
      "unknown; windows on the tool's displays were brought back as far as the restore got")
    /// Windows without a record that could not be brought off the tool's displays.
    public static func windowsLeftOnDisplays(_ count: Int) -> String {
      count == 1
        ? L10n.text("a window is still on one of multi-scale's displays, and could not be moved")
        : L10n.format("{count} windows are still on multi-scale's displays, and could not be moved", ["count": count])
    }
    /// Nothing is left on the displays, and the keeper did not confirm that they went.
    public static let displaysNotConfirmedGone = L10n.text(
      "multi-scale's displays are empty, and the keeper did not confirm that it removed them")
    public static let displaysNotConfirmedGoneLeft = L10n.text("every window is on the screen; the empty displays may still be there")
    public static let displaysNotConfirmedGoneFix = L10n.text("run `multi-scale restore` once more: it removes displays that are still there")
    public static let windowsLeftOnDisplaysLeft = L10n.text(
      "the displays are kept, so the windows stay where a later restore finds them; their record is gone, so they may keep their zoomed size")
    public static let windowsLeftOnDisplaysFix = L10n.text(
      "bring the app forward so that its desktop shows, or wait until it answers again, then run `multi-scale restore` once more; "
        + "resize a window that came back too small by hand")
    /// The restore is still running after the time a request may take.
    public static let restoreDidNotFinish = L10n.text("the restore did not finish within 60 seconds")
    public static let restoreDidNotFinishLeft = L10n.text("unknown; the restore is still running")
    public static let restoreDidNotFinishFix = L10n.text("run `multi-scale status` to see which windows are still away")
    /// A zoom is still running after the time a request may take.
    public static let zoomDidNotFinishLeft = L10n.text("unknown; the step may still finish")
    public static let zoomDidNotFinishFix = L10n.text(
      "run `multi-scale status` to see where the app is; `multi-scale restore` puts every window back")
    /// More requests are waiting than the agent takes at once.
    public static let agentBusy = L10n.text("the multi-scale agent has too many requests waiting")
    /// A second `multi-scale quit` while the first is at work.
    public static let quitUnderWay = L10n.text("the multi-scale agent is already quitting, and putting its windows back")
    public static let quitUnderWayLeft = L10n.text("nothing; the first quit goes on")
    public static let quitUnderWayFix = L10n.text("wait for the first `multi-scale quit` to end; its answer says which windows are back")
    /// A window that came back with the smaller size of an earlier zoom and
    /// does not take its real size: the app is not zoomed from that size.
    public static func sizeStillOwed(_ app: AppIdentity, percent: Int) -> String {
      L10n.format(
        "zoom {app} to {percent}% stopped: a window still has the smaller size of an earlier zoom, and did not take its real size back",
        ["app": named(app), "percent": percent])
    }
    /// `multi-scale restore` ran for a keeper's displays alone, and the run left no result.
    public static let restoreLeftNoResult = L10n.text("the restore ended without saying what it did")
    public static let restoreLeftNoResultLeft = L10n.text(
      "unknown; a window without a record may still be on one of multi-scale's displays")
    /// Restore-only could not ask the keeper which displays it holds.
    public static let displaysNotLookedAt = L10n.text(
      "nobody could say what is on multi-scale's displays: the keeper or the window server did not answer")
    public static let displaysNotLookedAtLeft = L10n.text(
      "the displays are kept; a window without a record may still be on one of them")
    /// A damaged record that could not be moved aside: nothing is written over it.
    public static func journalInTheWay(_ path: String) -> String {
      L10n.format(
        "the damaged record of moved windows at {path} could not be moved aside, and nothing is written over it", ["path": path])
    }
    public static func journalInTheWayFix(_ path: String) -> String {
      L10n.format(
        "move {path} to another folder (it holds where windows belong that are away), then zoom again", ["path": path])
    }
    /// The fix when a restore finds that file still in the way.
    public static func journalInTheWayRestoreFix(_ path: String) -> String {
      L10n.format(
        "move {path} to another folder and run `multi-scale restore` again; resize a window that kept its zoomed size by hand",
        ["path": path])
    }
    /// A window that fits its level by size but did not move inside the usable area.
    public static func windowDidNotMoveIn(_ app: AppIdentity, percent: Int) -> String {
      L10n.format(
        "zoom {app} to {percent}% stopped: a window did not move to where all of it can be shown", ["app": named(app), "percent": percent])
    }
    /// - Parameter cause: What the system said about the write, when it said anything.
    public static func journalNotWritten(cause: String?) -> String {
      L10n.format(
        cause == nil ? "the record of moved windows could not be written" : "the record of moved windows could not be written: {cause}",
        ["cause": cause ?? ""])
    }
    public static let journalNotWrittenLeft = L10n.text(
      "your windows are where they should be; the record on disk is older, and is written again every two seconds")
    public static let journalNotWrittenFix = L10n.text(
      "free some disk space, or run `multi-scale doctor` to check the state folder; until then, quit multi-scale with its own Quit command")
    /// The same when the state folder is gone, with its volume: free space does not bring it back.
    public static let journalNotWrittenWhileFolderGoneFix = L10n.text(
      "connect the disk that holds the state folder again (`multi-scale doctor` shows where the folder is); "
        + "until then, quit multi-scale with its own Quit command")
    /// - Parameters:
    ///   - path: The journal file.
    ///   - cause: What the system said about the write, when it said anything.
    public static func journalNotWrittenAtQuit(path: String, cause: String?) -> String {
      L10n.format(
        cause == nil
          ? "the record of moved windows ({path}) could not be written before multi-scale quit"
          : "the record of moved windows ({path}) could not be written before multi-scale quit: {cause}",
        ["path": path, "cause": cause ?? ""])
    }
    /// Why nothing is written while a record that cannot be read is still
    /// where the new one would go.
    public static let journalInTheWayOfAWrite = L10n.text("a record that cannot be read is in its place, and is not written over")
    /// Why nothing is written while the state folder is gone with its volume.
    public static let journalFolderGone = L10n.text("its folder is not there")
    /// The same for restore-only mode, which ends right after its restore.
    public static func journalNotWrittenAfterRestore(path: String, cause: String?) -> String {
      L10n.format(
        cause == nil
          ? "the record of moved windows ({path}) could not be written after the restore"
          : "the record of moved windows ({path}) could not be written after the restore: {cause}",
        ["path": path, "cause": cause ?? ""])
    }
    public static let journalNotWrittenAfterRestoreLeft = L10n.text(
      "the windows on record are back; the record on disk still lists them as moved, so multi-scale puts them back once more when it starts")
    public static let journalNotWrittenAtQuitLeft = L10n.text(
      "the windows on record are back; the record on disk still lists them as moved, so they are put back once more "
        + "by multi-scale's helper now, or by multi-scale when it starts")
    public static let journalNotWrittenAtQuitFix = L10n.text(
      "make sure the disk has free space and the state folder can be written to (`multi-scale doctor` shows where it is), "
        + "then run `multi-scale restore`")
    /// The same when the state folder is gone, with its volume.
    public static let journalNotWrittenFolderGoneFix = L10n.text(
      "connect the disk that holds the state folder again (`multi-scale doctor` shows where the folder is), then run `multi-scale restore`")
    public static let zoomDidNotFinish = L10n.text("the zoom did not finish within 30 seconds")
    public static let agentDidNotAnswer = L10n.text("the multi-scale agent took the request and did not answer within 60 seconds")
    public static let agentDidNotAnswerFix = L10n.text(
      "run `multi-scale status` in a moment; if the agent stays silent, quit it from its menu bar item and run `multi-scale restore`")
  }
}
