import Foundation
import MultiScaleCore

/// The agent's end of the control socket.
///
/// One JSON request and one JSON reply per connection, at most 64 KB and 5
/// seconds each, from the same user only (decision R19). A request can only
/// ask for status, zoom, restore, doctor or quit.
final class ControlServer {
  private let path: String
  private let handler: (ControlRequest) -> ControlReply
  private var listener: Int32 = -1

  /// - Parameters:
  ///   - path: The socket path, normally ``PathLayout/agentSocketPath``.
  ///   - handler: Answers one request. Called on a thread of the server.
  init(path: String, handler: @escaping (ControlRequest) -> ControlReply) {
    self.path = path
    self.handler = handler
  }

  /// Starts listening. The caller holds the agent lock, so a file left at
  /// the path by an earlier process is replaced.
  ///
  /// - Throws: ``SocketError`` when the socket cannot be made.
  func start() throws {
    listener = try UnixSocket.listen(at: path)
    let listener = self.listener
    let handler = self.handler
    Thread.detachNewThread {
      while true {
        guard let connection = UnixSocket.accept(on: listener, timeout: 5) else {
          // A closed listener ends the loop; a refused peer does not.
          if fcntl(listener, F_GETFD) == -1 { return }
          // A failure that stays (no descriptor left) must not spin the processor.
          usleep(20_000)
          continue
        }
        Thread.detachNewThread {
          defer { close(connection) }
          guard let request = try? UnixSocket.receive(ControlRequest.self, from: connection) else { return }
          // A zoom can take a moment; the reply has no time limit.
          UnixSocket.setTimeout(0, on: connection)
          try? UnixSocket.send(handler(request), on: connection)
        }
      }
    }
  }

  /// Stops listening and removes the socket file.
  func stop() {
    if listener >= 0 { close(listener) }
    listener = -1
    unlink(path)
  }
}
