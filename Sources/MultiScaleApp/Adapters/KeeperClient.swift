import Foundation
import MultiScaleCore

/// Why the keeper could not be reached.
enum KeeperClientError: Error, CustomStringConvertible {
  case notFound
  case notStarted
  case noAnswer
  case refused(String)

  var description: String {
    switch self {
    case .notFound: return "the keeper executable was not found beside the tool"
    case .notStarted: return "the keeper did not start"
    case .noAnswer: return "the keeper did not answer"
    case .refused(let reason): return reason
    }
  }
}

/// The agent's and restore-only mode's connection to the keeper process.
///
/// The keeper holds the virtual displays (decision R20). The agent keeps one
/// connection open: display requests and the heartbeat travel on it, and its
/// end tells the keeper that the agent is gone.
final class KeeperClient {
  /// How long an ordinary request waits for its answer, in seconds.
  static let replyLimit: TimeInterval = 5

  private let layout: PathLayout
  private var connection: Int32 = -1
  private let lock = NSLock()
  /// Who this client said it is, kept for a reconnect. Guarded by `lock`.
  private var role: KeeperRole?
  /// Whether the agent asked the keeper to watch its heartbeat. A new
  /// connection starts unwatched on the keeper's side, so the request is
  /// repeated after a reconnect. Guarded by `lock`.
  private var wantsWatch = false

  init(layout: PathLayout) {
    self.layout = layout
  }

  /// Whether a connection is open.
  var isConnected: Bool {
    lock.lock()
    defer { lock.unlock() }
    return connection >= 0
  }

  /// Whether a keeper runs for this client's state folder, connected to it
  /// or not.
  var keeperIsRunning: Bool { Self.isRunning(layout: layout) }

  /// Whether a keeper is running, without starting one.
  ///
  /// A keeper that answers on its socket runs. One that does not may run all
  /// the same (it has not opened the socket yet, or the connection could not
  /// be made for another reason), and it holds its lock for as long as it
  /// lives: the lock decides then. A lock that cannot be asked counts as
  /// held, because "no keeper" lets displays go.
  static func isRunning(layout: PathLayout) -> Bool {
    // A socket answer counts only through the same installation check a real
    // connection uses; a colliding legacy endpoint is not this keeper.
    if let descriptor = Self.connectToKeeper(layout: layout) {
      close(descriptor)
      return true
    }
    return FileLock.isHeld(url: layout.keeperLockURL) ?? true
  }

  /// Connects to the keeper and says who is calling.
  ///
  /// - Parameters:
  ///   - role: The agent, or restore-only mode.
  ///   - startIfNeeded: Start a keeper when none is running.
  /// - Throws: ``KeeperClientError`` when no keeper can be reached.
  func connect(role: KeeperRole, startIfNeeded: Bool) throws {
    lock.lock()
    defer { lock.unlock() }
    try open(role: role, startIfNeeded: startIfNeeded)
  }

  /// Connects to the modern endpoint first and to the endpoint of a surviving
  /// previous-version keeper second.
  static func connectToKeeper(layout: PathLayout) -> Int32? {
    for path in layout.keeperSocketPaths {
      // As with the agent endpoint: the legacy path is compatibility evidence
      // only with the installation's lock and a real socket at that path.
      let expectedVerification = path == layout.legacyKeeperSocketPath ? layout.legacyEndpointVerification(at: path, lockURL: layout.keeperLockURL) : nil
      if path == layout.legacyKeeperSocketPath, expectedVerification == nil { continue }
      guard let descriptor = try? UnixSocket.connect(to: path, timeout: 5) else { continue }
      if let expectedVerification,
        layout.legacyEndpointVerification(at: path, lockURL: layout.keeperLockURL) != expectedVerification
      {
        close(descriptor)
        continue
      }
      return descriptor
    }
    return nil
  }

  /// Opens the connection when there is none. The caller holds the lock.
  private func open(role: KeeperRole, startIfNeeded: Bool) throws {
    self.role = role
    if connection >= 0 { return }

    var descriptor = Self.connectToKeeper(layout: layout)
    if descriptor == nil {
      guard startIfNeeded else { throw KeeperClientError.notStarted }
      try startKeeper()
      // The keeper needs a moment to take its lock and listen.
      for _ in 0..<60 {
        descriptor = Self.connectToKeeper(layout: layout)
        if descriptor != nil { break }
        usleep(50_000)
      }
    }
    guard let descriptor else { throw KeeperClientError.notStarted }
    connection = descriptor

    // The hello names nobody's program: after a crash the keeper starts the
    // tool it sits beside, in the state folder it was started with.
    let greeting = try exchange(.hello(role: role, pid: getpid(), installation: layout.installationIdentifier))
    if case .failed(let reason) = greeting {
      // The keeper does not know this process: it would neither watch it nor
      // restore after it, and it answers nothing else on this connection. An
      // agent that went on would zoom without its safety net.
      close(connection)
      connection = -1
      throw KeeperClientError.refused(reason)
    }
    // The keeper does not watch a connection it has just been greeted on.
    // An agent with something zoomed says again that it wants to be watched,
    // and the connection counts only when the keeper said yes: one that is
    // open without the watch would look fine, and nobody would ask again.
    // Closed here, the next tick of the heartbeat opens it anew.
    if wantsWatch {
      guard case .ok? = try? exchange(.arm) else {
        if connection >= 0 { close(connection) }
        connection = -1
        throw KeeperClientError.noAnswer
      }
    }
  }

  /// Opens the connection again after it was lost, without starting a keeper:
  /// a new keeper would hold none of the displays. The caller holds the lock.
  private func reopen() {
    guard connection < 0, let role else { return }
    try? open(role: role, startIfNeeded: false)
  }

  /// Sends a request and waits for the answer.
  ///
  /// - Throws: ``KeeperClientError`` when the keeper is gone or refuses.
  @discardableResult
  func request(_ request: KeeperRequest) throws -> KeeperReply {
    lock.lock()
    defer { lock.unlock() }
    switch request {
    case .arm: wantsWatch = true
    case .disarm, .goodbye, .quitWithRecordOwed, .quitWithSomethingLeft: wantsWatch = false
    default: break
    }
    // A connection that was lost (a reply that came too late closes it) is
    // opened again: the keeper is still there, with the displays.
    reopen()
    // Display work can take seconds; its end is a sign of life of the engine.
    defer { EngineProgress.mark() }
    // It gets a longer limit than a question does: see ``KeeperPolicy/displayReplyLimit``.
    let slow = KeeperPolicy.changesDisplays(request) && connection >= 0
    if slow { UnixSocket.setTimeout(KeeperPolicy.displayReplyLimit, on: connection) }
    defer { if slow, connection >= 0 { UnixSocket.setTimeout(Self.replyLimit, on: connection) } }
    let reply = try exchange(request)
    if case .failed(let reason) = reply { throw KeeperClientError.refused(reason) }
    return reply
  }

  /// Opens a lost connection again and asks for the watch again, without a
  /// heartbeat. Called by ``Heartbeat`` at every tick.
  ///
  /// The keeper stops watching when the connection ends, and takes the end
  /// for the agent's. A beat opens the connection again, but a beat is sent
  /// only by an agent that is well. An agent that hangs just after its
  /// connection was lost would send none, and nobody would watch it or end
  /// it. This call needs no healthy main thread: it puts the keeper back on
  /// watch, and the silence that follows is what ends a hung agent.
  func keepWatched() {
    lock.lock()
    defer { lock.unlock() }
    // ``open(role:startIfNeeded:)`` asks for the watch when one is wanted.
    reopen()
  }

  /// Sends a heartbeat. No answer is expected.
  func beat() {
    lock.lock()
    defer { lock.unlock() }
    // Without a connection the keeper would never be watching again.
    reopen()
    guard connection >= 0 else { return }
    if (try? UnixSocket.send(KeeperRequest.heartbeat, on: connection)) == nil {
      close(connection)
      connection = -1
    }
  }

  /// Closes the connection. For the agent, call ``request(_:)`` with
  /// `.goodbye` first, or the keeper takes the end for a crash.
  func disconnect() {
    lock.lock()
    defer { lock.unlock() }
    if connection >= 0 { close(connection) }
    connection = -1
  }

  /// One request and its reply. The caller holds the lock.
  private func exchange(_ request: KeeperRequest) throws -> KeeperReply {
    guard connection >= 0 else { throw KeeperClientError.noAnswer }
    do {
      try UnixSocket.send(request, on: connection)
      return try UnixSocket.receive(KeeperReply.self, from: connection)
    } catch {
      close(connection)
      connection = -1
      throw KeeperClientError.noAnswer
    }
  }

  /// Starts the keeper in a session of its own, so that neither a signal to
  /// the agent's process group nor the agent's death takes it along.
  private func startKeeper() throws {
    // A keeper on a macOS without the private classes would only end again.
    let missing = PrivateDisplayAPI.missingClasses()
    guard missing.isEmpty else { throw KeeperClientError.refused(PrivateDisplayAPI.problem(missing: missing)) }
    guard let executable = Self.keeperExecutablePath() else { throw KeeperClientError.notFound }
    var attributes: posix_spawnattr_t?
    posix_spawnattr_init(&attributes)
    defer { posix_spawnattr_destroy(&attributes) }
    // A session of its own, and none of the agent's open files: an inherited
    // lock or socket would outlive the agent inside the keeper.
    posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT))

    var actions: posix_spawn_file_actions_t?
    posix_spawn_file_actions_init(&actions)
    defer { posix_spawn_file_actions_destroy(&actions) }
    for descriptor in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
      posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", O_RDWR, 0)
    }

    let arguments: [UnsafeMutablePointer<CChar>?] = [strdup(executable), nil]
    defer { for argument in arguments { free(argument) } }
    let environment: [UnsafeMutablePointer<CChar>?] =
      ProcessInfo.processInfo.environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
    defer { for variable in environment { free(variable) } }

    var pid: pid_t = 0
    guard posix_spawn(&pid, executable, &actions, &attributes, arguments, environment) == 0 else {
      throw KeeperClientError.notStarted
    }
    Log.info("started the keeper as process \(pid)")
    // The keeper is this process's child and can end long before it. Somebody
    // has to wait for it, or its entry stays in the process table until the
    // agent ends.
    let keeper = pid
    Thread.detachNewThread {
      var status: Int32 = 0
      while waitpid(keeper, &status, 0) == -1 && errno == EINTR {}
    }
  }

  /// The keeper executable: it sits beside the tool's own executable, in the
  /// app bundle as well as in a build folder.
  static func keeperExecutablePath() -> String? {
    let sibling = AppLocation.executableURL.deletingLastPathComponent().appendingPathComponent("multi-scale-keeper").path
    return FileManager.default.isExecutableFile(atPath: sibling) ? sibling : nil
  }
}
