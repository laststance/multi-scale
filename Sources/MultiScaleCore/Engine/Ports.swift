import CoreGraphics
import Foundation

// The engine reaches the system only through these protocols. The app target
// implements them with Accessibility, the keeper and ScreenCaptureKit; the unit
// tests implement them with fakes. Every call is made on the engine's queue and
// may block for a bounded time.

/// Why a call to an app's windows failed.
public enum WindowPortError: Error, Equatable {
  /// The app did not answer within the time limit (1 second per call).
  case noAnswer
  /// The window no longer exists, and no part of the move is known to have reached it.
  case windowGone
  /// The window vanished after at least one part of its move reached it, so where it closed is uncertain.
  case windowGoneAfterMove
  /// Accessibility is not granted.
  case notPermitted
}

/// Running apps.
public protocol AppPort: AnyObject {
  /// The app in front, if it can be zoomed.
  func frontmostApp() -> AppIdentity?
  /// Every running app that can own windows.
  func runningApps() -> [AppIdentity]
}

/// The windows of other apps, through Accessibility.
public protocol WindowPort: AnyObject {
  /// The windows of an app that are on the current desktop.
  ///
  /// Accessibility does not report windows on other desktops; use
  /// ``exists(window:)`` to tell a closed window from one that is elsewhere.
  ///
  /// - Throws: ``WindowPortError``.
  func windows(of pid: Int32) throws -> [WindowInfo]

  /// Moves and resizes a window, then reads its frame back.
  ///
  /// - Returns: The frame the window actually took, which differs from the
  ///   request when the app enforces a minimum size.
  /// - Throws: ``WindowPortError``.
  func setFrame(_ frame: CGRect, window: WindowID, pid: Int32) throws -> CGRect

  /// Whether the window server still has this window, on any desktop.
  /// Hidden and minimized windows count: they still exist, and moving them
  /// without a record would strand them where nobody can see them.
  func exists(window: WindowID) -> Bool

  /// Takes a window out of native full screen.
  ///
  /// - Throws: ``WindowPortError``.
  func leaveFullScreen(window: WindowID, pid: Int32) throws

  /// Brings an app forward, which switches to the desktop that holds its
  /// windows. Used only to reach windows stranded on another desktop.
  func bringForward(pid: Int32)
}

/// Why a level's display could not be made.
public enum DisplayPortError: Error, Equatable {
  /// The private API is missing or refused, or the keeper could not be reached.
  case unavailable(String)
  /// A display cannot be made right now, for a reason the user can end:
  /// what stands in the way, and what to do about it. The fix of the
  /// failure is then this one, not "open an issue".
  case blocked(String, fix: String)
  /// Every corner a virtual display could hang from is taken.
  case noFreeCorner
}

/// Real displays, and the virtual display of each level.
public protocol DisplayPort: AnyObject {
  /// The displays that are not the tool's own.
  func realDisplays() -> [RealDisplay]

  /// Makes sure the virtual display of a level exists and measures it.
  ///
  /// The display itself is held by the keeper process, so it outlives a crash
  /// of the agent (decision R20).
  ///
  /// - Throws: ``DisplayPortError``.
  func createLevel(on display: RealDisplay, percent: Int) throws -> (virtualDisplayID: UInt32, geometry: LevelGeometry)

  /// Removes a level's display. The engine calls this only after every
  /// window has left the display.
  ///
  /// A journal record can outlive the display it names, and macOS can reuse
  /// its number. Implementations have to prove that the number is still this
  /// level's current keeper allocation before freeing or moving anything on it.
  ///
  /// - Returns: Whether the display is gone or the answer is somebody else's
  ///   problem — the engine forgets the record only then. `false` keeps the
  ///   record, so a later pass tries the removal again.
  func removeLevel(_ level: LevelRecord) -> Bool

  /// How many virtual displays a real display can carry at once: one per
  /// corner that is free and has no hot-corner action. One of them is always
  /// kept spare, because moving an app from one level to another needs both
  /// displays for a moment.
  func levelCapacity(on display: RealDisplay) -> Int

  /// Moves windows of other apps that still sit on a level's display to the
  /// matching place on the real display.
  ///
  /// - Returns: How many windows were moved back and how many are still on
  ///   it, or `nil` when nobody can say. The caller keeps the display in the
  ///   last two cases: removing it would strand a window where nobody can see it.
  func evacuateForeignWindows(from level: LevelRecord) -> (moved: Int, left: Int)?
}

/// A window to cover with a still before it moves.
public struct CoverRequest: Equatable, Sendable {
  public let window: WindowID
  /// Where the window is on screen now.
  public let onScreenFrame: CGRect
  /// Where the step means to show it, when a zoom can say so already.
  /// The still may start moving there before the live picture is ready.
  public let targetFrame: CGRect?

  public init(window: WindowID, onScreenFrame: CGRect, targetFrame: CGRect? = nil) {
    self.window = window
    self.onScreenFrame = onScreenFrame
    self.targetFrame = targetFrame
  }
}

/// Why the picture could not be shown.
public enum PresentationError: Error, Equatable {
  /// No still could be taken within the limit, or no live frame arrived.
  case captureFailed(String)
}

/// The picture: stills during a transition, and the live capture of a level.
public protocol PresentationPort: AnyObject {
  /// Shows a still of each window exactly where it is, and returns once the
  /// stills are on screen. No window moves before this returns (decision R23).
  ///
  /// - Throws: ``PresentationError`` when no still exists after 1 second.
  func cover(_ windows: [CoverRequest]) throws

  /// Removes the stills after a step that was refused or failed. The windows
  /// are where they were when the stills went up.
  func uncover()

  /// Lets the stills settle onto their windows after a reset: each window is
  /// back at its real frame, at 100%, under its still.
  func settle()

  /// Starts a level's capture ahead of its presentation. The level's windows
  /// are already known, so the capture's filter can be the one presentation uses.
  /// Implementations may return at once and finish the start in the background.
  func prepare(level: LevelSnapshot)

  /// Starts or updates the live picture of a level and, once the first live
  /// frame at the new size is on screen, replaces the stills with it.
  ///
  /// - Parameters:
  ///   - level: The level as committed.
  ///   - revealing: The windows whose stills are to be replaced.
  /// - Throws: ``PresentationError`` when no live frame arrives within 1 second.
  func present(level: LevelSnapshot, revealing: [WindowID]) throws

  /// Stops the picture of a level that is going away.
  func dismiss(level: LevelKey)
}

/// The pointer bridge, as far as the engine needs it.
public protocol PointerPort: AnyObject {
  /// Whether the keys and the pointer reach the tool: the event tap exists,
  /// and macOS delivers events to it.
  ///
  /// Without it nobody could click on a zoomed window, no zoom key would
  /// bring the window back, and the keeper would end the agent ten seconds
  /// later for want of a heartbeat. So no zoom starts without it
  /// (``ZoomEngine/permissionFailure()``). A restore never asks.
  var isRunning: Bool { get }

  /// Makes the pointer leave a level before its display is removed. Waits for
  /// a held mouse button, for at most 5 seconds (decision R27).
  func leave(level: LevelKey)
}

/// The two permissions.
public protocol PermissionPort: AnyObject {
  func accessibilityGranted() -> Bool
  func screenRecordingGranted() -> Bool
}

/// The time, so that tests can move it.
public protocol EngineClock: AnyObject {
  var now: Date { get }
}

/// The wall clock.
public final class SystemClock: EngineClock {
  public init() {}
  public var now: Date { Date() }
}

/// Everything the engine needs from outside, in one value.
public struct EnginePorts {
  public var apps: AppPort
  public var windows: WindowPort
  public var displays: DisplayPort
  public var presentation: PresentationPort
  public var pointer: PointerPort
  public var permissions: PermissionPort
  public var journal: JournalStore
  public var settings: SettingsStore
  public var clock: EngineClock

  public init(
    apps: AppPort, windows: WindowPort, displays: DisplayPort, presentation: PresentationPort, pointer: PointerPort,
    permissions: PermissionPort, journal: JournalStore, settings: SettingsStore, clock: EngineClock = SystemClock()
  ) {
    self.apps = apps
    self.windows = windows
    self.displays = displays
    self.presentation = presentation
    self.pointer = pointer
    self.permissions = permissions
    self.journal = journal
    self.settings = settings
    self.clock = clock
  }
}
