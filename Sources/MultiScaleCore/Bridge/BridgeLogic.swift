import CoreGraphics
import Foundation

/// A level as the pointer bridge sees it.
public struct BridgeLevel: Equatable, Sendable {
  public let key: LevelKey
  public let geometry: LevelGeometry
  /// Frames, on the virtual display, of every window the picture shows:
  /// the zoomed windows and their menus, popovers, sheets and tooltips, and
  /// input-method windows (decision R3).
  public var contentFrames: [CGRect]

  public init(key: LevelKey, geometry: LevelGeometry, contentFrames: [CGRect]) {
    self.key = key
    self.geometry = geometry
    self.contentFrames = contentFrames
  }
}

/// What the bridge knows without asking anyone. Prepared ahead of time and
/// replaced as a whole; the bridge never waits for it.
public struct BridgeWorld: Equatable, Sendable {
  /// The levels, front to back in the stacking order of their overlays.
  public var levels: [BridgeLevel]
  /// On-screen frames of windows covered by a still. Clicks there are swallowed.
  public var covered: [CGRect]
  /// Whether pointer movement inside a level is divided by the zoom, so the
  /// cursor's speed on screen does not change.
  public var speedCompensation: Bool

  public init(levels: [BridgeLevel] = [], covered: [CGRect] = [], speedCompensation: Bool = true) {
    self.levels = levels
    self.covered = covered
    self.speedCompensation = speedCompensation
  }
}

/// Who the window server would give a click to, on a level's display.
public enum BridgeRecipient: Equatable, Sendable {
  /// A window the picture shows.
  case shown
  /// A window that is left out of the picture.
  case hidden
  /// No window at all.
  case nothing
}

/// The questions that need the window server. Each is a round trip to
/// another process, so the bridge asks at most one per 8 ms of movement and
/// one per mouse-down (decision R1).
public protocol BridgeFacts {
  /// Whether a real window would take a click at this on-screen point, above
  /// the overlay of the given level.
  func realWindowIsOnTop(at point: CGPoint, of level: LevelKey) -> Bool

  /// Who would receive a click at this point on the level's virtual display.
  func recipient(at point: CGPoint, on level: LevelKey) -> BridgeRecipient
}

/// A pointer event, as far as the bridge needs it.
public enum BridgeEvent: Equatable, Sendable {
  /// The pointer moved, with or without a button held.
  case moved(location: CGPoint, delta: CGVector, time: TimeInterval)
  case down(button: Int, location: CGPoint, time: TimeInterval)
  case up(button: Int, location: CGPoint, time: TimeInterval)
}

/// What the event tap must do with the event it is holding.
public struct BridgeOutput: Equatable, Sendable {
  /// What to do with the cursor the tool draws.
  public enum Cursor: Equatable, Sendable {
    case hidden
    /// Draw it over this level's picture, with its hot spot at this on-screen point.
    case shown(level: LevelKey, at: CGPoint)
  }

  /// Move the real pointer here.
  public var warp: CGPoint?
  /// Rewrite the event's location to this point before it is delivered.
  public var location: CGPoint?
  /// Do not deliver the event.
  public var swallow: Bool
  public var cursor: Cursor?

  public init(warp: CGPoint? = nil, location: CGPoint? = nil, swallow: Bool = false, cursor: Cursor? = nil) {
    self.warp = warp
    self.location = location
    self.swallow = swallow
    self.cursor = cursor
  }
}

/// The pointer bridge's decisions, as a state machine with no system calls.
///
/// Outside a level the real pointer is on the real display. When the picture
/// owns the point under it, the bridge moves the pointer to the matching
/// point on the level's virtual display, so the window server itself routes
/// clicks, hover and scrolling to the zoomed window. The tool then draws the
/// cursor over the picture. The bridge returns the pointer as soon as
/// something else owns the point.
///
/// The event tap owns one value of this type on its own thread and feeds it
/// every pointer event. All the rules are here so that unit tests can cover
/// them without a window server.
public struct BridgeLogic {
  public enum State: Equatable, Sendable {
    case outside
    case inside(LevelKey)
  }

  /// At most one question to the window server per this many seconds of movement.
  public static let questionInterval: TimeInterval = 0.008

  public private(set) var state: State = .outside
  /// The mouse buttons that are held.
  public private(set) var buttonsDown: Set<Int> = []
  /// Held buttons whose mouse-down was swallowed; their release is swallowed too.
  private var swallowedButtons: Set<Int> = []
  /// The pointer's position on the level's virtual display.
  private var ideal: CGPoint = .zero
  /// The last position on a real display, where the fence sends the pointer back.
  private var lastRealPoint: CGPoint?
  private var lastQuestionTime: TimeInterval = -.infinity
  /// A level that must be left as soon as every button is up.
  private var pendingLeave: LevelKey?

  public init() {}

  /// Decides what to do with one pointer event.
  ///
  /// - Parameters:
  ///   - event: The event the tap is holding.
  ///   - world: The levels and covered frames, prepared ahead of time.
  ///   - facts: The window server, asked sparingly.
  /// - Returns: Whether to warp the pointer, rewrite or swallow the event,
  ///   and where to draw the cursor.
  public mutating func handle(_ event: BridgeEvent, world: BridgeWorld, facts: BridgeFacts) -> BridgeOutput {
    switch event {
    case .moved(let location, let delta, let time):
      return moved(to: location, delta: delta, time: time, world: world, facts: facts)
    case .down(let button, let location, let time):
      return down(button, at: location, time: time, world: world, facts: facts)
    case .up(let button, _, _):
      return up(button, world: world)
    }
  }

  /// Asks the bridge to leave a level whose display is about to go away.
  ///
  /// - Returns: What to do now, or `nil` when a button is held: the level
  ///   is then left at the release (see ``forceLeave(_:world:)`` for the limit).
  public mutating func leave(_ key: LevelKey, world: BridgeWorld) -> BridgeOutput? {
    guard state == .inside(key) else { return BridgeOutput() }
    if !buttonsDown.isEmpty {
      pendingLeave = key
      return nil
    }
    return exit(from: key, world: world)
  }

  /// Leaves a level although a button is still held, after the 5 second limit.
  ///
  /// - Returns: The buttons the tap must release on the app's behalf, the
  ///   point on the virtual display to release them at, and what to do next.
  public mutating func forceLeave(_ key: LevelKey, world: BridgeWorld) -> (release: [Int], at: CGPoint, output: BridgeOutput) {
    let held = buttonsDown.subtracting(swallowedButtons).sorted()
    let point = ideal
    buttonsDown = []
    swallowedButtons = []
    pendingLeave = nil
    return (held, point, exit(from: key, world: world))
  }

  // MARK: Movement

  private mutating func moved(to location: CGPoint, delta: CGVector, time: TimeInterval, world: BridgeWorld, facts: BridgeFacts) -> BridgeOutput {
    guard case .inside(let key) = state else {
      // The fence: outside a session the pointer has no business on a virtual display.
      if let level = world.levels.first(where: { $0.geometry.virtualBounds.contains(location) }) {
        let back = lastRealPoint ?? CGPoint(x: level.geometry.realUsable.midX, y: level.geometry.realUsable.midY)
        return BridgeOutput(warp: back, location: back)
      }
      lastRealPoint = location
      // A held button means a drag is under way: it is never split between two displays.
      guard buttonsDown.isEmpty else { return BridgeOutput() }
      // Pure check first: most movement is nowhere near a zoomed window.
      guard let candidate = frontLevel(showingContentAt: location, in: world) else { return BridgeOutput() }
      guard time - lastQuestionTime >= Self.questionInterval else { return BridgeOutput() }
      lastQuestionTime = time
      if facts.realWindowIsOnTop(at: location, of: candidate.key) { return BridgeOutput() }
      return enter(candidate, at: location)
    }

    guard let level = world.levels.first(where: { $0.key == key }) else {
      // The level is gone; the system has already moved the pointer.
      state = .outside
      return BridgeOutput(cursor: .hidden)
    }

    // Where the pointer is on the virtual display after this movement.
    if world.speedCompensation {
      ideal.x += delta.dx / level.geometry.factorX
      ideal.y += delta.dy / level.geometry.factorY
    } else {
      ideal = location
    }
    let bounds = level.geometry.virtualBounds
    let unclamped = ideal
    ideal.x = min(max(ideal.x, bounds.minX), bounds.maxX - 1)
    ideal.y = min(max(ideal.y, bounds.minY), bounds.maxY - 1)
    let onScreen = level.geometry.toReal(ideal)

    var output = BridgeOutput(cursor: .shown(level: key, at: onScreen))
    if world.speedCompensation {
      output.warp = ideal
      output.location = ideal
    }
    guard buttonsDown.isEmpty else { return output }

    // Pressing against an edge, reaching the screen's outermost row or column,
    // or entering the menu bar: the real display takes over, so that hot
    // corners, the Dock and the menu bar behave as they always do.
    let real = level.geometry.realBounds
    let pressedAnEdge = unclamped != ideal
    let atScreenEdge = onScreen.x <= real.minX + 1 || onScreen.x >= real.maxX - 1 || onScreen.y >= real.maxY - 1
    if pressedAnEdge || atScreenEdge || !level.geometry.realUsable.contains(onScreen) {
      return exit(to: clamp(onScreen, into: real))
    }
    // Nothing the picture shows is under the pointer any more.
    guard let candidate = frontLevel(showingContentAt: onScreen, in: world) else { return exit(to: onScreen) }

    if time - lastQuestionTime >= Self.questionInterval {
      lastQuestionTime = time
      if facts.realWindowIsOnTop(at: onScreen, of: candidate.key) { return exit(to: onScreen) }
      // Another level's picture is in front here: move straight to it.
      if candidate.key != key { return enter(candidate, at: onScreen) }
    }
    return output
  }

  // MARK: Buttons

  private mutating func down(_ button: Int, at location: CGPoint, time: TimeInterval, world: BridgeWorld, facts: BridgeFacts) -> BridgeOutput {
    var output = BridgeOutput()
    var onScreen = location

    if buttonsDown.isEmpty {
      // The owner of the point is worked out again on every mouse-down, across all levels.
      lastQuestionTime = time
      switch state {
      case .outside:
        lastRealPoint = location
        if let candidate = frontLevel(showingContentAt: location, in: world),
          !facts.realWindowIsOnTop(at: location, of: candidate.key)
        {
          output = enter(candidate, at: location)
        }
      case .inside(let key):
        if let level = world.levels.first(where: { $0.key == key }) {
          onScreen = level.geometry.toReal(ideal)
          if let candidate = frontLevel(showingContentAt: onScreen, in: world) {
            if facts.realWindowIsOnTop(at: onScreen, of: candidate.key) {
              // A real window is visibly on top: the click is its.
              output = exit(to: onScreen)
            } else if candidate.key != key {
              output = enter(candidate, at: onScreen)
            } else if world.speedCompensation {
              output.location = ideal
            }
          } else {
            output = exit(to: onScreen)
          }
        } else {
          state = .outside
          output = BridgeOutput(cursor: .hidden)
        }
      }
    } else if case .inside(let key) = state, let level = world.levels.first(where: { $0.key == key }) {
      // A second button while one is held: no transition, only the position.
      onScreen = level.geometry.toReal(ideal)
      if world.speedCompensation { output.location = ideal }
    }
    buttonsDown.insert(button)

    // A window covered by a still, or a window the picture does not show,
    // must not receive a click the user aimed at something else.
    var swallow = world.covered.contains { $0.contains(onScreen) }
    if !swallow, case .inside(let key) = state {
      swallow = facts.recipient(at: ideal, on: key) != .shown
    }
    if swallow {
      swallowedButtons.insert(button)
      output.swallow = true
    }
    return output
  }

  private mutating func up(_ button: Int, world: BridgeWorld) -> BridgeOutput {
    buttonsDown.remove(button)
    var output = BridgeOutput()
    if case .inside = state, world.speedCompensation { output.location = ideal }
    if swallowedButtons.remove(button) != nil { output.swallow = true }

    // A level that was due to go away during the drag is left now.
    if buttonsDown.isEmpty, let key = pendingLeave {
      pendingLeave = nil
      if state == .inside(key) {
        let left = exit(from: key, world: world)
        output.warp = left.warp
        output.cursor = left.cursor
        // The release itself still belongs to the window that got the press.
      }
    }
    return output
  }

  // MARK: Transitions

  /// The front-most level whose picture shows something at an on-screen point.
  private func frontLevel(showingContentAt point: CGPoint, in world: BridgeWorld) -> BridgeLevel? {
    world.levels.first { level in
      let real = level.geometry.realBounds
      // The screen's outermost row and column stay with the real display.
      guard point.x > real.minX + 1, point.x < real.maxX - 1, point.y < real.maxY - 1 else { return false }
      guard level.geometry.realUsable.contains(point) else { return false }
      let onVirtual = level.geometry.toVirtual(point)
      return level.contentFrames.contains { $0.contains(onVirtual) }
    }
  }

  /// Moves the pointer onto a level at the point matching an on-screen point.
  private mutating func enter(_ level: BridgeLevel, at onScreen: CGPoint) -> BridgeOutput {
    let onVirtual = level.geometry.toVirtual(onScreen)
    state = .inside(level.key)
    ideal = onVirtual
    lastRealPoint = onScreen
    return BridgeOutput(warp: onVirtual, location: onVirtual, cursor: .shown(level: level.key, at: onScreen))
  }

  /// Returns the pointer to the real display at an on-screen point.
  private mutating func exit(to onScreen: CGPoint) -> BridgeOutput {
    state = .outside
    lastRealPoint = onScreen
    return BridgeOutput(warp: onScreen, location: onScreen, cursor: .hidden)
  }

  private mutating func exit(from key: LevelKey, world: BridgeWorld) -> BridgeOutput {
    guard let level = world.levels.first(where: { $0.key == key }) else {
      state = .outside
      return BridgeOutput(cursor: .hidden)
    }
    return exit(to: clamp(level.geometry.toReal(ideal), into: level.geometry.realBounds))
  }

  private func clamp(_ point: CGPoint, into rect: CGRect) -> CGPoint {
    CGPoint(x: min(max(point.x, rect.minX), rect.maxX - 1), y: min(max(point.y, rect.minY), rect.maxY - 1))
  }
}
