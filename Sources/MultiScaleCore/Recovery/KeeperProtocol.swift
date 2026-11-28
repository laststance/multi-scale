import CoreGraphics
import Foundation

// The keeper is a second, tiny executable. It creates and holds every virtual
// display, so the displays outlive a crash of the agent. A measurement showed
// why: when a display goes away, macOS puts its windows on the first desktop
// and Accessibility can no longer reach them (decision R20). The keeper is
// also the guardian: it watches the agent's heartbeat and starts restore-only
// mode when the agent ends without saying goodbye.

/// What a virtual display should look like.
public struct DisplaySpec: Codable, Equatable, Sendable {
  /// Size in points. The display is HiDPI, so its pixels are twice that.
  public var width: Int
  public var height: Int
  public var refreshRate: Double
  /// Where to place it, in global display coordinates.
  public var originX: Double
  public var originY: Double
  /// macOS remembers a display's arrangement by its serial number.
  public var serial: UInt32
  public var name: String

  public init(width: Int, height: Int, refreshRate: Double, originX: Double, originY: Double, serial: UInt32, name: String) {
    self.width = width
    self.height = height
    self.refreshRate = refreshRate
    self.originX = originX
    self.originY = originY
    self.serial = serial
    self.name = name
  }
}

/// A display the keeper holds.
public struct HeldDisplay: Codable, Equatable, Sendable {
  public var id: UInt32
  public var serial: UInt32
  public var width: Int
  public var height: Int

  public init(id: UInt32, serial: UInt32, width: Int, height: Int) {
    self.id = id
    self.serial = serial
    self.width = width
    self.height = height
  }
}

/// Who is talking to the keeper.
public enum KeeperRole: String, Codable, Sendable {
  /// The agent. Its connection carries the heartbeat, and its end matters.
  case agent
  /// Restore-only mode, or a tool: it may list and remove displays.
  case restore
}

/// How to start restore-only mode after the agent ended uncleanly.
public struct RestoreLaunch: Codable, Equatable, Sendable {
  /// The tool's executable.
  public var executablePath: String
  /// The app bundle, when the tool runs from one. It is then started through
  /// Launch Services, so that it is authorized as the app itself.
  public var bundlePath: String?
  /// The state folder, passed on so that a test setup stays self-contained.
  public var stateDirectory: String?

  public init(executablePath: String, bundlePath: String?, stateDirectory: String?) {
    self.executablePath = executablePath
    self.bundlePath = bundlePath
    self.stateDirectory = stateDirectory
  }
}

/// A message to the keeper. One JSON document per line.
public enum KeeperRequest: Codable, Equatable, Sendable {
  case hello(role: KeeperRole, pid: Int32, restore: RestoreLaunch?)
  case createDisplay(DisplaySpec)
  /// Changes a display's size in place, after its menu bar was measured.
  case resizeDisplay(id: UInt32, width: Int, height: Int, refreshRate: Double)
  case removeDisplay(id: UInt32)
  case removeAllDisplays
  case listDisplays
  /// From now on a heartbeat is expected every second.
  case arm
  case heartbeat
  case disarm
  /// The agent is ending cleanly. Its connection may close without a restore.
  case goodbye
}

/// The keeper's answer.
public enum KeeperReply: Codable, Equatable, Sendable {
  case ok
  case display(id: UInt32)
  case displays([HeldDisplay])
  case failed(String)
}

/// The keeper's view of the agent's heartbeat.
///
/// While armed, the agent sends a byte every second. Ten seconds of silence
/// mean the agent hangs; the keeper then kills it, which turns a hang into
/// the crash that is already handled (decision R7).
public struct Watchdog: Equatable, Sendable {
  /// How long the agent may be silent while armed.
  public static let silenceLimit: TimeInterval = 10

  public private(set) var armed = false
  private var lastBeat: TimeInterval = 0

  public init() {}

  public mutating func arm(at now: TimeInterval) {
    armed = true
    lastBeat = now
  }

  public mutating func beat(at now: TimeInterval) {
    lastBeat = now
  }

  public mutating func disarm() {
    armed = false
  }

  /// Whether the agent has been silent for too long.
  public func isOverdue(at now: TimeInterval) -> Bool {
    armed && now - lastBeat >= Self.silenceLimit
  }
}

/// The agent's side of the heartbeat: when a beat may be sent.
///
/// A beat says "a restore is possible right now". So it needs the main
/// thread, the engine queue and the event tap, not just one of them
/// (decision R26).
public enum HeartbeatRule {
  /// How recently each thread must have answered.
  public static let answerLimit: TimeInterval = 5

  /// - Parameters:
  ///   - now: The current time.
  ///   - mainAnsweredAt: When the main thread last answered a ping.
  ///   - engineAnsweredAt: When the engine queue last answered a ping.
  ///   - tapEnabled: Whether the event tap is enabled.
  /// - Returns: Whether to send a beat.
  public static func shouldBeat(now: TimeInterval, mainAnsweredAt: TimeInterval, engineAnsweredAt: TimeInterval, tapEnabled: Bool) -> Bool {
    tapEnabled && now - mainAnsweredAt <= answerLimit && now - engineAnsweredAt <= answerLimit
  }
}

/// What the keeper does when the agent's connection ends.
public enum KeeperPolicy {
  /// - Parameters:
  ///   - saidGoodbye: Whether the agent announced a clean end.
  ///   - heldDisplays: How many displays the keeper holds.
  /// - Returns: Whether to start restore-only mode. Displays that are still
  ///   held mean windows may still be on them.
  public static func shouldStartRestore(saidGoodbye: Bool, heldDisplays: Int) -> Bool {
    !saidGoodbye && heldDisplays > 0
  }
}

/// The four corners a virtual display can hang from.
public enum ScreenCorner: String, CaseIterable, Codable, Sendable {
  case bottomRight, bottomLeft, topRight, topLeft
}

/// Which corners of the screen have a hot-corner action.
public struct HotCorners: Equatable, Sendable {
  public var topLeft: Bool
  public var topRight: Bool
  public var bottomLeft: Bool
  public var bottomRight: Bool

  public init(topLeft: Bool = false, topRight: Bool = false, bottomLeft: Bool = false, bottomRight: Bool = false) {
    self.topLeft = topLeft
    self.topRight = topRight
    self.bottomLeft = bottomLeft
    self.bottomRight = bottomRight
  }

  func isHot(_ corner: ScreenCorner) -> Bool {
    switch corner {
    case .bottomRight: return bottomRight
    case .bottomLeft: return bottomLeft
    case .topRight: return topRight
    case .topLeft: return topLeft
    }
  }
}

/// Where a virtual display is put.
///
/// It touches the real display at one corner only, so the pointer cannot
/// wander onto it. Which corner matters: if a display ever goes away with the
/// pointer on it, macOS drops the pointer on that corner. So the first corner
/// without a hot-corner action is used (decision R21).
public enum DisplayPlacement {
  /// The corner to hang virtual displays from.
  ///
  /// - Returns: The first of bottom-right, bottom-left, top-right, top-left
  ///   that has no hot-corner action; bottom-right when all four have one.
  public static func corner(avoiding hot: HotCorners) -> ScreenCorner {
    ScreenCorner.allCases.first { !hot.isHot($0) } ?? .bottomRight
  }

  /// The origin for a new virtual display.
  ///
  /// Displays form a diagonal chain from the chosen corner: each touches the
  /// previous one at a corner only.
  ///
  /// - Parameters:
  ///   - size: The new display's size in points.
  ///   - corner: The corner to hang from.
  ///   - realDisplays: The bounds of the real displays.
  ///   - heldVirtual: The bounds of virtual displays that already exist.
  public static func origin(for size: CGSize, corner: ScreenCorner, realDisplays: [CGRect], heldVirtual: [CGRect]) -> CGPoint {
    guard !realDisplays.isEmpty else { return .zero }
    let right = corner == .bottomRight || corner == .topRight
    let bottom = corner == .bottomRight || corner == .bottomLeft
    // The real display that sticks out furthest on that side; nothing real lies beyond its corner.
    let anchorDisplay = realDisplays.max { a, b in
      let (ax, bx) = right ? (a.maxX, b.maxX) : (-a.minX, -b.minX)
      if ax != bx { return ax < bx }
      return bottom ? a.maxY < b.maxY : a.minY > b.minY
    }!
    let chain = [anchorDisplay] + heldVirtual
    let x = right ? chain.map(\.maxX).max()! : chain.map(\.minX).min()! - size.width
    let y = bottom ? chain.map(\.maxY).max()! : chain.map(\.minY).min()! - size.height
    return CGPoint(x: x, y: y)
  }
}
