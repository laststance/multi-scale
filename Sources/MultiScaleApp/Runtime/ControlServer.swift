import Foundation
import MultiScaleCore

/// The agent's end of the control socket.
///
/// One JSON request and one JSON reply per connection, at most 64 KB and 5
/// seconds each, from the same user only (decision R19). A request can only
/// ask for status, zoom, restore, doctor or quit.
final class ControlServer {
  /// How long a whole request may take to arrive, and its answer to be
  /// written, in seconds.
  static let requestTimeLimit: TimeInterval = 5
  /// How many requests are answered at once. The command line sends one at
  /// a time; 32 is far more than any honest use, and few enough threads.
  static let requestLimit = 32

  /// A reply, and what is done once it is written.
  struct Answer {
    let reply: ControlReply
    /// Runs on the request's thread after the reply went to the socket, or
    /// could not: the client is gone, or did not read for five seconds. A
    /// quit ends the process here and not a fixed moment after the answer
    /// was made, which could be before it was written.
    var afterwards: (() -> Void)?
  }

  private let path: String
  private let installation: String
  private let handler: (ControlRequest) -> Answer
  /// Set by ``stop()``, read by the thread that accepts connections.
  private let stopped = Flag()
  /// The requests that are being answered right now.
  private let working = RequestSlots(limit: ControlServer.requestLimit)

  /// A flag one thread sets and another reads.
  private final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false

    var isSet: Bool {
      lock.lock()
      defer { lock.unlock() }
      return value
    }

    func set() {
      lock.lock()
      value = true
      lock.unlock()
    }
  }

  /// - Parameters:
  ///   - path: The socket path, normally ``PathLayout/agentSocketPath``.
  ///   - installation: The state-folder identity this server answers for.
  ///   - handler: Answers one request. Called on a thread of the server.
  init(path: String, installation: String, handler: @escaping (ControlRequest) -> Answer) {
    self.path = path
    self.installation = installation
    self.handler = handler
  }

  /// Starts listening. The caller holds the agent lock, so a file left at
  /// the path by an earlier process is replaced.
  ///
  /// - Throws: ``SocketError`` when the socket cannot be made.
  func start() throws {
    // The descriptor belongs to the thread below, which waits on it and
    // closes it (see ``stop()``).
    let socket = try UnixSocket.listen(at: path)
    let listener = socket.descriptor
    let ownership = socket.ownership
    let handler = self.handler
    let stopped = self.stopped
    let working = self.working
    let installation = self.installation
    Thread.detachNewThread {
      // The flag ends the loop, not a look at the listener's number: once
      // the listener is closed, that number can belong to another file.
      while !stopped.isSet {
        // The wait for a connection ends by itself once a second, so that a
        // stop is noticed. An accept on a path that is no longer there would
        // wait for ever, and the listener would never be closed.
        var waiting = pollfd(fd: listener, events: Int16(POLLIN), revents: 0)
        let ready = poll(&waiting, 1, 1000)
        // Nobody came within the second: the flag is looked at again.
        if ready == 0 { continue }
        // Interrupted: looked at again, without spinning the processor.
        if ready < 0 {
          usleep(20_000)
          continue
        }
        guard let connection = UnixSocket.accept(on: listener, timeout: 5) else {
          // A refused peer does not end the loop, and a failure that stays
          // (no descriptor left) must not spin the processor.
          usleep(20_000)
          continue
        }
        // Each request has a thread and a socket until it is answered. A
        // client that asks again and again while the engine is busy must not
        // be given more and more of them.
        guard working.enter() else {
          UnixSocket.setTimeout(Self.requestTimeLimit, on: connection)
          try? UnixSocket.send(ControlReply.failed(MSFailure(.unexpected, what: Strings.Failures.agentBusy)), on: connection)
          close(connection)
          continue
        }
        Thread.detachNewThread {
          defer {
            close(connection)
            working.leave()
          }
          // One limit for the whole request: the connection's own timeout
          // only bounds each read, and a sender that trickles its request
          // would hold this thread for hours.
          guard let request = try? UnixSocket.receive(ControlRequest.self, from: connection, within: Self.requestTimeLimit) else { return }
          // A request that names another state folder, or none, is not acted on.
          guard request.installation == installation else { return }
          // A zoom can take a moment: the answer may take as long as it takes.
          UnixSocket.setTimeout(0, on: connection)
          let answer = handler(request)
          // Writing it down may not: a client that stopped reading would
          // hold this thread until it goes away.
          UnixSocket.setTimeout(Self.requestTimeLimit, on: connection)
          try? UnixSocket.send(answer.reply, on: connection)
          answer.afterwards?()
        }
      }
      // Stopped: the thread that waited on the listener is the one that closes it.
      close(listener)
      // No other listener may take this path until the old descriptor is closed.
      withExtendedLifetime(ownership) {}
    }
  }

  /// Stops listening and removes the socket file.
  ///
  /// The file goes at once, so no client reaches a server that is on its
  /// way out. The listener is closed by the thread that waits on it, when
  /// its wait is over (a second at most): closed from here, its number
  /// could be given to another file while that thread still waits on it.
  /// Called once, at the agent's end.
  func stop() {
    stopped.set()
    unlink(path)
  }
}
