import CoreGraphics
import Foundation

// The keeper is a second, tiny executable. It creates and holds every virtual
// display, so the displays outlive a crash of the agent. A measurement showed
// why: when a display goes away, macOS puts its windows on the first desktop
// and Accessibility can no longer reach them (decision R20). The keeper is
// also the guardian: it watches the agent's heartbeat and starts restore-only
// mode when the agent ends without saying goodbye.

/// The identity every virtual display of the tool carries ("LS" and "MS" in
/// ASCII), so that they can be told from real displays, also after a restart
/// of the agent while the keeper still holds them.
public enum VirtualDisplayIdentity {
  public static let vendorID: UInt32 = 0x4C53
  public static let productID: UInt32 = 0x4D53
}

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
  /// The largest size, in points, the display will ever be given. A display
  /// refuses a later size above the limit it was created with.
  public var maxWidth: Int
  public var maxHeight: Int

  public init(
    width: Int, height: Int, refreshRate: Double, originX: Double, originY: Double, serial: UInt32, name: String,
    maxWidth: Int? = nil, maxHeight: Int? = nil
  ) {
    self.width = width
    self.height = height
    self.refreshRate = refreshRate
    self.originX = originX
    self.originY = originY
    self.serial = serial
    self.name = name
    self.maxWidth = max(width, maxWidth ?? width)
    self.maxHeight = max(height, maxHeight ?? height)
  }
}

/// Where one held display belongs.
public struct DisplayOrigin: Codable, Equatable, Sendable {
  public var id: UInt32
  public var x: Double
  public var y: Double

  public init(id: UInt32, x: Double, y: Double) {
    self.id = id
    self.x = x
    self.y = y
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

/// What the keeper starts as restore-only mode after the agent ended uncleanly.
///
/// The keeper works this out from where it is itself on disk, and from
/// nothing a connection says. The tool holds Accessibility and Screen
/// Recording, and macOS counts a program that the keeper starts directly as
/// the tool's own: it runs under the same grants. A path taken from a message
/// would lend those grants to whatever program a process of the same user
/// named, which is exactly what the grants are there to prevent. So a hello
/// carries no program, and the keeper starts the tool it sits beside.
public enum RestoreTarget: Equatable, Sendable {
  /// The app bundle the keeper lives in. It is started through Launch
  /// Services, so macOS checks the app itself before its grants apply.
  case bundle(String)
  /// The tool's executable beside the keeper, started directly: a development build.
  case executable(String)

  /// The name of the tool's executable. It sits beside the keeper's, in an
  /// app bundle as well as in a build folder.
  public static let toolName = "multi-scale"

  /// The target for a keeper at a given place.
  ///
  /// - Parameter keeperPath: The keeper's own executable, with symbolic links resolved.
  ///
  /// ```swift
  /// RestoreTarget.beside(keeperAt: "/Users/me/Applications/multi-scale.app/Contents/MacOS/multi-scale-keeper")
  /// // .bundle("/Users/me/Applications/multi-scale.app")
  /// ```
  public static func beside(keeperAt keeperPath: String) -> RestoreTarget {
    let folder = URL(fileURLWithPath: keeperPath).deletingLastPathComponent()
    let contents = folder.deletingLastPathComponent()
    let bundle = contents.deletingLastPathComponent()
    // An app keeps its executables in <name>.app/Contents/MacOS.
    if folder.lastPathComponent == "MacOS", contents.lastPathComponent == "Contents", bundle.pathExtension == "app" {
      return .bundle(bundle.path)
    }
    return .executable(folder.appendingPathComponent(toolName).path)
  }
}

/// A message to the keeper. One JSON document per line.
public enum KeeperRequest: Codable, Equatable, Sendable {
  /// Says who is calling. It names no program and no folder: what the keeper
  /// starts after a crash is its own decision (see ``RestoreTarget``).
  case hello(role: KeeperRole, pid: Int32, installation: String? = nil)
  case createDisplay(DisplaySpec)
  /// Creates several displays and places them in one configuration change,
  /// which is much faster than one change per display.
  case createDisplays([DisplaySpec])
  /// Changes a display's size in place and puts it at the origin that
  /// belongs to the new size.
  case resizeDisplay(id: UInt32, width: Int, height: Int, refreshRate: Double, originX: Double, originY: Double)
  /// Puts displays back at their origins, in one configuration change.
  /// macOS remembers an arrangement for every set of displays and applies it
  /// whenever the set changes, which can move a display that holds windows.
  case placeDisplays([DisplayOrigin])
  case removeDisplay(id: UInt32)
  case removeAllDisplays
  case listDisplays
  /// From now on a heartbeat is expected every second.
  case arm
  case heartbeat
  case disarm
  /// The agent is ending cleanly. Its connection may close without a restore.
  case goodbye
  /// The agent is quitting because the user chose so, with every window
  /// back, and could not write the record of it. Its connection ends
  /// without a goodbye, so the keeper keeps the displays and starts
  /// restore-only mode, which tries the record again. This says that no
  /// crash happened (``KeeperPolicy/restoreReason(after:)``).
  case quitWithRecordOwed
  /// The agent is quitting because the user chose so, and something is left
  /// for restore-only mode beside the record: a window that would not go
  /// back, or a display that could not be let go. The keeper does as for an
  /// end without a word, and no crash is told of.
  case quitWithSomethingLeft
}

/// How the agent said that it ends, before its connection did.
public enum AgentEnd: Equatable, Sendable, CaseIterable {
  /// Not at all: it crashed, or was ended.
  case unsaid
  /// ``KeeperRequest/goodbye``.
  case goodbye
  /// ``KeeperRequest/quitWithRecordOwed``.
  case recordOwed
  /// ``KeeperRequest/quitWithSomethingLeft``.
  case somethingLeft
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
  ///   - end: How the agent said that it ends.
  ///   - heldDisplays: How many displays the keeper holds.
  /// - Returns: Whether to start restore-only mode. Displays that are still
  ///   held mean windows may still be on them. A record that is owed needs no
  ///   display: two minutes after the last reset the idle ones are gone, and
  ///   without the run the next start would put the windows back once more,
  ///   from wherever the user has put them since.
  public static func shouldStartRestore(after end: AgentEnd, heldDisplays: Int) -> Bool {
    end != .goodbye && (heldDisplays > 0 || end == .recordOwed)
  }

  /// The argument that tells restore-only mode why the keeper started it.
  ///
  /// After a crash the user is told that the tool ended unexpectedly. A quit
  /// whose record could not be written, or that left a window away or a
  /// display behind, is no crash: the agent says so before its connection
  /// ends (``KeeperRequest/quitWithRecordOwed``,
  /// ``KeeperRequest/quitWithSomethingLeft``), and restore-only mode then
  /// finishes what is left without a word about a crash. Whether a quit
  /// happened is never read off where the windows are: an agent that crashes
  /// in the middle of a step, before a window has moved, leaves every window
  /// in its place as well.
  ///
  /// - Parameter end: How the agent said that it ends, on the connection that ended.
  public static func restoreReason(after end: AgentEnd) -> String {
    end == .unsaid ? "--after-crash" : "--after-quit"
  }

  /// How often the keeper tries to start restore-only mode after the agent
  /// ended, and how long it waits between two tries, in seconds.
  public static let restoreStartTries = 3
  public static let restoreStartPause: TimeInterval = 2

  /// Whether a start of restore-only mode that did not work is tried again.
  ///
  /// A start can fail in two ways: the program cannot be started at all, or,
  /// for an installed app, `/usr/bin/open` starts and ends with a code other
  /// than 0 because Launch Services refused the app. Either way nothing else
  /// would bring the windows back, so the keeper tries again, up to
  /// ``restoreStartTries`` times in all. An agent that connected meanwhile
  /// restores by itself, and a keeper without displays has no window to
  /// bring back, only a record to write when the agent quit with one owed.
  ///
  /// - Parameters:
  ///   - attempt: The try that failed, counted from 1.
  ///   - agentConnected: Whether an agent is connected now.
  ///   - heldDisplays: How many displays the keeper holds now.
  ///   - end: How the agent said that it ends.
  public static func restoreStartIsTriedAgain(after attempt: Int, agentConnected: Bool, heldDisplays: Int, end: AgentEnd) -> Bool {
    attempt < restoreStartTries && !agentConnected && shouldStartRestore(after: end, heldDisplays: heldDisplays)
  }

  /// How long a new connection may stay silent before the keeper closes it,
  /// in seconds.
  public static let firstMessageLimit: TimeInterval = 5

  /// How long the next message of a connection may take as a whole, or
  /// `nil` for no limit.
  ///
  /// A connection that said hello may stay open for hours: only the
  /// heartbeat has a rhythm. Until then the connection as a whole has the
  /// limit of the first message, counted from the moment it opened: a client
  /// that never says who it is must not keep a thread for ever, also not by
  /// sending a request that is refused every few seconds.
  ///
  /// - Parameters:
  ///   - peer: What the keeper knows about the connection.
  ///   - elapsed: How long the connection has been open, in seconds.
  /// - Returns: The seconds the next message may take; 0 when the time is
  ///   up and the connection is closed; `nil` for no limit.
  public static func messageLimit(for peer: KeeperPeer, openFor elapsed: TimeInterval) -> TimeInterval? {
    peer.greeted ? nil : max(0, firstMessageLimit - elapsed)
  }

  /// How long the agent waits for the keeper's answer to a request that
  /// changes the displays, in seconds. Creating every slot is one request and
  /// one change of the display configuration, which can take seconds; an
  /// agent that gave up after five would close the connection, and the keeper
  /// would take that for the agent's end.
  public static let displayReplyLimit: TimeInterval = 30

  /// Whether a request that the keeper has just answered counts as a
  /// heartbeat of the agent.
  ///
  /// While the keeper works on a request, the agent waits for the answer and
  /// sends no heartbeat: the time is the keeper's. A request that changes
  /// the displays may take up to ``displayReplyLimit``, three times the
  /// silence the watch allows. Counted as silence, such a request would end
  /// a healthy agent the moment it is answered. So every answered request on
  /// the agent's own connection moves the watch on.
  ///
  /// - Parameters:
  ///   - peer: The connection the request came on.
  ///   - agents: The keeper's record of the agent's connections.
  public static func answeredRequestIsASignOfLife(from peer: KeeperPeer, agents: AgentConnections) -> Bool {
    agents.isCurrent(peer.agentConnection)
  }

  /// Whether a request changes the displays, and so gets the longer limit.
  public static func changesDisplays(_ request: KeeperRequest) -> Bool {
    switch request {
    case .createDisplay, .createDisplays, .resizeDisplay, .placeDisplays, .removeDisplay, .removeAllDisplays: return true
    default: return false
    }
  }

  /// The largest side of a display, in points, and the farthest origin the
  /// keeper accepts. Far beyond anything a real arrangement needs.
  public static let largestSide = 16_384
  public static let farthestOrigin = 1_000_000.0

  /// What is wrong with the numbers of a request, or `nil` when they can be used.
  ///
  /// The keeper converts these numbers to the fixed-width integers the
  /// display API takes, and such a conversion stops the process when the
  /// number is negative, not a number, or too large. The keeper is the
  /// process that must not stop: every display, with the windows on it, goes
  /// with it. So it checks first and answers `.failed`.
  ///
  /// ```swift
  /// if let problem = KeeperPolicy.problem(with: request) { return .failed(problem) }
  /// ```
  public static func problem(with request: KeeperRequest) -> String? {
    func size(_ width: Int, _ height: Int) -> Bool { (1...largestSide).contains(width) && (1...largestSide).contains(height) }
    func place(_ x: Double, _ y: Double) -> Bool { x.isFinite && y.isFinite && abs(x) <= farthestOrigin && abs(y) <= farthestOrigin }
    func rate(_ value: Double) -> Bool { value.isFinite && value >= 1 && value <= 1000 }
    func check(_ spec: DisplaySpec) -> String? {
      // A spec that was decoded did not pass through the initializer, which
      // raises the largest size to the size: one that is smaller is refused.
      guard size(spec.width, spec.height), size(spec.maxWidth, spec.maxHeight), spec.maxWidth >= spec.width, spec.maxHeight >= spec.height
      else {
        return "a display of \(spec.width)x\(spec.height) points (at most \(spec.maxWidth)x\(spec.maxHeight)) cannot be made"
      }
      guard rate(spec.refreshRate) else { return "a refresh rate of \(spec.refreshRate) cannot be used" }
      guard place(spec.originX, spec.originY) else { return "a display cannot be placed at (\(spec.originX), \(spec.originY))" }
      return nil
    }
    switch request {
    case .hello(let role, let pid, _):
      // The keeper ends a silent agent with a signal to this number. Zero
      // and negative numbers name groups of processes, down to every process
      // of the user, and 1 is launchd: none of them is an agent.
      guard role == .agent, pid <= 1 else { return nil }
      return "an agent cannot have the process number \(pid)"
    case .createDisplay(let spec):
      return check(spec)
    case .createDisplays(let specs):
      return specs.lazy.compactMap(check).first
    case .resizeDisplay(_, let width, let height, let refreshRate, let originX, let originY):
      guard size(width, height) else { return "a display cannot be \(width)x\(height) points" }
      guard rate(refreshRate) else { return "a refresh rate of \(refreshRate) cannot be used" }
      guard place(originX, originY) else { return "a display cannot be placed at (\(originX), \(originY))" }
      return nil
    case .placeDisplays(let origins):
      return origins.contains { !place($0.x, $0.y) } ? "a display cannot be placed at one of the given origins" : nil
    default:
      return nil
    }
  }

  /// Why a hello names the wrong state folder, or `nil` when it names this one.
  ///
  /// The socket name already carries the same collision-resistant identity.
  /// This second check keeps a client that reached the wrong endpoint from
  /// asking that keeper for displays or a quit.
  public static func installationProblem(received: String?, expected: String) -> String? {
    received == expected ? nil : "this keeper belongs to another state folder"
  }

  /// Why an agent's hello is refused, or `nil` when it is taken.
  ///
  /// The keeper ends a silent agent with a signal to its process number. That
  /// number must be the process that is really at the other end of the
  /// connection, as the kernel reports it, and never one a message claims.
  ///
  /// - Parameters:
  ///   - peer: The process on the connection, as the kernel knows it; `nil`
  ///     when the kernel could not say.
  ///   - claimed: The process number in the hello.
  ///
  /// ```swift
  /// if let problem = KeeperPolicy.agentHelloProblem(peer: peer, claimed: pid) { return .failed(problem) }
  /// ```
  public static func agentHelloProblem(peer: Int32?, claimed: Int32) -> String? {
    guard let peer, peer == claimed else { return "the process number \(claimed) is not the process on this connection" }
    return nil
  }

  /// Why a request is refused on the connection it came on, or `nil` when
  /// the connection may ask for it.
  ///
  /// Three kinds of request exist. A hello may come from any connection that
  /// has not said one yet: it is how a connection says who it is. The requests that change the watch
  /// over the agent, or say how it ends (arm, heartbeat, disarm, goodbye,
  /// a quit with its record owed), count only on the
  /// agent's own newest connection: on any other one they would switch off
  /// the recovery of an agent that knows nothing about it, or keep a hung
  /// agent looking alive. Everything else, the displays, needs a hello first,
  /// and from the agent it also counts on its newest connection only.
  ///
  /// The other end is always a process of the same user (the socket checks
  /// that), so for the displays and the watch this is no defence against
  /// that user, who could end the keeper with a signal just as well. It keeps
  /// a confused or outdated client from changing what it does not own. What
  /// a process of the same user must never get from the keeper is the tool's
  /// permissions: see ``RestoreTarget``.
  ///
  /// - Parameters:
  ///   - request: The request.
  ///   - peer: What the keeper knows about the connection.
  ///   - agents: Which connection speaks for the agent now.
  public static func refusal(of request: KeeperRequest, from peer: KeeperPeer, agents: AgentConnections) -> String? {
    switch request {
    case .hello:
      // Once for each connection. A second hello on a connection of the
      // agent's that a newer one replaced would make the old one the
      // agent's own again: the keeper would stop watching, and the
      // heartbeats on the newer connection would no longer count.
      return peer.greeted ? "this connection has said hello already" : nil
    case .arm, .heartbeat, .disarm, .goodbye, .quitWithRecordOwed, .quitWithSomethingLeft:
      return agents.isCurrent(peer.agentConnection) ? nil : "only the agent's own connection can change the watch over the agent"
    default:
      guard peer.greeted else { return "this connection has not said hello" }
      // A connection of the agent's that a newer one replaced speaks for
      // nobody any more: what still arrives on it must not make or remove a
      // display under the agent that is connected now.
      if let own = peer.agentConnection, !agents.isCurrent(own) { return "a newer connection of the agent's has replaced this one" }
      return nil
    }
  }
}

/// What the keeper knows about one connection.
public struct KeeperPeer: Equatable, Sendable {
  /// Whether the other end said who it is.
  public var greeted = false
  /// Which of the agent's connections this is; `nil` for any other connection.
  public var agentConnection: Int?

  public init(greeted: Bool = false, agentConnection: Int? = nil) {
    self.greeted = greeted
    self.agentConnection = agentConnection
  }
}

/// Which connection speaks for the agent, on the keeper's side.
///
/// An agent that lost its connection opens a new one. The end of the old one
/// must then change nothing, and nothing that still arrives on it may count:
/// only the newest connection is the agent.
public struct AgentConnections: Equatable, Sendable {
  /// The number of the agent's newest connection; 0 before the first.
  public private(set) var newest = 0

  public init() {}

  /// Counts a connection an agent said hello on.
  ///
  /// - Returns: The number that connection has from now on.
  public mutating func register() -> Int {
    newest += 1
    return newest
  }

  /// Whether a connection is the one the agent talks on now.
  ///
  /// - Parameter connection: The connection's number; `nil` for a connection
  ///   no agent said hello on.
  public func isCurrent(_ connection: Int?) -> Bool {
    guard let connection else { return false }
    return connection == newest
  }
}

/// The private classes of macOS behind the virtual displays.
///
/// They are referenced weakly, so a macOS without them still starts the
/// tool. Whoever is about to use one asks here first: the keeper at its
/// start, the agent before it starts a keeper, and `multi-scale doctor`.
public enum PrivateDisplayAPI {
  public static let classNames = ["CGVirtualDisplay", "CGVirtualDisplayDescriptor", "CGVirtualDisplaySettings", "CGVirtualDisplayMode"]

  /// - Parameter isPresent: Whether a class of that name exists; the
  ///   Objective-C runtime by default.
  /// - Returns: The classes this macOS does not have. Empty where the tool can work.
  public static func missingClasses(isPresent: (String) -> Bool = { NSClassFromString($0) != nil }) -> [String] {
    classNames.filter { !isPresent($0) }
  }

  /// What to say when classes are missing (MS3001).
  public static func problem(missing: [String]) -> String {
    "this macOS has no virtual display API (missing: \(missing.joined(separator: ", ")))"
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
/// It touches a real display at one corner only, so the pointer cannot wander
/// onto it. Every virtual display hangs from a corner of a *real* display on
/// its own: a chain of virtual displays was tried and failed live, because
/// removing one link makes macOS rearrange the rest and their coordinates
/// change under the windows.
///
/// Which corner matters as well: if a display ever goes away with the pointer
/// on it, macOS drops the pointer on that corner. So corners with a hot-corner
/// action are avoided (decision R21).
public enum DisplayPlacement {
  /// The order in which corners are tried.
  public static let preference: [ScreenCorner] = [.bottomRight, .bottomLeft, .topRight, .topLeft]

  /// The corners virtual displays may hang from.
  ///
  /// - Returns: The corners without a hot-corner action, in order of
  ///   preference; all four when every corner has one.
  public static func corners(avoiding hot: HotCorners) -> [ScreenCorner] {
    let free = preference.filter { !hot.isHot($0) }
    return free.isEmpty ? preference : free
  }

  /// The first corner virtual displays hang from.
  public static func corner(avoiding hot: HotCorners) -> ScreenCorner {
    corners(avoiding: hot)[0]
  }

  /// Whether every corner has a hot-corner action. ``corner(avoiding:)``
  /// then had none to choose from and answered with the first of the
  /// order: the doctor report must not call that corner free.
  public static func hasNoFreeCorner(avoiding hot: HotCorners) -> Bool {
    preference.allSatisfy(hot.isHot)
  }

  /// One place a virtual display can hang from.
  public struct Place: Equatable, Sendable {
    public let corner: ScreenCorner
    /// The index, in `realDisplays`, of the display whose corner it is.
    public let host: Int
    public let hostBounds: CGRect
    /// The origin a display of the asked size takes there.
    public let origin: CGPoint
  }

  /// Every place a new virtual display could take, best first.
  ///
  /// A place is the diagonal position at a corner of a real display. It is
  /// free when the new display would touch no real display along an edge and
  /// would overlap no display at all.
  ///
  /// - Parameters:
  ///   - size: The new display's size in points.
  ///   - home: The bounds of the real display the level belongs to. Its
  ///     corners are tried first.
  ///   - realDisplays: The bounds of every real display.
  ///   - heldVirtual: The bounds of virtual displays that already exist.
  ///   - hot: The corners with a hot-corner action.
  /// - Returns: The free places. Empty when every corner is taken.
  public static func freePlaces(
    for size: CGSize, home: CGRect, realDisplays: [CGRect], heldVirtual: [CGRect], avoiding hot: HotCorners
  ) -> [Place] {
    var places: [Place] = []
    // The home display's corners come first.
    let order = realDisplays.indices.sorted { a, b in
      (realDisplays[a] == home ? 0 : 1, a) < (realDisplays[b] == home ? 0 : 1, b)
    }
    for index in order {
      let display = realDisplays[index]
      for corner in corners(avoiding: hot) {
        let origin = self.origin(for: size, at: corner, of: display)
        if isFree(CGRect(origin: origin, size: size), realDisplays: realDisplays, heldVirtual: heldVirtual) {
          places.append(Place(corner: corner, host: index, hostBounds: display, origin: origin))
        }
      }
    }
    return places
  }

  /// Whether a virtual display with the given frame is free: it touches no
  /// real display along an edge and overlaps no display at all.
  ///
  /// - Parameters:
  ///   - candidate: The frame the display would have.
  ///   - realDisplays: The bounds of every real display.
  ///   - heldVirtual: The bounds of virtual displays that already exist.
  public static func isFree(_ candidate: CGRect, realDisplays: [CGRect], heldVirtual: [CGRect] = []) -> Bool {
    // One point of contact at the corner is wanted; a shared edge is not.
    let touchesAnEdge = realDisplays.contains { real in
      let contact = candidate.insetBy(dx: -1, dy: -1).intersection(real)
      return !contact.isNull && (contact.width > 1 || contact.height > 1)
    }
    let overlaps = (realDisplays + heldVirtual).contains { $0.intersects(candidate) }
    return !touchesAnEdge && !overlaps
  }

  /// Whether a display of the given size has room at a corner of a real display.
  ///
  /// A display slot keeps its corner and takes the size of the level it
  /// carries. The corners were chosen for the display that was zoomed first.
  /// A level of a larger display is larger, and from a corner between two
  /// real displays it can reach over one of them: macOS then rearranges the
  /// displays, real ones included. So a slot is asked again for every
  /// display it is to serve.
  ///
  /// - Parameters:
  ///   - size: The size the display would get.
  ///   - corner: The corner it hangs from.
  ///   - host: The bounds of the real display whose corner it is.
  ///   - realDisplays: The bounds of every real display.
  ///
  /// ```swift
  /// DisplayPlacement.hasRoom(for: levelSize, at: .bottomRight, of: builtIn, realDisplays: [builtIn, external])
  /// ```
  public static func hasRoom(for size: CGSize, at corner: ScreenCorner, of host: CGRect, realDisplays: [CGRect]) -> Bool {
    isFree(CGRect(origin: origin(for: size, at: corner, of: host), size: size), realDisplays: realDisplays)
  }

  /// The origins of ``freePlaces(for:home:realDisplays:heldVirtual:avoiding:)``.
  public static func freeOrigins(
    for size: CGSize, home: CGRect, realDisplays: [CGRect], heldVirtual: [CGRect], avoiding hot: HotCorners
  ) -> [CGPoint] {
    freePlaces(for: size, home: home, realDisplays: realDisplays, heldVirtual: heldVirtual, avoiding: hot).map(\.origin)
  }

  /// The serial number of a slot: one corner of one real display.
  ///
  /// The tool keeps one virtual display per free corner and changes its size
  /// when a level needs it. The set of displays therefore stays the same for
  /// as long as anything is zoomed, which matters: macOS reacts to a change of
  /// the set by moving displays and windows back to places it remembers.
  ///
  /// - Parameters:
  ///   - corner: The corner the display hangs from.
  ///   - host: The index of the real display whose corner it is.
  public static func serial(corner: ScreenCorner, host: Int) -> UInt32 {
    UInt32(host % 100) * 10 + UInt32(preference.firstIndex(of: corner) ?? 0) + 1
  }

  /// The origin that puts a display diagonally at a corner of another.
  public static func origin(for size: CGSize, at corner: ScreenCorner, of display: CGRect) -> CGPoint {
    switch corner {
    case .bottomRight: return CGPoint(x: display.maxX, y: display.maxY)
    case .bottomLeft: return CGPoint(x: display.minX - size.width, y: display.maxY)
    case .topRight: return CGPoint(x: display.maxX, y: display.minY - size.height)
    case .topLeft: return CGPoint(x: display.minX - size.width, y: display.minY - size.height)
    }
  }
}
