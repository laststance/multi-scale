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
  /// Frames, on the virtual display, of the windows of the apps that are
  /// zoomed at this level. A click aimed at one of them never goes to
  /// anything else.
  public var zoomedFrames: [CGRect]

  /// - Parameter zoomedFrames: Without a value, every content frame counts
  ///   as a zoomed app's.
  public init(key: LevelKey, geometry: LevelGeometry, contentFrames: [CGRect], zoomedFrames: [CGRect]? = nil) {
    self.key = key
    self.geometry = geometry
    self.contentFrames = contentFrames
    self.zoomedFrames = zoomedFrames ?? contentFrames
  }
}

extension BridgeLevel {
  /// A window on a level's display, as the window server lists it.
  public struct Listed: Equatable, Sendable {
    public let number: Int
    /// The frame on the virtual display.
    public let frame: CGRect
    public let owner: Int32

    public init(number: Int, frame: CGRect, owner: Int32) {
      self.number = number
      self.frame = frame
      self.owner = owner
    }
  }

  /// Builds what the bridge knows of a level from the windows on its
  /// display, and says which of them its picture leaves out.
  ///
  /// The capture decides what is in the picture, so its own list decides
  /// here: `leftOut` is the list the capture has in force. That list lags
  /// behind the windows of the moment by one answer of the capture, and by
  /// longer when the capture refuses a new list. A window that the picture
  /// still shows is content for a click like any other, and one that the
  /// capture leaves out is none. Applying the rule once more to a fresher
  /// list of windows made the pointer and the picture disagree for as long
  /// as the capture was behind: a click went through a window that was to
  /// be seen, or to one that was not.
  ///
  /// Called by the interface for every level whenever the windows or a
  /// capture's list change.
  ///
  /// - Parameters:
  ///   - key: The level.
  ///   - geometry: Its geometry.
  ///   - windows: The windows on the level's display, front to back.
  ///   - leftOut: The numbers of the windows the capture leaves out now.
  ///   - pids: The apps that are zoomed at this level.
  /// - Returns: The level, and the windows its picture leaves out: the
  ///   capture's whole list, also a window that is not on the level's
  ///   display at this moment. Such a window can come onto the display
  ///   before the windows are listed again, and the click check, which looks
  ///   at the window under the pointer at that very moment, has to know that
  ///   the picture does not show it.
  public static func make(
    key: LevelKey, geometry: LevelGeometry, windows: [Listed], leftOut: Set<Int>, zoomed pids: Set<Int32>
  ) -> (level: BridgeLevel, hidden: Set<Int>) {
    let shown = windows.filter { !leftOut.contains($0.number) }
    let level = BridgeLevel(
      key: key, geometry: geometry, contentFrames: shown.map(\.frame), zoomedFrames: shown.filter { pids.contains($0.owner) }.map(\.frame))
    return (level, leftOut)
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
  /// The bounds of every display of the tool's own, with a level on it or
  /// not. A display stays for two minutes after its level is gone, and a
  /// pointer that gets onto it outside a session is sent back.
  public var fences: [CGRect]
  /// Where the fence sends a pointer when no earlier place on a real display
  /// is known: a point of the main real display.
  public var home: CGPoint?

  public init(
    levels: [BridgeLevel] = [], covered: [CGRect] = [], speedCompensation: Bool = true, fences: [CGRect] = [], home: CGPoint? = nil
  ) {
    self.levels = levels
    self.covered = covered
    self.speedCompensation = speedCompensation
    self.fences = fences
    self.home = home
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
/// The picture owns a point when three things hold: a window the picture
/// shows is there, no real window is on top of the overlay there, and the
/// window server would give a click on the level's display to a window the
/// picture shows. The first is checked without asking anyone; the other two
/// are questions to the window server.
///
/// Inside a level the bridge works from the movement an event reports, not
/// from where the pointer is: the delta the hardware reports is immune to the
/// positions the bridge rewrites events to. The system pointer is warped back
/// onto the level only when it drifts too far from where the user sees the
/// cursor; warping on every event makes macOS 27 hold movement back until the
/// cursor freezes.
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
  /// How far from the point of entry an event on the real display may still
  /// be a movement that was under way when the pointer was moved onto the level.
  static let lateMovementRadius: CGFloat = 64

  public private(set) var state: State = .outside
  /// The mouse buttons that are held.
  public private(set) var buttonsDown: Set<Int> = []
  /// Held buttons whose mouse-down was swallowed; their release is swallowed too.
  private var swallowedButtons: Set<Int> = []
  /// The pointer's position on the level's virtual display, as the user sees it through the picture.
  private var ideal: CGPoint = .zero
  /// Where the bridge last left the system's pointer on the level's display.
  private var pointer: CGPoint = .zero
  /// The place the last warp put the pointer, while its echo is yet to come:
  /// the first movement reported from there can carry the warp's jump in its
  /// delta, and is thrown away.
  private var skipDeltaNear: CGPoint?
  /// The last position on a real display, where the fence sends the pointer back.
  private var lastRealPoint: CGPoint?
  private var lastQuestionTime: TimeInterval = -.infinity
  /// A level that must be left as soon as every button is up.
  private var pendingLeave: LevelKey?
  /// The geometry of the level the pointer is on, kept from the moment of
  /// entry: when that level leaves the world, this is what brings the pointer back.
  private var currentGeometry: LevelGeometry?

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
  ///   point on the virtual display to release them at, and what to do next;
  ///   or `nil` when the pointer is no longer on that level. The caller
  ///   waited for the button's release and may have looked a moment too
  ///   early: the release, and a new press somewhere else, can both have
  ///   come since. That press is not this level's to release.
  public mutating func forceLeave(_ key: LevelKey, world: BridgeWorld) -> (release: [Int], at: CGPoint, output: BridgeOutput)? {
    guard state == .inside(key) else { return nil }
    let held = buttonsDown.subtracting(swallowedButtons).sorted()
    let point = ideal
    // The tap posts the releases, but the user may still hold the buttons:
    // physically they are down until a real release comes. Keeping them held
    // here is what stops the drag from entering another level, and marking
    // them swallowed keeps the real release, when it comes, off whatever the
    // pointer is over then.
    swallowedButtons.formUnion(buttonsDown)
    pendingLeave = nil
    return (held, point, exit(from: key, world: world))
  }

  /// Corrects the held buttons after events were missed.
  ///
  /// macOS can switch the event tap off for a moment. A release that happens
  /// meanwhile never arrives, and the button would count as held for ever:
  /// no entry, no exit, and a level that waits five seconds to be left. The
  /// tap calls this when it is switched on again, with the buttons the
  /// system says are held.
  ///
  /// - Parameters:
  ///   - held: The buttons that are down right now.
  ///   - world: The current world, for a level that was due to be left.
  /// - Returns: What to do now, when a level was waiting for the release.
  public mutating func resync(heldButtons held: Set<Int>, world: BridgeWorld) -> BridgeOutput? {
    buttonsDown = held
    swallowedButtons.formIntersection(held)
    guard held.isEmpty, let key = pendingLeave else { return nil }
    pendingLeave = nil
    return state == .inside(key) ? exit(from: key, world: world) : nil
  }

  // MARK: Movement

  private mutating func moved(to location: CGPoint, delta: CGVector, time: TimeInterval, world: BridgeWorld, facts: BridgeFacts) -> BridgeOutput {
    guard case .inside(let key) = state else {
      // The fence: outside a session the pointer has no business on one of the
      // tool's displays, whether a level is on it or not.
      if isOnToolDisplay(location, world: world) {
        guard let back = wayBack(from: location, world: world) else { return BridgeOutput() }
        return BridgeOutput(warp: back, location: back)
      }
      lastRealPoint = location
      // A held button means a drag is under way: it is never split between two displays.
      guard buttonsDown.isEmpty else { return BridgeOutput() }
      // Pure check first: most movement is nowhere near a zoomed window.
      let candidates = levels(showingContentAt: location, in: world)
      guard !candidates.isEmpty, time - lastQuestionTime >= Self.questionInterval else { return BridgeOutput() }
      lastQuestionTime = time
      guard let owner = owner(of: location, among: candidates, current: nil, facts: facts).level else { return BridgeOutput() }
      return enter(owner, at: location)
    }

    guard let level = world.levels.first(where: { $0.key == key }) else {
      // The level left the world while the pointer was on it.
      return leaveLostLevel()
    }

    // Inside a session the bridge keeps the pointer on the level's display.
    // An event on a real display, away from where the session began, means
    // that another program moved the pointer: the session ends where it is,
    // and the pointer is not pulled back. Any real display counts, not only
    // the one the level belongs to: what is on none of the tool's displays
    // is on a real one.
    let onRealDisplay = !isOnToolDisplay(location, world: world)
    if onRealDisplay, !isNearEntry(location) {
      state = .outside
      lastRealPoint = location
      return BridgeOutput(cursor: .hidden)
    }

    // How far the mouse moved, as the hardware reported it. The delta is
    // immune to everything the bridge itself does: the rewritten positions
    // downstream, and the system integration upstream. Only the first event
    // after a warp can lie, carrying the warp's jump, so it is thrown away.
    var movement = delta
    if let echo = skipDeltaNear, !onRealDisplay,
      abs(location.x - echo.x) <= 3, abs(location.y - echo.y) <= 3
    {
      // The echo lands where the warp put the pointer; a movement that was
      // under way when the pointer entered is still on the real one, and
      // anything reported away from the warp's place, is the user's own.
      skipDeltaNear = nil
      movement = .zero
    }
    let bounds = level.geometry.virtualBounds
    let keepsSpeed = world.speedCompensation
    if keepsSpeed || onRealDisplay {
      // Dividing by the zoom keeps the cursor's speed on screen unchanged.
      ideal.x += movement.dx / (keepsSpeed ? level.geometry.factorX : 1)
      ideal.y += movement.dy / (keepsSpeed ? level.geometry.factorY : 1)
    } else {
      ideal = location
    }
    // The system stops the pointer at the display's edge. Pressing against
    // it means the user wants to go past it.
    var pressedAnEdge = false
    if !onRealDisplay {
      if ideal.x <= bounds.minX, movement.dx < 0 { pressedAnEdge = true }
      if ideal.x >= bounds.maxX - 1, movement.dx > 0 { pressedAnEdge = true }
      if ideal.y <= bounds.minY, movement.dy < 0 { pressedAnEdge = true }
      if ideal.y >= bounds.maxY - 1, movement.dy > 0 { pressedAnEdge = true }
    }
    ideal.x = min(max(ideal.x, bounds.minX), bounds.maxX - 1)
    ideal.y = min(max(ideal.y, bounds.minY), bounds.maxY - 1)
    let onScreen = level.geometry.toReal(ideal)

    var output = BridgeOutput(cursor: .shown(level: key, at: onScreen))
    if keepsSpeed || onRealDisplay {
      output.location = ideal
      // The system pointer only has to stay on the level's display; warping
      // it onto the cursor's exact place on every event is what made macOS 27
      // hold movement back until the cursor froze. It is warped when it drifts
      // too far from where the user sees the cursor, or comes close to the edge
      // of a display it must not leave. The warp aims a little inside the
      // edges so that working near one does not retrigger it at once.
      let target = CGPoint(
        x: min(max(ideal.x, bounds.minX + 48), bounds.maxX - 49),
        y: min(max(ideal.y, bounds.minY + 48), bounds.maxY - 49)
      )
      let nearEdge =
        location.x < bounds.minX + 24 || location.x > bounds.maxX - 25
        || location.y < bounds.minY + 24 || location.y > bounds.maxY - 25
      if abs(location.x - ideal.x) > 64 || abs(location.y - ideal.y) > 64 || nearEdge {
        output.warp = target
        pointer = target
        skipDeltaNear = target
      }
    } else {
      pointer = location
    }
    guard buttonsDown.isEmpty else { return output }

    // Pressing against an edge, reaching the screen's outermost row or
    // column, or entering the menu bar: the real display takes over, so that
    // hot corners, the Dock and the menu bar behave as they always do.
    let real = level.geometry.realBounds
    let atScreenEdge = onScreen.x <= real.minX + 1 || onScreen.x >= real.maxX - 1 || onScreen.y >= real.maxY - 1
    if pressedAnEdge || atScreenEdge || !level.geometry.realUsable.contains(onScreen) {
      return exit(to: clamp(onScreen, into: real))
    }
    // Nothing any picture shows is under the pointer any more.
    let candidates = levels(showingContentAt: onScreen, in: world)
    guard !candidates.isEmpty else { return exit(to: onScreen) }

    if time - lastQuestionTime >= Self.questionInterval {
      lastQuestionTime = time
      // A real window on top, or nothing shown that would take a click here: the real display takes over.
      guard let owner = owner(of: onScreen, among: candidates, current: key, facts: facts).level else { return exit(to: onScreen) }
      // Another level's picture owns the point: move straight to it.
      if owner.key != key { return enter(owner, at: onScreen) }
    }
    return output
  }

  // MARK: Buttons

  private mutating func down(_ button: Int, at location: CGPoint, time: TimeInterval, world: BridgeWorld, facts: BridgeFacts) -> BridgeOutput {
    var output = BridgeOutput()
    var onScreen = location
    var unreachable = false

    // A press on one of the tool's displays while no session is open: the
    // pointer was put there without a move event (another program can warp
    // it). The press must never reach a window nobody can see — a window can
    // be stuck on an idle slot — and the pointer goes back to the real display.
    if buttonsDown.isEmpty, state == .outside, isOnToolDisplay(location, world: world) {
      buttonsDown.insert(button)
      swallowedButtons.insert(button)
      output.swallow = true
      if let back = wayBack(from: location, world: world) {
        output.warp = back
        output.location = back
      }
      return output
    }

    if buttonsDown.isEmpty {
      // The owner of the point is worked out again on every mouse-down, across all levels.
      lastQuestionTime = time
      var current: BridgeLevel?
      var lost = false
      if case .inside(let key) = state {
        current = world.levels.first { $0.key == key }
        if current == nil {
          // The level left the world while the pointer was on it: back to the
          // real display first. The click is judged where the cursor was seen.
          output = leaveLostLevel()
          if let point = output.warp { onScreen = point }
          lost = true
        }
      }
      if current != nil, !isOnToolDisplay(location, world: world) {
        // The press is on a real display — this level's own or another one.
        // Inside a session every honest press arrives on the level's display,
        // so a real one means the pointer is there: the session is over, and
        // the click is judged where it was made, like any other.
        state = .outside
        current = nil
        output.cursor = .hidden
      }
      if let level = current {
        onScreen = level.geometry.toReal(ideal)
      } else if !lost, !isOnToolDisplay(location, world: world) {
        // Only a place on a real display is ever kept as "the last real place".
        lastRealPoint = location
      }
      let verdict = judgeClick(at: onScreen, inside: current, world: world, facts: facts)
      if let decided = verdict.output {
        // A decision that only keeps things as they are must not undo "the
        // cursor goes away", nor the way back from a level that was lost.
        let before = output
        output = decided
        if output.cursor == nil { output.cursor = before.cursor }
        if output.warp == nil {
          output.warp = before.warp
          if output.location == nil { output.location = before.location }
        }
      }
      unreachable = verdict.unreachable
    } else if case .inside(let key) = state, let level = world.levels.first(where: { $0.key == key }) {
      // A second button while one is held: no transition, only the position.
      onScreen = level.geometry.toReal(ideal)
      if world.speedCompensation { output.location = ideal }
    } else {
      // Outside any session, a press while another button is held: nothing is
      // entered or left in the middle of a drag, but the press is still
      // judged — a click aimed at what it cannot reach is swallowed, held
      // button or not.
      onScreen = location
      unreachable = judgeClick(at: location, inside: nil, world: world, facts: facts, transitions: false).unreachable
    }
    buttonsDown.insert(button)

    // A window covered by a still, or a zoomed window that the click cannot
    // reach, must not let the click fall through to something else.
    if unreachable || world.covered.contains(where: { $0.contains(onScreen) }) {
      swallowedButtons.insert(button)
      output.swallow = true
    }
    return output
  }

  /// Decides who gets a click at an on-screen point.
  ///
  /// - Parameters:
  ///   - onScreen: Where the user sees the cursor.
  ///   - current: The level the pointer is on, if a session is open.
  /// - Returns: What to do, or `nil` to leave everything as it is; and
  ///   whether the click is aimed at a zoomed window it cannot reach.
  /// - Parameter transitions: With `false` the click is only measured: no level
  ///   is entered or left. A press in the middle of a drag is judged this way.
  private mutating func judgeClick(
    at onScreen: CGPoint, inside current: BridgeLevel?, world: BridgeWorld, facts: BridgeFacts, transitions: Bool = true
  ) -> (output: BridgeOutput?, unreachable: Bool) {
    let candidates = levels(showingContentAt: onScreen, in: world)
    let verdict = owner(of: onScreen, among: candidates, current: current?.key, facts: facts)
    if let owner = verdict.level {
      guard transitions else { return (nil, false) }
      if owner.key == current?.key { return (world.speedCompensation ? BridgeOutput(location: ideal) : nil, false) }
      return (enter(owner, at: onScreen), false)
    }
    // The user aimed at a zoomed window, and the window server would give
    // the click to something the picture does not show: nothing else may get it.
    if verdict.blocked { return (nil, true) }
    // No picture owns the point: the click belongs to the real display.
    if current == nil || !transitions { return (nil, false) }
    return (exit(to: onScreen), false)
  }

  /// Finds the level whose picture owns an on-screen point, asking the window server.
  ///
  /// - Parameters:
  ///   - candidates: The levels that show something there, front to back.
  ///   - current: The level the pointer is on; its own position is used there.
  /// - Returns: The owning level, if any. `blocked` says that a zoomed window
  ///   is at the point but a click would go to something the picture hides.
  private func owner(
    of onScreen: CGPoint, among candidates: [BridgeLevel], current: LevelKey?, facts: BridgeFacts
  ) -> (level: BridgeLevel?, blocked: Bool) {
    for candidate in candidates {
      // A real window on top of this overlay is on top of every overlay behind it.
      if facts.realWindowIsOnTop(at: onScreen, of: candidate.key) { return (nil, false) }
      let onLevel = candidate.key == current ? ideal : candidate.geometry.toVirtual(onScreen)
      if facts.recipient(at: onLevel, on: candidate.key) == .shown { return (candidate, false) }
      if candidate.zoomedFrames.contains(where: { $0.contains(onLevel) }) { return (nil, true) }
      // Only something see-through of another tool is here; the next level may own the point.
    }
    return (nil, false)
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

  /// The levels whose pictures show something at an on-screen point, front to back.
  private func levels(showingContentAt point: CGPoint, in world: BridgeWorld) -> [BridgeLevel] {
    world.levels.filter { level in
      let real = level.geometry.realBounds
      // The screen's outermost row and column stay with the real display.
      guard point.x > real.minX + 1, point.x < real.maxX - 1, point.y < real.maxY - 1 else { return false }
      guard level.geometry.realUsable.contains(point) else { return false }
      let onVirtual = level.geometry.toVirtual(point)
      return level.contentFrames.contains { $0.contains(onVirtual) }
    }
  }

  /// Whether a point on the real display is close to where the session
  /// began. A movement that was under way when the bridge moved the pointer
  /// still carries such a place.
  private func isNearEntry(_ point: CGPoint) -> Bool {
    guard let entry = lastRealPoint else { return false }
    return abs(point.x - entry.x) <= Self.lateMovementRadius && abs(point.y - entry.y) <= Self.lateMovementRadius
  }

  /// Moves the pointer onto a level at the point matching an on-screen point.
  private mutating func enter(_ level: BridgeLevel, at onScreen: CGPoint) -> BridgeOutput {
    let onVirtual = level.geometry.toVirtual(onScreen)
    state = .inside(level.key)
    currentGeometry = level.geometry
    ideal = onVirtual
    pointer = onVirtual
    lastRealPoint = onScreen
    skipDeltaNear = onVirtual
    return BridgeOutput(warp: onVirtual, location: onVirtual, cursor: .shown(level: level.key, at: onScreen))
  }

  /// Returns the pointer to the real display at an on-screen point.
  private mutating func exit(to onScreen: CGPoint) -> BridgeOutput {
    state = .outside
    lastRealPoint = onScreen
    return BridgeOutput(warp: onScreen, location: onScreen, cursor: .hidden)
  }

  private mutating func exit(from key: LevelKey, world: BridgeWorld) -> BridgeOutput {
    guard let level = world.levels.first(where: { $0.key == key }) else { return leaveLostLevel() }
    return exit(to: clamp(level.geometry.toReal(ideal), into: level.geometry.realBounds))
  }

  /// Ends a session whose level is no longer in the world.
  ///
  /// A level drops out when its picture is taken down or started again, not
  /// only when its display goes: the display stays for two minutes as an
  /// idle slot. So the pointer is brought back to where the user last saw
  /// the cursor, from the geometry kept at entry. Without it the pointer
  /// would stay on a display nobody can see, with no cursor drawn.
  private mutating func leaveLostLevel() -> BridgeOutput {
    guard let geometry = currentGeometry else {
      state = .outside
      return BridgeOutput(cursor: .hidden)
    }
    return exit(to: clamp(geometry.toReal(ideal), into: geometry.realBounds))
  }

  /// Whether a point is on one of the tool's own displays.
  private func isOnToolDisplay(_ point: CGPoint, world: BridgeWorld) -> Bool {
    world.levels.contains { $0.geometry.virtualBounds.contains(point) } || world.fences.contains { $0.contains(point) }
  }

  /// Where the fence sends a pointer that is on one of the tool's displays
  /// outside a session: the last place on a real display, or the middle of
  /// the real display the level belongs to, or the world's home point.
  private func wayBack(from point: CGPoint, world: BridgeWorld) -> CGPoint? {
    // A place that was itself on one of the tool's displays is no way back.
    if let last = lastRealPoint, !isOnToolDisplay(last, world: world) { return last }
    if let level = world.levels.first(where: { $0.geometry.virtualBounds.contains(point) }) {
      return CGPoint(x: level.geometry.realUsable.midX, y: level.geometry.realUsable.midY)
    }
    return world.home
  }

  private func clamp(_ point: CGPoint, into rect: CGRect) -> CGPoint {
    CGPoint(x: min(max(point.x, rect.minX), rect.maxX - 1), y: min(max(point.y, rect.minY), rect.maxY - 1))
  }
}
