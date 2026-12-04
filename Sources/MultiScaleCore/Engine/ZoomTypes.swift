import CoreGraphics
import Foundation

/// A running app, as the engine names it.
public struct AppIdentity: Hashable, Codable, Sendable {
  public let pid: Int32
  public let bundleID: String
  /// The name shown in the Dock. Used in messages.
  public let name: String

  public init(pid: Int32, bundleID: String, name: String) {
    self.pid = pid
    self.bundleID = bundleID
    self.name = name
  }
}

/// One window of an app, as Accessibility reports it on the current desktop.
public struct WindowInfo: Equatable, Sendable {
  /// The window-server number. Zero when it could not be read.
  public let id: WindowID
  public let pid: Int32
  public let title: String
  /// The frame in global display coordinates.
  public let frame: CGRect
  /// A normal, dialog or floating window: the kinds that are zoomed.
  public let isStandard: Bool
  public let isMinimized: Bool
  public let isFullScreen: Bool

  public init(
    id: WindowID, pid: Int32, title: String, frame: CGRect, isStandard: Bool = true, isMinimized: Bool = false,
    isFullScreen: Bool = false
  ) {
    self.id = id
    self.pid = pid
    self.title = title
    self.frame = frame
    self.isStandard = isStandard
    self.isMinimized = isMinimized
    self.isFullScreen = isFullScreen
  }

  /// Whether the engine moves this window when its app is zoomed. Not a
  /// window whose frame is not a finite number: nothing can be computed
  /// from it, and it must not go on record.
  public var isZoomable: Bool { id != 0 && isStandard && !isMinimized && !isFullScreen && frame.isFinite }

  /// Whether the engine may ask this window to take the real size it owes.
  /// A minimized window is not zoomed, but its app can still move and resize it.
  public var isCorrectable: Bool { id != 0 && isStandard && !isFullScreen && frame.isFinite }
}

/// A physical display (or any display that is not one of the tool's own).
public struct RealDisplay: Equatable, Sendable {
  public let id: UInt32
  /// An identifier that survives unplugging and replugging.
  public let uuid: String
  /// The whole display in global coordinates.
  public let bounds: CGRect
  /// The display without menu bar and Dock.
  public let usable: CGRect
  public let refreshRate: Double
  public let isMain: Bool

  public init(id: UInt32, uuid: String, bounds: CGRect, usable: CGRect, refreshRate: Double = 60, isMain: Bool = true) {
    self.id = id
    self.uuid = uuid
    self.bounds = bounds
    self.usable = usable
    self.refreshRate = refreshRate
    self.isMain = isMain
  }
}

/// What names a level: one real display at one applied percentage.
public struct LevelKey: Hashable, Codable, Sendable {
  public let realDisplayID: UInt32
  public let percent: Int

  public init(realDisplayID: UInt32, percent: Int) {
    self.realDisplayID = realDisplayID
    self.percent = percent
  }
}

/// A virtual display whose place macOS changed, measured again.
///
/// The real side of the level is unchanged: only the virtual display moved in
/// global display coordinates. The engine owns the decision of how the
/// measurement changes its records.
public struct LevelGeometryMeasurement: Equatable, Sendable {
  public let key: LevelKey
  public let virtualDisplayID: UInt32
  public let virtualBounds: CGRect
  public let virtualUsable: CGRect

  public init(key: LevelKey, virtualDisplayID: UInt32, virtualBounds: CGRect, virtualUsable: CGRect) {
    self.key = key
    self.virtualDisplayID = virtualDisplayID
    self.virtualBounds = virtualBounds
    self.virtualUsable = virtualUsable
  }
}

/// A level as the presenter and the pointer bridge see it.
public struct LevelSnapshot: Equatable, Sendable {
  public let key: LevelKey
  /// The display identifier of the level's virtual display.
  public let virtualDisplayID: UInt32
  public let geometry: LevelGeometry
  /// The apps zoomed at this level.
  public let pids: Set<Int32>
  /// The zoomed windows on this level.
  public let windows: [WindowID]

  public init(key: LevelKey, virtualDisplayID: UInt32, geometry: LevelGeometry, pids: Set<Int32>, windows: [WindowID]) {
    self.key = key
    self.virtualDisplayID = virtualDisplayID
    self.geometry = geometry
    self.pids = pids
    self.windows = windows
  }
}

/// One zoomed app as the interface shows it.
public struct AppZoomSnapshot: Equatable, Sendable {
  public let app: AppIdentity
  /// The step the user asked for. This is what is remembered.
  public let requestedStep: Int
  /// The percentage in effect. Lower than the step when the app cannot
  /// shrink that far.
  public let appliedPercent: Int

  public init(app: AppIdentity, requestedStep: Int, appliedPercent: Int) {
    self.app = app
    self.requestedStep = requestedStep
    self.appliedPercent = appliedPercent
  }
}

/// Everything readers need to know about the zoom state, as one immutable
/// value. The engine is the only writer; the presenter, the pointer bridge and
/// the interface get copies.
public struct ZoomSnapshot: Equatable, Sendable {
  /// Grows by one with every change.
  public var revision: UInt64
  public var levels: [LevelSnapshot]
  public var apps: [AppZoomSnapshot]
  /// On-screen frames of windows that are covered by a still while a
  /// transition runs. Clicks inside them are swallowed (decision R23).
  public var covered: [CGRect]
  /// Whether the journal holds windows that could not be restored yet.
  public var hasUnresolvedWindows: Bool
  /// Whether the journal lists a window that is away from its real frame or
  /// on its way there: zoomed, in the middle of a step, or not put back yet.
  /// The agent asks the keeper to watch it for as long as this holds, which
  /// begins before the first window of a step moves.
  public var hasWindowsAway: Bool
  /// Whether the engine needs its periodic check: an app is zoomed, a window
  /// waits to be restored, a launched app's windows are awaited, or the
  /// journal waits to be written.
  public var needsPeriodicCheck: Bool
  /// Processes whose windows the agent has to observe. Besides zoomed apps this
  /// includes a launched app whose returning windows are still being corrected:
  /// a background window there can make the last listing obsolete.
  public var pidsNeedingWindowObservation: Set<Int32>

  public init(
    revision: UInt64 = 0, levels: [LevelSnapshot] = [], apps: [AppZoomSnapshot] = [], covered: [CGRect] = [],
    hasUnresolvedWindows: Bool = false, hasWindowsAway: Bool = false, needsPeriodicCheck: Bool = false,
    pidsNeedingWindowObservation: Set<Int32> = []
  ) {
    self.revision = revision
    self.levels = levels
    self.apps = apps
    self.covered = covered
    self.hasUnresolvedWindows = hasUnresolvedWindows
    self.hasWindowsAway = hasWindowsAway
    self.needsPeriodicCheck = needsPeriodicCheck
    self.pidsNeedingWindowObservation = pidsNeedingWindowObservation
  }

  /// The level an app is zoomed at on a display, if any.
  public func level(for key: LevelKey) -> LevelSnapshot? {
    levels.first { $0.key == key }
  }

  /// The zoom of an app, or `nil` when it is at 100%.
  public func zoom(ofPID pid: Int32) -> AppZoomSnapshot? {
    apps.first { $0.app.pid == pid }
  }
}

/// Which app a command is about.
public enum AppTarget: Equatable, Codable, Sendable {
  case frontmost
  case pid(Int32)
  case bundleID(String)
  /// An app name, matched without regard to case.
  case name(String)
}

/// What a command does to an app's zoom.
public enum ZoomAction: Equatable, Codable, Sendable {
  case zoomIn
  case zoomOut
  case reset
  /// Sets a step. Unlike `zoomIn` and `zoomOut` this is safe to repeat.
  case percent(Int)
  /// Sets a percentage that is no step: how a fitted maximum is put back
  /// after "give it back", when the window has grown into its step since.
  /// Never parsed from what a user types — a request for a percentage that
  /// is no step stays refused there, because a user can mean nothing by it.
  case exactPercent(Int)
}

/// The result of a zoom command that succeeded.
public struct ZoomOutcome: Equatable, Codable, Sendable {
  public let app: AppIdentity
  /// The step that is now remembered for the app.
  public let requestedStep: Int
  /// The percentage in effect now.
  public let appliedPercent: Int
  /// The percentage before the command.
  public let previousPercent: Int
  /// Whether `appliedPercent` is the largest zoom the app's windows allow
  /// and lower than the step that was asked for.
  public let isFittedMaximum: Bool

  public init(app: AppIdentity, requestedStep: Int, appliedPercent: Int, previousPercent: Int, isFittedMaximum: Bool) {
    self.app = app
    self.requestedStep = requestedStep
    self.appliedPercent = appliedPercent
    self.previousPercent = previousPercent
    self.isFittedMaximum = isFittedMaximum
  }
}

/// What a restore did.
public struct RestoreReport: Equatable, Codable, Sendable {
  /// One window that is still not where it belongs.
  public struct Missing: Equatable, Codable, Sendable {
    public let appName: String
    public let bundleID: String
    /// Shown in the on-screen notice only. Never logged and never printed by
    /// `status` or `doctor`.
    public let title: String

    public init(appName: String, bundleID: String, title: String) {
      self.appName = appName
      self.bundleID = bundleID
      self.title = title
    }

    // The title is left out of every encoded form: a report travels over the
    // control socket and is printed by `restore --json`, and a window title
    // must never get that far. The on-screen notice reads the value in memory.
    private enum CodingKeys: String, CodingKey {
      case appName, bundleID
    }

    public init(from decoder: Decoder) throws {
      let values = try decoder.container(keyedBy: CodingKeys.self)
      appName = try values.decode(String.self, forKey: .appName)
      bundleID = try values.decode(String.self, forKey: .bundleID)
      title = ""
    }

    public func encode(to encoder: Encoder) throws {
      var values = encoder.container(keyedBy: CodingKeys.self)
      try values.encode(appName, forKey: .appName)
      try values.encode(bundleID, forKey: .bundleID)
    }
  }

  public var restored: Int
  public var missing: [Missing]
  /// Recovery evidence that would not decode, named as the store names it.
  /// While any exists, no count of restored windows can prove completeness:
  /// the only record of a window still away may be one of these files.
  /// Optional so a report from a build before this field still decodes.
  public var unreadableEvidence: [String]?
  /// Recovery evidence whose records disagreed about a window's original
  /// frame. The restore may have moved everything and still be wrong: the
  /// frame it chose was contested, and the losing witness is named here.
  public var conflictedEvidence: [String]?

  public init(restored: Int = 0, missing: [Missing] = [], unreadableEvidence: [String]? = nil, conflictedEvidence: [String]? = nil) {
    self.restored = restored
    self.missing = missing
    self.unreadableEvidence = unreadableEvidence
    self.conflictedEvidence = conflictedEvidence
  }

  /// Whether every window is back — unknown while evidence is unreadable.
  public var isComplete: Bool { missing.isEmpty && (unreadableEvidence ?? []).isEmpty }

  /// The total number of windows the restore dealt with.
  public var total: Int { restored + missing.count }
}

/// Why windows are being restored. Decides the wording of the notice.
public enum RestoreReason: String, Codable, Sendable {
  case userRequest
  case quit
  case afterCrash
  case displayChange
  case sessionChange
  case captureFailed
  case upgrade
}

/// Things that happen outside the engine and that it must react to.
public enum SystemEvent: Equatable, Sendable {
  /// A window of this app was created, closed, minimized or changed.
  case windowsChanged(pid: Int32)
  /// The periodic check that runs while anything is zoomed.
  case tick
  case appActivated(pid: Int32)
  case appLaunched(AppIdentity)
  case appTerminated(pid: Int32)
  /// The user switched to another desktop.
  case desktopChanged
  /// A real display was added, removed or changed. Sent at the first sign.
  case displaysChanging
  /// No display change for the settle time (500 ms). Zoom can be applied again.
  case displaysSettled
  /// Sleep, a locked screen, another user's session, logout.
  case sessionWillPause
  /// Wake or return, after the settle time.
  case sessionResumed
  /// The capture stream of a level stopped.
  case captureFailed(LevelKey)
}

/// What the engine wants shown after it reacted to an event.
public enum EngineNotice: Equatable, Sendable {
  /// Windows were restored. The interface decides whether to say so.
  case restored(RestoreReport, RestoreReason)
  /// Something failed while reacting.
  case failure(MSFailure)
  /// A window entered native full screen and its zoom was turned off.
  case fullScreenTurnedZoomOff(AppIdentity)
  /// A remembered zoom was applied again.
  case rezoomed(ZoomOutcome)
}
