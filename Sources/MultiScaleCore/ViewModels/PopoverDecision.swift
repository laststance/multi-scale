import Foundation

// The popover's decisions as a pure function, so unit tests reach them
// without a window server (issue #21). The app target gathers the inputs —
// permissions, the event tap's state, the frontmost app's full-screen answer
// and the menu reading — and adds icons and actions to what this returns.

/// What the popover needs to know about the app in front.
///
/// Everything here is a fact the interface reads from the system; nothing is
/// decided yet. `menuZoomKeys` is the menu scanner's answer for the plain
/// zoom keys, and `menuScanning` whether a reading is under way right now.
public struct FrontmostFacts: Equatable, Sendable {
  public var app: AppIdentity
  /// Whether the process is gone. A gone frontmost app gets no row.
  public var terminated: Bool
  /// Whether the app's front window is in native full screen.
  public var fullScreen: Bool
  /// The menu reading for the plain zoom keys of this app.
  public var menuZoomKeys: MenuReading.Result
  /// Whether the scanner is reading this app's menus right now.
  public var menuScanning: Bool

  public init(app: AppIdentity, terminated: Bool, fullScreen: Bool, menuZoomKeys: MenuReading.Result, menuScanning: Bool) {
    self.app = app
    self.terminated = terminated
    self.fullScreen = fullScreen
    self.menuZoomKeys = menuZoomKeys
    self.menuScanning = menuScanning
  }
}

/// Everything the popover's decisions depend on, in values.
public struct PopoverDecisionInputs: Equatable, Sendable {
  public var snapshot: ZoomSnapshot
  public var settings: Settings
  /// Whether Accessibility is granted right now.
  public var accessibilityTrusted: Bool
  /// Whether Screen Recording is granted right now.
  public var screenCaptureAllowed: Bool
  /// Whether the event tap is running: both permissions granted, and macOS
  /// still handing keys and clicks to the tool.
  public var tapRunning: Bool
  /// Whether the tap is enabled, so the restore key combination works.
  public var tapEnabled: Bool
  /// The app in front, or `nil` when there is none of interest (the tool
  /// itself, or a terminated app).
  public var frontmost: FrontmostFacts?

  public init(
    snapshot: ZoomSnapshot, settings: Settings, accessibilityTrusted: Bool, screenCaptureAllowed: Bool,
    tapRunning: Bool, tapEnabled: Bool, frontmost: FrontmostFacts?
  ) {
    self.snapshot = snapshot
    self.settings = settings
    self.accessibilityTrusted = accessibilityTrusted
    self.screenCaptureAllowed = screenCaptureAllowed
    self.tapRunning = tapRunning
    self.tapEnabled = tapEnabled
    self.frontmost = frontmost
  }
}

/// Why zoom is paused, in the order in which each stands in the way of the
/// next: without Accessibility there is no event tap, and with a tap that is
/// off every zoom is refused, whatever else is the matter.
public enum PopoverProblemKind: Equatable, Sendable {
  case accessibilityOff
  case screenRecordingOff
  case keysNotFollowed
  case windowsAway

  /// Whether zoom cannot work until the problem is fixed.
  public var pausesZoom: Bool { self != .windowsAway }
}

/// The decided first row: the frontmost app and what the zoom keys do in it.
public struct FrontmostRowDecision: Equatable, Sendable {
  public var bundleID: String
  public var pid: Int32
  public var name: String
  public var percent: Int
  /// The second line. Empty while zoom is paused: no key zooms then, and the
  /// popover's first line says why.
  public var detail: String
  /// "Take ⌘ + here" or "Give ⌘ + back", or `nil` when the key owner cannot
  /// be changed (in full screen, or while zoom is paused).
  public var ownerActionIsTake: Bool?
  public var canZoomIn: Bool
  public var canZoomOut: Bool
  /// Why plus is disabled. `nil` when it is enabled.
  public var zoomInHelp: String?
  /// Whether the app is zoomed, so its row offers "Reset".
  public var canReset: Bool
  /// What VoiceOver says for the owner switch.
  public var ownerActionLabel: String?
}

/// One decided row of "Zoomed apps".
public struct ZoomedAppRowDecision: Equatable, Sendable {
  public var bundleID: String
  public var pid: Int32
  public var name: String
  public var percent: Int
  public var canZoomIn: Bool
  public var canZoomOut: Bool
  public var zoomInHelp: String?
}

/// Everything the popover shows, decided.
public struct PopoverDecision: Equatable, Sendable {
  public var problem: PopoverProblemKind?
  public var frontmost: FrontmostRowDecision?
  public var zoomedApps: [ZoomedAppRowDecision]
  /// The key the empty state names: the plain one while the tool takes it in
  /// the frontmost app, the always-mine one otherwise.
  public var startKey: String
  /// Whether the restore key works, for the footer's line.
  public var restoreKeyWorks: Bool

  /// Whether plain Command-plus is the tool's in an app right now, from the
  /// owner's choice and the menu reading.
  public static func toolTakesKeys(keyOwner: KeyOwner, menuZoomKeys: MenuReading.Result) -> Bool {
    switch keyOwner {
    case .tool: return true
    case .app: return false
    case .automatic: return menuZoomKeys == .free
    }
  }

  /// Decides everything the popover shows from the gathered facts.
  public static func make(_ inputs: PopoverDecisionInputs) -> PopoverDecision {
    let snapshot = inputs.snapshot
    let problem: PopoverProblemKind?
    if !inputs.accessibilityTrusted {
      problem = .accessibilityOff
    } else if !inputs.screenCaptureAllowed {
      problem = .screenRecordingOff
    } else if !inputs.tapRunning {
      problem = .keysNotFollowed
    } else {
      problem = snapshot.hasUnresolvedWindows ? .windowsAway : nil
    }
    // While a permission is missing no zoom can start, so no stepper offers one.
    let paused = problem?.pausesZoom == true
    var frontmost: FrontmostRowDecision?
    var startKey = Strings.Keys.zoomIn
    if let facts = inputs.frontmost, !facts.terminated {
      let app = facts.app
      let zoom = snapshot.zoom(ofPID: app.pid)
      let percent = zoom?.appliedPercent ?? ZoomSteps.base
      let owner = inputs.settings.apps[app.bundleID]?.keyOwner ?? .automatic
      let takes = toolTakesKeys(keyOwner: owner, menuZoomKeys: facts.menuZoomKeys)
      // "Reading the menus" is said only while they are being read.
      let reading = owner == .automatic && facts.menuZoomKeys == .unknown && facts.menuScanning
      // At a fitted maximum the button stays: what the app allows can have
      // changed since, and the engine tries the step again.
      let atLargest = percent >= ZoomSteps.maximum
      if !takes { startKey = Strings.Keys.alwaysZoomIn }
      let detail: String
      if paused {
        detail = ""
      } else if facts.fullScreen {
        detail = Strings.Popover.appInFullScreen(app.name)
      } else if takes {
        detail = Strings.Popover.toolTakesKey(app.name)
      } else {
        detail = reading ? Strings.Popover.menusNotReadYet(app.name) : Strings.Popover.appKeepsKey(app.name)
      }
      frontmost = FrontmostRowDecision(
        bundleID: app.bundleID, pid: app.pid, name: app.name, percent: percent, detail: detail,
        ownerActionIsTake: facts.fullScreen || paused ? nil : !takes,
        canZoomIn: !atLargest && !facts.fullScreen && !paused, canZoomOut: percent > ZoomSteps.base && !paused,
        zoomInHelp: facts.fullScreen ? Strings.HUD.fullScreen(app.name) : (atLargest ? Strings.Popover.largestTooltip(app.name) : nil),
        canReset: zoom != nil,
        ownerActionLabel: takes ? Strings.Popover.giveKeyBackLabel(app.name) : Strings.Popover.takeKeyLabel(app.name))
    }
    // The app in front has its row above; the list holds the others.
    let rows = snapshot.apps.filter { $0.app.pid != frontmost?.pid }.map { zoom in
      let atLargest = zoom.appliedPercent >= ZoomSteps.maximum
      return ZoomedAppRowDecision(
        bundleID: zoom.app.bundleID, pid: zoom.app.pid, name: zoom.app.name,
        percent: zoom.appliedPercent, canZoomIn: !atLargest && !paused, canZoomOut: !paused,
        zoomInHelp: atLargest ? Strings.Popover.largestTooltip(zoom.app.name) : nil)
    }
    // The restore key is named only when pressing it would do something:
    // the tap takes it, and there is a zoomed app or a missing window.
    let restoreKeyWorks = inputs.tapEnabled && (!snapshot.apps.isEmpty || snapshot.hasUnresolvedWindows)
    return PopoverDecision(
      problem: problem, frontmost: frontmost, zoomedApps: rows, startKey: startKey, restoreKeyWorks: restoreKeyWorks)
  }
}
