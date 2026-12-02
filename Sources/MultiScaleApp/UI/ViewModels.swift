import AppKit
import MultiScaleCore
import UniformTypeIdentifiers

// The plain values the interface views draw, and the closures they call.
//
// The views know nothing of the engine or the runtime: the runtime builds
// these values from its snapshot and hands them in, and the gallery builds
// them from fixed sample data. Every `…Actions` struct has no-op defaults so a
// view can be drawn without handlers.

/// Names one running app that a control acts on.
///
/// Rows carry it so an action closure knows its target without the view
/// looking anything up. The bundle id is stable across launches; the process
/// id tells two copies of the same app apart.
struct AppRef: Hashable {
  /// The app's bundle id.
  var id: String
  /// The process id of the running app.
  var pid: Int32
}

// MARK: HUD

/// What the HUD shows after a zoom key: the app, its scale, and at most one
/// extra line.
///
/// Built by the runtime for every HUD it presents and by the gallery for each
/// HUD state. ``HUDView`` draws it.
struct HUDModel: Equatable {
  /// What the HUD shows under or beside the percentage.
  enum Kind: Equatable {
    /// The usual HUD: the percentage and the five step dots of ``ZoomSteps``.
    case steps
    /// The app stopped at a fitted percentage between two steps:
    /// "148% · largest for this window" in place of the dots.
    case fittedMaximum
    /// One 11 pt line in place of the dots: at its largest zoom, full screen,
    /// not available, capture ended, not responding, the self-zoom hint, or
    /// too many zoom sizes. The text comes from `Strings.HUD`.
    case line(String)
    /// The first time the tool takes ⌘ + in an app: the step dots, then a
    /// second row "⌘ + now zooms <app>" with a "Give it back" button.
    case takeover
  }

  var appName: String
  /// The app's icon. `nil` draws the generic application icon.
  var icon: NSImage?
  /// The applied percentage. `nil` hides the number, for lines where no zoom
  /// happened (not available, capture ended, not responding).
  var percent: Int?
  var kind: Kind
}

/// The actions of the HUD. Only the takeover variant has one.
struct HUDActions {
  /// "Give it back": the app keeps ⌘ + from now on.
  var giveBack: () -> Void = {}
}

// MARK: Popover

/// Why zoom is paused, shown at the top of the popover with a "Fix…" button.
enum PopoverProblem: Equatable {
  case screenRecordingOff
  case accessibilityOff
  /// Both permissions are granted, and macOS still does not hand the keys
  /// and the pointer to the tool: the event tap is off, and every zoom is
  /// refused with MS1003. The button restarts the tool, the first step of
  /// that failure's fix.
  case keysNotFollowed
  /// A window could not be put back yet. Zoom works; the window needs a restore.
  case windowsAway

  /// Whether zoom cannot work until the problem is fixed.
  var pausesZoom: Bool { self != .windowsAway }

  /// The label of the button that fixes it.
  var actionTitle: String {
    switch self {
    case .screenRecordingOff, .accessibilityOff: return Strings.Popover.fix
    case .keysNotFollowed: return Strings.Popover.restart
    case .windowsAway: return Strings.Popover.restoreNow
    }
  }

  /// What VoiceOver says for that button: the action with its target.
  var actionLabel: String {
    switch self {
    case .screenRecordingOff: return Strings.Popover.fixLabel(Strings.Setup.screenRecordingName)
    case .accessibilityOff: return Strings.Popover.fixLabel(Strings.Setup.accessibilityName)
    case .keysNotFollowed: return Strings.Popover.restartLabel
    case .windowsAway: return Strings.Popover.restoreAllWindows
    }
  }

  /// The sentence the popover leads with.
  var message: String {
    switch self {
    case .screenRecordingOff: return Strings.Popover.screenRecordingOff
    case .accessibilityOff: return Strings.Popover.accessibilityOff
    case .keysNotFollowed: return Strings.Popover.keysNotFollowed
    case .windowsAway: return Strings.Popover.windowsAway
    }
  }

  /// What the popover says, with nothing zoomed, in place of how to start:
  /// what has to happen before the keys do anything again.
  var pausedHint: String {
    self == .keysNotFollowed ? Strings.Popover.pausedUntilRestart : Strings.Popover.pausedHint
  }
}

/// The popover's first row: the frontmost app and what the zoom keys do in it.
struct FrontmostRow: Equatable {
  var target: AppRef
  var name: String
  var icon: NSImage?
  var percent: Int
  /// The second line, from `Strings.Popover`, for example
  /// "Safari keeps ⌘ +. ⌃ ⌘ + zooms it.". Empty while a permission is
  /// missing: no key zooms then, and the popover's first line says why.
  var detail: String
  /// "Take ⌘ + here" or "Give ⌘ + back", or `nil` when the key owner cannot
  /// be changed (for example in full screen).
  var ownerActionTitle: String?
  var canZoomIn: Bool
  var canZoomOut: Bool
  /// Why plus is disabled, shown as its tooltip. `nil` when it is enabled.
  var zoomInHelp: String?
  /// Whether the app is zoomed, so that its row offers "Reset". A zoomed app
  /// in front has this one row; it is not listed a second time below.
  var canReset = false
  /// What VoiceOver says for the owner switch: the action with the app's name.
  var ownerActionLabel: String?
}

/// One row of "Zoomed apps".
struct ZoomedAppRow: Equatable, Identifiable {
  var target: AppRef
  var name: String
  var icon: NSImage?
  var percent: Int
  var canZoomIn: Bool
  var canZoomOut: Bool
  /// Why plus is disabled, shown as its tooltip. `nil` when it is enabled.
  var zoomInHelp: String?

  /// The row's identity in lists: the bundle id with the process id, so two
  /// copies of one app stay apart.
  var id: AppRef { target }
}

/// Everything the menu bar popover shows.
///
/// Built by the runtime each time the popover opens or its snapshot changes,
/// and by the gallery for each popover state. ``PopoverView`` draws it.
struct PopoverModel: Equatable {
  /// A missing permission, or a window that is still away. When set, it leads the popover.
  var problem: PopoverProblem?
  /// The frontmost app, or `nil` when no app is in front.
  var frontmost: FrontmostRow?
  /// The running apps that are zoomed, without the app in front: that one
  /// has its own row above.
  var zoomedApps: [ZoomedAppRow]
  /// The key named in the empty state's "Click an app and press …":
  /// ⌘ +, or ⌃ ⌘ + when the frontmost app keeps ⌘ +.
  var startKey: String = Strings.Keys.zoomIn
  /// Whether ⌃ ⌥ ⌘ 0 restores every window right now. The keys come through
  /// the event tap, which does not exist without Accessibility: the footer
  /// names the shortcut only while it works.
  var restoreKeyWorks = true

  /// Whether the popover shows its empty state: no other app is zoomed, and
  /// the app in front is not either.
  var nothingZoomed: Bool { zoomedApps.isEmpty && frontmost?.canReset != true }
}

/// The actions of the popover.
struct PopoverActions {
  var zoomIn: (AppRef) -> Void = { _ in }
  var zoomOut: (AppRef) -> Void = { _ in }
  var reset: (AppRef) -> Void = { _ in }
  /// The frontmost row's "Take ⌘ + here" / "Give ⌘ + back".
  var toggleKeyOwner: (AppRef) -> Void = { _ in }
  var restoreAll: () -> Void = {}
  var openSettings: () -> Void = {}
  var quit: () -> Void = {}
  /// "Fix…": open the System Settings pane of the missing permission.
  var fix: (PopoverProblem) -> Void = { _ in }
}

// MARK: Setup window and demo

/// One of the two permissions the setup window asks for.
enum Permission: Equatable, CaseIterable {
  case accessibility
  case screenRecording

  /// The permission's name as System Settings shows it.
  var name: String {
    switch self {
    case .accessibility: return Strings.Setup.accessibilityName
    case .screenRecording: return Strings.Setup.screenRecordingName
    }
  }

  /// Why the tool needs it.
  var reason: String {
    switch self {
    case .accessibility: return Strings.Setup.accessibilityReason
    case .screenRecording: return Strings.Setup.screenRecordingReason
    }
  }
}

/// The state of one permission row in the setup window.
enum PermissionState: Equatable {
  /// A button "Open System Settings".
  case notGranted
  /// After the click: a spinner and "Waiting for macOS…".
  case waiting
  /// A green check and "Granted".
  case granted
  /// Screen Recording only: granted, but the tool must restart to use it.
  case restartNeeded
  /// Still waiting after 20 s: the reset path (MS1003) with the command to copy.
  case stillWaiting(command: String)

  /// Whether the permission counts toward "1 of 2 granted".
  var isGranted: Bool {
    switch self {
    case .granted, .restartNeeded: return true
    case .notGranted, .waiting, .stillWaiting: return false
    }
  }
}

/// The three moments of the demo.
enum DemoState: Equatable {
  /// "Press ⌘ +" with the body text.
  case before
  /// After the first zoom: "That's it." with the two rule lines and "Done".
  case after
  /// The zoom failed here: the error line with its code and the doctor hint.
  case failed(code: String)
  /// The zoom worked, but "Done" could not put the window back. The window
  /// stays open and says so; "Done" tries again.
  case notPutBack
}

/// Everything the setup window shows.
///
/// Built by the runtime while the window is open, once a second while it
/// waits for macOS, and by the gallery for each state. ``SetupView`` draws it.
struct SetupModel: Equatable {
  /// What the window shows.
  enum Phase: Equatable {
    case permissions
    case demo(DemoState)
    /// Both permissions granted, but the event tap is off: the key cannot
    /// reach the tool, so the demo must not ask for it (issue #33).
    case tapOff
  }

  var accessibility: PermissionState
  var screenRecording: PermissionState
  var phase: Phase = .permissions

  /// The state of one permission.
  func state(of permission: Permission) -> PermissionState {
    permission == .accessibility ? accessibility : screenRecording
  }

  /// How many permissions are granted, for the footer.
  var grantedCount: Int { [accessibility, screenRecording].filter(\.isGranted).count }
}

/// The actions of the setup window.
struct SetupActions {
  /// "Open System Settings": open the exact pane of the permission.
  var openSystemSettings: (Permission) -> Void = { _ in }
  /// "Restart multi-scale".
  var restart: () -> Void = {}
  /// "Copy": put the reset command on the pasteboard.
  var copyCommand: (String) -> Void = { _ in }
  /// "Done": close the window and reset its zoom.
  var done: () -> Void = {}
}

// MARK: Settings

/// One row of the Settings apps table: an app with a remembered zoom or a key
/// override.
struct SettingsAppRow: Equatable, Identifiable {
  var bundleID: String
  var name: String
  var icon: NSImage?
  var percent: Int
  var keyOwner: KeyOwner

  var id: String { bundleID }
}

/// Everything the Settings window shows.
///
/// Built by the runtime from the saved settings and by the gallery.
/// ``SettingsView`` draws it.
struct SettingsModel: Equatable {
  var launchAtLogin: Bool
  /// Whether the switch can work: only an installed app can be a login item,
  /// a development build cannot.
  var launchAtLoginAvailable = true
  /// Whether macOS holds the login item back until the user allows it in
  /// System Settings. The switch reads off then, and says why.
  var launchAtLoginNeedsApproval = false
  var showHUD: Bool
  var showHint: Bool
  var keepPointerSpeed: Bool
  /// Empty shows "No apps yet. Zoom an app and it appears here."
  var apps: [SettingsAppRow]
  /// The version shown under About, for example "0.1.0".
  var version: String
}

/// The actions of the Settings window.
struct SettingsActions {
  var setLaunchAtLogin: (Bool) -> Void = { _ in }
  var setShowHUD: (Bool) -> Void = { _ in }
  var setShowHint: (Bool) -> Void = { _ in }
  var setKeepPointerSpeed: (Bool) -> Void = { _ in }
  /// A new choice in the "⌘ + belongs to" column, by bundle id.
  var setKeyOwner: (String, KeyOwner) -> Void = { _, _ in }
  /// "Remove", by bundle id: forget the app's zoom and override.
  var removeApp: (String) -> Void = { _ in }
  /// "Show the demo": open the setup window at its demo.
  var showDemo: () -> Void = {}
  var openRepository: () -> Void = {}
  /// "Report a problem": copies the `doctor` report and opens the page for a new issue.
  var reportProblem: () -> Void = {}
}

// MARK: Shared drawing helpers

extension NSImage {
  /// The image to draw for an app: its own icon, or the generic application
  /// icon when it has none. Used by every view that shows an app's icon.
  static func appIcon(_ icon: NSImage?) -> NSImage {
    icon ?? NSWorkspace.shared.icon(for: .applicationBundle)
  }
}
