// multi-scale-keeper: holds the virtual displays and watches the agent.
//
// This process exists because of one measurement: when a virtual display goes
// away, macOS puts the windows that were on it on the first desktop, and
// Accessibility can no longer reach them. So the displays must not die with
// the agent. The keeper has no other job besides the heartbeat watch, needs no
// permission, and is kept as small as possible so that it is the process least
// likely to crash.
//
// It is started by the agent, takes one lock, listens on a socket in the tool's
// private folder, and ends by itself when it holds no display and no agent
// talks to it.

import CPrivateAPI
import CoreGraphics
import Foundation
import MultiScaleCore

/// Everything the keeper knows. Touched on the main queue only.
final class KeeperState {
  /// One held display. The display exists as long as `object` does.
  struct Held {
    let object: CGVirtualDisplay
    let serial: UInt32
    var width: Int
    var height: Int
  }

  var displays: [UInt32: Held] = [:]
  var watchdog = Watchdog()
  var agentPID: Int32?
  var agentConnected = false
  /// How the agent said that it ends. Read when its connection ends: it
  /// decides whether restore-only mode is started, and what that is told.
  var agentEnd = AgentEnd.unsaid
  /// Which connection speaks for the agent. An agent that lost its
  /// connection opens a new one, and the end of the old one must then change
  /// nothing: only the newest connection is the agent.
  var agents = AgentConnections()
  /// When the keeper last had a reason to stay alive.
  var lastBusy = ProcessInfo.processInfo.systemUptime
}

let state = KeeperState()
let layout = PathLayout.current

/// Writes one line to the keeper's log. Display identifiers and sizes only.
func log(_ message: String) {
  let formatter = ISO8601DateFormatter()
  formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
  let line = "\(formatter.string(from: Date())) keeper[\(getpid())] \(message)\n"
  LogFile.append(line, to: layout.logDirectory.appendingPathComponent("keeper.log"))
}

/// Creates HiDPI virtual displays and places them in one configuration change.
///
/// - Returns: The identifier of each display, in the order of the
///   specifications; `nil` where macOS refused.
func createDisplays(_ specs: [DisplaySpec]) -> [UInt32?] {
  var made: [(display: CGVirtualDisplay, spec: DisplaySpec)?] = []
  for spec in specs {
    let descriptor = CGVirtualDisplayDescriptor()
    descriptor.queue = DispatchQueue.main
    descriptor.name = spec.name
    // HiDPI: the backing store is twice the size in points. The limit is the
    // largest size the display will ever get, because a later size above it is refused.
    descriptor.maxPixelsWide = UInt32(spec.maxWidth * 2)
    descriptor.maxPixelsHigh = UInt32(spec.maxHeight * 2)
    // The physical size decides whether macOS treats the display as Retina:
    // below about 200 pixels per inch it starts in a 1x mode twice as large in
    // points. The size is therefore taken from the first (smallest) mode, at
    // 110 points per inch, so that every later, larger mode is denser still.
    descriptor.sizeInMillimeters = CGSize(width: Double(spec.width) * 25.4 / 110, height: Double(spec.height) * 25.4 / 110)
    descriptor.productID = VirtualDisplayIdentity.productID
    descriptor.vendorID = VirtualDisplayIdentity.vendorID
    descriptor.serialNum = spec.serial
    guard let display = CGVirtualDisplay(descriptor: descriptor),
      apply(width: spec.width, height: spec.height, refreshRate: spec.refreshRate, to: display)
    else {
      made.append(nil)
      continue
    }
    made.append((display, spec))
  }

  // The displays exist from here on, wherever macOS put them. Their places
  // are asked for in one change; when macOS refuses it, that is said in the
  // log, and the displays are kept: the agent reads every place back and
  // asks again (it never takes this process's word for a place).
  var configuration: CGDisplayConfigRef?
  let opened = CGBeginDisplayConfiguration(&configuration)
  if opened == .success {
    // A place that did not even get into the change is refused as well,
    // also when the change itself goes through for the other displays.
    var notStaged = 0
    for case (let display, let spec)? in made {
      // macOS can mirror displays that look alike. A mirrored display is no
      // screen of its own, so each one is taken out of any mirror set.
      let alone = CGConfigureDisplayMirrorOfDisplay(configuration, display.displayID, kCGNullDirectDisplay)
      let placed = CGConfigureDisplayOrigin(configuration, display.displayID, Int32(spec.originX), Int32(spec.originY))
      if alone != .success || placed != .success { notStaged += 1 }
    }
    let completed = CGCompleteDisplayConfiguration(configuration, .forSession)
    if completed != .success {
      log("macOS refused the places of the new displays (error \(completed.rawValue)); they are where macOS put them")
    } else if notStaged > 0 {
      log("macOS did not take the places of \(notStaged) of \(made.count) new displays; those are where macOS put them")
    }
  } else {
    log("the display configuration could not be opened (error \(opened.rawValue)); the new displays are where macOS put them")
  }
  for case (let display, let spec)? in made {
    state.displays[display.displayID] = KeeperState.Held(object: display, serial: spec.serial, width: spec.width, height: spec.height)
  }
  return made.map { $0?.display.displayID }
}

/// Gives a display its one mode.
func apply(width: Int, height: Int, refreshRate: Double, to display: CGVirtualDisplay) -> Bool {
  let settings = CGVirtualDisplaySettings()
  settings.hiDPI = 1
  settings.modes = [CGVirtualDisplayMode(width: UInt(width), height: UInt(height), refreshRate: refreshRate)]
  return display.apply(settings)
}

/// Answers one request. Runs on the main queue.
///
/// - Parameters:
///   - request: The request.
///   - peer: The process at the other end of the connection, as the kernel knows it.
///   - connection: What is known about the connection: whether it said hello,
///     and which of the agent's connections it is. A hello changes it.
func answer(_ request: KeeperRequest, peer: Int32?, connection: inout KeeperPeer) -> KeeperReply {
  state.lastBusy = ProcessInfo.processInfo.systemUptime
  // Numbers from the socket are checked before they are converted: a
  // conversion that fails would end this process, and with it every display.
  if let problem = KeeperPolicy.problem(with: request) {
    log("refused a request: \(problem)")
    return .failed(problem)
  }
  // The displays need a hello first, and the watch over the agent listens to
  // the agent's own connection only.
  if let refusal = KeeperPolicy.refusal(of: request, from: connection, agents: state.agents) {
    // A heartbeat comes every second: a refused one is not worth a line each.
    if request != .heartbeat { log("refused a request: \(refusal)") }
    return .failed(refusal)
  }
  switch request {
  case .hello(let role, let pid, let installation):
    if let problem = KeeperPolicy.installationProblem(received: installation, expected: layout.installationIdentifier) {
      log("refused a peer that named another state folder")
      return .failed(problem)
    }
    if role == .agent {
      // The number a silent agent is ended by must be the number of the
      // process that is really at the other end, not one a message claims.
      if let problem = KeeperPolicy.agentHelloProblem(peer: peer, claimed: pid) {
        log("refused an agent that calls itself process \(pid) on a connection from process \(peer.map(String.init) ?? "?")")
        return .failed(problem)
      }
      connection.agentConnection = state.agents.register()
      state.agentPID = pid
      state.agentConnected = true
      state.agentEnd = .unsaid
      state.watchdog.disarm()
      log("agent \(pid) connected")
    }
    connection.greeted = true
    return .ok

  case .createDisplay(let spec):
    guard let id = createDisplays([spec])[0] else {
      log("could not create a \(spec.width)x\(spec.height) display")
      return .failed("macOS refused to create a \(spec.width)x\(spec.height) virtual display")
    }
    log("created display \(id) \(spec.width)x\(spec.height) at (\(Int(spec.originX)),\(Int(spec.originY)))")
    return .display(id: id)

  case .createDisplays(let specs):
    let ids = createDisplays(specs)
    var held: [HeldDisplay] = []
    for (id, spec) in zip(ids, specs) {
      guard let id else { continue }
      held.append(HeldDisplay(id: id, serial: spec.serial, width: spec.width, height: spec.height))
      log("created display \(id) \(spec.width)x\(spec.height) at (\(Int(spec.originX)),\(Int(spec.originY)))")
    }
    guard !held.isEmpty else { return .failed("macOS refused to create any virtual display") }
    return .displays(held)

  case .resizeDisplay(let id, let width, let height, let refreshRate, let originX, let originY):
    guard var held = state.displays[id] else { return .failed("no display \(id)") }
    guard apply(width: width, height: height, refreshRate: refreshRate, to: held.object) else {
      return .failed("macOS refused the size \(width)x\(height)")
    }
    // The origin of a display that hangs from a left or top corner depends on its size.
    // The size is in force by now. A place that macOS refuses is said in the
    // log and not in the answer: the answer is about the size, and the agent
    // reads the place back after every resize.
    var configuration: CGDisplayConfigRef?
    var placed = CGBeginDisplayConfiguration(&configuration)
    if placed == .success {
      let staged = CGConfigureDisplayOrigin(configuration, id, Int32(originX), Int32(originY))
      placed = CGCompleteDisplayConfiguration(configuration, .forSession)
      // A change that goes through without the place in it placed nothing.
      if placed == .success, staged != .success { placed = staged }
    }
    held.width = width
    held.height = height
    state.displays[id] = held
    if placed == .success {
      log("resized display \(id) to \(width)x\(height) at (\(Int(originX)),\(Int(originY)))")
    } else {
      log("resized display \(id) to \(width)x\(height); macOS refused the place (\(Int(originX)),\(Int(originY))) (error \(placed.rawValue))")
    }
    return .ok

  case .placeDisplays(let origins):
    var configuration: CGDisplayConfigRef?
    guard CGBeginDisplayConfiguration(&configuration) == .success else { return .failed("the display configuration could not be opened") }
    // A place that did not get into the change is refused as well, also
    // when the change itself goes through for the other displays.
    var notStaged = 0
    for origin in origins where state.displays[origin.id] != nil {
      let alone = CGConfigureDisplayMirrorOfDisplay(configuration, origin.id, kCGNullDirectDisplay)
      let placed = CGConfigureDisplayOrigin(configuration, origin.id, Int32(origin.x), Int32(origin.y))
      if alone != .success || placed != .success { notStaged += 1 }
    }
    let completed = CGCompleteDisplayConfiguration(configuration, .forSession)
    guard completed == .success else {
      log("macOS refused the places of \(origins.count) displays (error \(completed.rawValue))")
      return .failed("macOS refused the display configuration (error \(completed.rawValue))")
    }
    guard notStaged == 0 else {
      log("macOS did not take the places of \(notStaged) of \(origins.count) displays")
      return .failed("macOS did not take the places of \(notStaged) displays")
    }
    log("placed \(origins.count) displays again")
    return .ok

  case .removeDisplay(let id):
    // The display goes away when its object does, once this pool drains.
    autoreleasepool { _ = state.displays.removeValue(forKey: id) }
    log("removed display \(id)")
    return .ok

  case .removeAllDisplays:
    autoreleasepool { state.displays.removeAll() }
    log("removed every display")
    return .ok

  case .listDisplays:
    return .displays(
      state.displays.map { HeldDisplay(id: $0.key, serial: $0.value.serial, width: $0.value.width, height: $0.value.height) }
        .sorted { $0.id < $1.id })

  case .arm:
    state.watchdog.arm(at: ProcessInfo.processInfo.systemUptime)
    return .ok

  case .heartbeat:
    state.watchdog.beat(at: ProcessInfo.processInfo.systemUptime)
    return .ok

  case .disarm:
    state.watchdog.disarm()
    return .ok

  case .goodbye:
    state.agentEnd = .goodbye
    state.watchdog.disarm()
    return .ok

  case .quitWithRecordOwed:
    // No goodbye: the displays stay and restore-only mode is started, as
    // after any end without one. It is only told that no crash happened.
    state.agentEnd = .recordOwed
    state.watchdog.disarm()
    return .ok

  case .quitWithSomethingLeft:
    // As after an end without a word, and no crash is told of.
    state.agentEnd = .somethingLeft
    state.watchdog.disarm()
    return .ok
  }
}

/// The agent's connection ended. Starts restore-only mode when it ended
/// without a goodbye while displays are held, or quit with its record owed.
///
/// - Parameter connection: Which of the agent's connections ended. The end of
///   an older one, after the agent has connected again, changes nothing: the
///   agent is alive, and its new connection is the one that is watched.
func agentDidDisconnect(connection: Int) {
  guard state.agents.isCurrent(connection) else {
    log("an earlier connection of the agent ended; the agent is still connected")
    return
  }
  state.agentConnected = false
  state.watchdog.disarm()
  let pid = state.agentPID.map(String.init) ?? "?"
  // The number belongs to a process that is gone. It may be given to another
  // process soon, and nothing may ever send a signal to that one.
  state.agentPID = nil
  guard KeeperPolicy.shouldStartRestore(after: state.agentEnd, heldDisplays: state.displays.count) else {
    log("agent \(pid) ended cleanly")
    return
  }
  switch state.agentEnd {
  case .recordOwed: log("agent \(pid) quit with its record of moved windows unwritten; starting restore-only")
  case .somethingLeft: log("agent \(pid) quit and left a window or a display; starting restore-only")
  case .unsaid, .goodbye: log("agent \(pid) ended without restoring; starting restore-only")
  }
  startRestore()
}

/// This keeper's own executable, with symbolic links resolved.
let ownExecutablePath = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath().path

/// Starts the tool in restore-only mode.
///
/// What is started is the tool this keeper sits beside, found from the
/// keeper's own place on disk: never a program a connection named, which
/// would run under the tool's permissions (see ``RestoreTarget``). An app
/// bundle is started through Launch Services, so that the new instance is
/// authorized as the app itself. A development build is started directly.
/// The state folder is this keeper's own, the one the agent started it with.
///
/// - Parameter attempt: Which try this is. A start that fails is tried again
///   twice, two seconds apart, while this keeper still holds displays and no
///   agent has taken over: nothing else would bring the windows back.
///   "Fails" is a program that cannot be started, and for an installed app
///   also an `open` that ends with a code other than 0.
///   - agents: How many agents had said hello when the first try was made;
///     `nil` for a first try. A retry is for the agent whose end asked for
///     the restore, and for no later one.
func startRestore(attempt: Int = 1, agents: Int? = nil) {
  let agents = agents ?? state.agents.newest
  let process = Process()
  let target = RestoreTarget.beside(keeperAt: ownExecutablePath)
  // One of two fixed words, chosen by what the agent said before it ended:
  // nothing a connection sends is passed on to the program that is started.
  let reason = KeeperPolicy.restoreReason(after: state.agentEnd)
  switch target {
  case .bundle(let bundle):
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    // Launch Services does not pass this process's environment on to the app:
    // a state folder of the agent's own has to be named to `open` itself.
    // By its absolute path: the app has another working directory than this process.
    let home = ProcessInfo.processInfo.environment["MULTI_SCALE_HOME"].flatMap { $0.isEmpty ? nil : $0 }
    let folder = home.map { ["--env", "MULTI_SCALE_HOME=\(PathLayout.forOverride($0).stateDirectory.path)"] } ?? []
    process.arguments = ["-n"] + folder + ["-a", bundle, "--args", "restore-only", reason]
  case .executable(let path):
    process.executableURL = URL(fileURLWithPath: path)
    process.arguments = ["restore-only", reason]
  }
  process.standardInput = FileHandle.nullDevice
  process.standardOutput = FileHandle.nullDevice
  process.standardError = FileHandle.nullDevice
  switch target {
  case .executable:
    // A development build is the keeper's own child, so its result is known:
    // exit code 0 means every window is back. If the restore could not reach
    // the keeper to say so, the displays would otherwise be held for ever.
    // Its "every window is back" is about the displays of the moment it was
    // started. An agent that said hello since has displays and windows of
    // its own, whether it is still connected or not: its end starts a
    // restore of its own.
    let agentsAtStart = state.agents.newest
    process.terminationHandler = { finished in
      // Ended by a signal — killed or crashed — nobody is left to bring the
      // windows back, and nothing it said explains itself: the restore is
      // tried again like a start that did not work. A restore that ends
      // itself, even with a code other than 0, has told the user why, and a
      // second try would say it again. The restore is written to end with
      // nothing to do when there is nothing left, so the retry of a
      // restore that had finished its work costs one pass and no more.
      if finished.terminationReason == .uncaughtSignal {
        DispatchQueue.main.async {
          retryRestoreStart(after: attempt, agents: agents, because: "restore-only was ended by signal \(finished.terminationStatus)")
        }
        return
      }
      guard finished.terminationStatus == 0 else { return }
      DispatchQueue.main.async {
        guard !state.agentConnected, !state.displays.isEmpty, state.agents.newest == agentsAtStart else { return }
        autoreleasepool { state.displays.removeAll() }
        log("restore-only ended with every window back; removed every display")
      }
    }
  case .bundle:
    // `open` only hands the app to Launch Services, and that `open` itself
    // could be started says nothing yet: when Launch Services refuses the
    // app, `open` ends with a code other than 0, and nothing else would
    // bring the windows back. Code 0 means that the app was started, not
    // that the windows are back: the displays stay until the restore itself
    // lets them go.
    process.terminationHandler = { finished in
      guard finished.terminationStatus != 0 else { return }
      DispatchQueue.main.async {
        retryRestoreStart(after: attempt, agents: agents, because: "`open` ended with code \(finished.terminationStatus)")
      }
    }
  }
  do {
    try process.run()
  } catch {
    retryRestoreStart(after: attempt, agents: agents, because: error.localizedDescription)
  }
}

/// Starts restore-only mode once more after a start that did not work, as
/// long as that still makes sense. Called by ``startRestore(attempt:)``, for
/// a program that could not be started and for an `open` that failed.
///
/// - Parameters:
///   - attempt: The try that failed, counted from 1.
///   - reason: Why it failed, for the log.
func retryRestoreStart(after attempt: Int, agents: Int, because reason: String) {
  log("could not start restore-only (try \(attempt) of \(KeeperPolicy.restoreStartTries)): \(reason)")
  // The last try: nothing is scheduled.
  guard attempt < KeeperPolicy.restoreStartTries else { return }
  DispatchQueue.main.asyncAfter(deadline: .now() + KeeperPolicy.restoreStartPause) {
    // An agent that connected meanwhile restores by itself, and a keeper
    // without displays has no window to bring back, at most a record to write.
    let again = KeeperPolicy.restoreStartIsTriedAgain(
      after: attempt, agentConnected: state.agentConnected, heldDisplays: state.displays.count, end: state.agentEnd)
    guard again else { return }
    // An agent that said hello since, whether it is still connected or
    // not, has a restore of its own: its end started one. A second one
    // beside it would work on the same windows.
    guard state.agents.newest == agents else { return }
    startRestore(attempt: attempt + 1, agents: agents)
  }
}

/// Serves one connection until it closes.
func serve(_ connection: Int32) {
  // Whether this connection said hello, and which of the agent's connections it is.
  var standing = KeeperPeer()
  let peer = UnixSocket.peerPID(connection)
  // A connection says something within five seconds of opening, or it is
  // closed: each one has a thread, and a client that connects and stays
  // silent must not keep it for ever.
  UnixSocket.setTimeout(KeeperPolicy.firstMessageLimit, on: connection)
  var limitLifted = false
  let opened = ProcessInfo.processInfo.systemUptime
  while true {
    // Until the connection has said hello, it has five seconds in all,
    // counted from its opening: not five for each read, and not five for
    // each message. A client that sends a byte now and then, or a request
    // that is refused every few seconds, must not keep the thread.
    let limit = KeeperPolicy.messageLimit(for: standing, openFor: ProcessInfo.processInfo.systemUptime - opened)
    if let limit, limit <= 0 { break }
    let received = try? UnixSocket.receive(KeeperRequest.self, from: connection, within: limit)
    guard let request = received else { break }
    var mine = standing
    let reply = DispatchQueue.main.sync { () -> KeeperReply in
      let reply = answer(request, peer: peer, connection: &mine)
      // The time the request took was this process's, and the agent could
      // send no heartbeat while it waited for the answer.
      if KeeperPolicy.answeredRequestIsASignOfLife(from: mine, agents: state.agents) {
        state.watchdog.beat(at: ProcessInfo.processInfo.systemUptime)
      }
      return reply
    }
    standing = mine
    if standing.greeted, !limitLifted {
      limitLifted = true
      // From here on a connection may stay open for hours; only the heartbeat has a rhythm.
      UnixSocket.setTimeout(0, on: connection)
    }
    // A heartbeat needs no answer; one byte a second is enough traffic.
    if request == .heartbeat { continue }
    guard (try? UnixSocket.send(reply, on: connection)) != nil else { break }
  }
  close(connection)
  if let ended = standing.agentConnection { DispatchQueue.main.async { agentDidDisconnect(connection: ended) } }
}

// MARK: Start

signal(SIGPIPE, SIG_IGN)
try? layout.ensureStateDirectory()

// The private classes are referenced weakly. On a macOS without them the
// keeper says so and ends; using one would stop it without a word.
let missingClasses = PrivateDisplayAPI.missingClasses()
guard missingClasses.isEmpty else {
  log("\(PrivateDisplayAPI.problem(missing: missingClasses)); see MS3001")
  exit(1)
}

// One keeper at a time. A second start simply ends.
let lock: FileLock
do {
  guard let taken = try FileLock.take(url: layout.keeperLockURL) else { exit(0) }
  lock = taken
} catch {
  log("could not start: \(error)")
  exit(1)
}

let listenerSocket: SocketListener
do {
  listenerSocket = try UnixSocket.listen(at: layout.keeperSocketPath)
} catch {
  log("could not listen: \(error)")
  exit(1)
}
/// The socket file as this keeper made it. If the state folder is replaced
/// while the keeper runs, the file at the same path belongs to a newer keeper
/// and must be left alone.
let ownSocket: ino_t? = {
  var info = stat()
  return stat(layout.keeperSocketPath, &info) == 0 ? info.st_ino : nil
}()
let listener = listenerSocket.descriptor
log("started")

// Accept connections off the main thread; display work happens on the main queue.
Thread.detachNewThread {
  while true {
    guard let connection = UnixSocket.accept(on: listener, timeout: 0) else {
      // A failure that stays (no descriptor left) must not spin the processor.
      usleep(20_000)
      continue
    }
    Thread.detachNewThread { serve(connection) }
  }
}

let watchdogDisabled = ProcessInfo.processInfo.environment["MULTI_SCALE_NO_WATCHDOG"] == "1"
let timer = DispatchSource.makeTimerSource(queue: .main)
timer.schedule(deadline: .now() + 1, repeating: 1)
timer.setEventHandler {
  let now = ProcessInfo.processInfo.systemUptime
  // A silent agent hangs: ending it turns the hang into the crash that is handled.
  if !watchdogDisabled, state.watchdog.isOverdue(at: now), let pid = state.agentPID {
    log("agent \(pid) was silent for \(Int(Watchdog.silenceLimit)) s; ending it")
    state.watchdog.disarm()
    kill(pid, SIGKILL)
  }
  if state.agentConnected || !state.displays.isEmpty { state.lastBusy = now }
  // Nothing held and nobody talking: the keeper is no longer needed.
  if now - state.lastBusy > 5 {
    log("idle; ending")
    // Only this keeper's own socket file is removed.
    var info = stat()
    if stat(layout.keeperSocketPath, &info) == 0, info.st_ino == ownSocket { unlink(layout.keeperSocketPath) }
    _ = lock
    _ = listenerSocket.ownership
    exit(0)
  }
}
timer.resume()

RunLoop.main.run()
