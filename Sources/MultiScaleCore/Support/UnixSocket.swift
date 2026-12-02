import Foundation

/// Failures of the local sockets.
public enum SocketError: Error, Equatable {
  case pathTooLong(String)
  case system(String, Int32)
  /// The other end belongs to a different user.
  case foreignPeer
  /// The folder for the socket is not a folder of this user's.
  case foreignFolder(String)
  /// Another live listener owns this socket path.
  case busy(String)
  /// A message was longer than the limit.
  case messageTooLong
  case timedOut
  case closed
}

/// Whether a folder may hold the tool's sockets.
///
/// A socket folder can be one that another account was able to make first.
/// Such a folder is refused: its owner can replace what is in
/// it. So is a link another account made, also when it leads into a folder
/// of this user's: the tool would remove and create files where that
/// account pointed it. A link this user made is followed.
public enum SocketFolderRule {
  /// - Parameters:
  ///   - entryOwner: Who owns the entry at the path itself; a link is not followed.
  ///   - targetOwner: Who owns what the path leads to.
  ///   - targetIsDirectory: Whether that is a folder.
  ///   - user: The user the tool runs as.
  public static func accepts(entryOwner: UInt32, targetOwner: UInt32, targetIsDirectory: Bool, user: UInt32) -> Bool {
    entryOwner == user && targetOwner == user && targetIsDirectory
  }

  /// Whether a folder with this mode can be written to by its group or by
  /// everybody. Such a folder is not this user's alone, whoever owns it:
  /// another account can remove the socket in it, or put one in its place.
  ///
  /// - Parameter mode: The folder's mode, as `stat` gives it.
  public static func isOpenToOthers(mode: mode_t) -> Bool {
    mode & 0o022 != 0
  }
}

/// A listening socket and the ownership lock that protects its path.
///
/// The ownership lock must stay alive until the descriptor is closed. Its file
/// sits beside the socket, outside the replaceable state folder, so a second
/// listener cannot unlink and bind the same public control path.
public struct SocketListener {
  public let descriptor: Int32
  public let ownership: FileLock
}

/// Small helpers for the two local sockets: command line to agent, and agent
/// to keeper.
///
/// Both are Unix domain sockets inside the tool's 0700 folder in the user's
/// system temporary folder, with mode 0600, and both check that the peer is
/// the same user (decision R19). The protocol
/// on each is one JSON document per line.
public enum UnixSocket {
  /// The largest message either side accepts.
  public static let maximumMessageBytes = 64 * 1024

  /// Binds and listens on a path.
  ///
  /// The caller must hold the lock that makes it the owner of the path
  /// (decision R25): a file left at the path is removed without asking.
  ///
  /// - Returns: The listening descriptor.
  /// - Throws: ``SocketError``.
  public static func listen(at path: String) throws -> SocketListener {
    var address = try makeAddress(path)
    let folder = (path as NSString).deletingLastPathComponent
    try prepareFolder(folder)
    // The ownership lock is beside the socket and outside the replaceable
    // state folder. It is taken before the path is unlinked, so a live
    // listener's socket cannot be replaced underneath it.
    guard let ownership = try FileLock.take(url: URL(fileURLWithPath: path + ".lock")) else {
      throw SocketError.busy(path)
    }
    unlink(path)
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw SocketError.system("socket", errno) }
    _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    let size = socklen_t(MemoryLayout<sockaddr_un>.size)
    let bound = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, size) }
    }
    guard bound == 0 else {
      let code = errno
      close(descriptor)
      throw SocketError.system("bind", code)
    }
    chmod(path, 0o600)
    guard Darwin.listen(descriptor, 8) == 0 else {
      let code = errno
      close(descriptor)
      throw SocketError.system("listen", code)
    }
    return SocketListener(descriptor: descriptor, ownership: ownership)
  }

  /// Creates or repairs the private folder that may hold a socket.
  private static func prepareFolder(_ folder: String) throws {
    try? FileManager.default.createDirectory(
      atPath: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // The folder must be this user's own. Under /tmp anybody can make a
    // folder first, and the owner of a folder can replace what is in it.
    // Anybody can also make a link there that leads into a folder of this
    // user's, so the entry itself is looked at as well as what it leads to.
    var entry = stat()
    var target = stat()
    guard lstat(folder, &entry) == 0, stat(folder, &target) == 0,
      SocketFolderRule.accepts(
        entryOwner: entry.st_uid, targetOwner: target.st_uid, targetIsDirectory: (target.st_mode & S_IFMT) == S_IFDIR, user: getuid())
    else {
      throw SocketError.foreignFolder(folder)
    }
    // Its own, and its own alone: a folder that the group or everybody may
    // write to lets another account remove or replace the socket in it. It
    // is this user's, so it is closed to the others here. When that cannot
    // be done, no socket is made in it.
    if SocketFolderRule.isOpenToOthers(mode: target.st_mode) {
      guard chmod(folder, 0o700) == 0 else { throw SocketError.foreignFolder(folder) }
    }
  }

  /// Connects to a listening socket.
  ///
  /// - Returns: The connected descriptor, with send and receive limits of
  ///   `timeout` seconds.
  /// - Throws: ``SocketError`` when nobody listens or the peer is another user.
  public static func connect(to path: String, timeout: TimeInterval = 5) throws -> Int32 {
    var address = try makeAddress(path)
    let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
    guard descriptor >= 0 else { throw SocketError.system("socket", errno) }
    _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    let size = socklen_t(MemoryLayout<sockaddr_un>.size)
    let connected = withUnsafePointer(to: &address) {
      $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(descriptor, $0, size) }
    }
    guard connected == 0 else {
      let code = errno
      close(descriptor)
      throw SocketError.system("connect", code)
    }
    setTimeout(timeout, on: descriptor)
    guard peerIsSameUser(descriptor) else {
      close(descriptor)
      throw SocketError.foreignPeer
    }
    return descriptor
  }

  /// Accepts one connection and checks that it comes from the same user.
  ///
  /// - Returns: The connection, or `nil` when the peer is another user or
  ///   the accept failed.
  public static func accept(on listener: Int32, timeout: TimeInterval = 5) -> Int32? {
    let descriptor = Darwin.accept(listener, nil, nil)
    guard descriptor >= 0 else { return nil }
    _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
    guard peerIsSameUser(descriptor) else {
      close(descriptor)
      return nil
    }
    if timeout > 0 { setTimeout(timeout, on: descriptor) }
    // A peer that went away must not kill the process with SIGPIPE.
    var on: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
    return descriptor
  }

  /// The process number of the other end, as the kernel knows it.
  ///
  /// A client can claim any number in a message; this one cannot be claimed.
  /// The keeper compares the two before it ever sends a signal to an agent.
  ///
  /// - Returns: The peer's process number, or `nil` when it cannot be read.
  public static func peerPID(_ descriptor: Int32) -> Int32? {
    var pid: pid_t = 0
    var size = socklen_t(MemoryLayout<pid_t>.size)
    guard getsockopt(descriptor, SOL_LOCAL, LOCAL_PEERPID, &pid, &size) == 0, pid > 0 else { return nil }
    return pid
  }

  /// Whether the process at the other end runs as this user.
  public static func peerIsSameUser(_ descriptor: Int32) -> Bool {
    var uid: uid_t = 0
    var gid: gid_t = 0
    return getpeereid(descriptor, &uid, &gid) == 0 && uid == getuid()
  }

  /// Sets how long a read or a write may block. Zero means forever.
  public static func setTimeout(_ seconds: TimeInterval, on descriptor: Int32) {
    var time = timeval(tv_sec: Int(seconds), tv_usec: Int32((seconds - floor(seconds)) * 1_000_000))
    setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
    var on: Int32 = 1
    setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
  }

  /// Writes one line.
  ///
  /// - Throws: ``SocketError`` when the peer is gone or the message is too long.
  public static func writeLine(_ data: Data, to descriptor: Int32) throws {
    // The same limit as for reading: the bytes of the message, without its line break.
    guard data.count <= maximumMessageBytes else { throw SocketError.messageTooLong }
    var message = data
    message.append(0x0A)
    try message.withUnsafeBytes { buffer in
      var offset = 0
      while offset < buffer.count {
        let written = write(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
        if written <= 0 { throw errno == EAGAIN ? SocketError.timedOut : SocketError.closed }
        offset += written
      }
    }
  }

  /// Reads one line, without its line break.
  ///
  /// - Parameters:
  ///   - descriptor: The connection.
  ///   - limit: How long the whole line may take, in seconds; `nil` for no
  ///     limit of its own. The connection's timeout bounds each single read
  ///     only: a sender that hands over a byte every few seconds would keep
  ///     its reader for hours without this.
  /// - Throws: ``SocketError/closed`` at end of file, ``SocketError/timedOut``
  ///   when a limit passes, ``SocketError/messageTooLong`` past the length limit.
  public static func readLine(from descriptor: Int32, within limit: TimeInterval? = nil) throws -> Data {
    let deadline = limit.map { ProcessInfo.processInfo.systemUptime + $0 }
    // With a limit, a read waits for what is left of it at most, and never
    // longer than the connection's own timeout. That timeout bounds each
    // single read, and can be longer than the rest of the limit, or absent:
    // a sender that goes silent after one byte would hold its reader for
    // that long. It is put back afterwards.
    let own = deadline == nil ? nil : receiveTimeout(of: descriptor)
    defer { if var own { setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &own, socklen_t(MemoryLayout<timeval>.size)) } }
    var line = Data()
    var byte: UInt8 = 0
    while true {
      if let deadline {
        let left = deadline - ProcessInfo.processInfo.systemUptime
        guard left > 0 else { throw SocketError.timedOut }
        // The connection's own limit for a read still holds when it is the
        // shorter one: a line that may take a minute does not let a silent
        // sender wait longer than the connection allows.
        var wait = left
        if let own, own.tv_sec > 0 || own.tv_usec > 0 { wait = min(left, Double(own.tv_sec) + Double(own.tv_usec) / 1_000_000) }
        // A timeout of zero would mean "no timeout": at least a microsecond.
        var time = timeval(tv_sec: Int(wait), tv_usec: max(1, Int32((wait - floor(wait)) * 1_000_000)))
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &time, socklen_t(MemoryLayout<timeval>.size))
      }
      let count = read(descriptor, &byte, 1)
      if count == 0 { throw SocketError.closed }
      if count < 0 {
        if errno == EINTR { continue }
        throw errno == EAGAIN ? SocketError.timedOut : SocketError.closed
      }
      if byte == 0x0A { return line }
      line.append(byte)
      if line.count > maximumMessageBytes { throw SocketError.messageTooLong }
    }
  }

  /// The timeout a connection has for a single read.
  private static func receiveTimeout(of descriptor: Int32) -> timeval {
    var time = timeval()
    var size = socklen_t(MemoryLayout<timeval>.size)
    getsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &time, &size)
    return time
  }

  /// Sends a value as one JSON line.
  public static func send<Message: Encodable>(_ message: Message, on descriptor: Int32) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.sortedKeys]
    try writeLine(try encoder.encode(message), to: descriptor)
  }

  /// Receives one JSON line as a value.
  ///
  /// - Parameters:
  ///   - type: The value's type.
  ///   - descriptor: The connection.
  ///   - limit: How long the whole line may take, as for ``readLine(from:within:)``.
  public static func receive<Message: Decodable>(
    _ type: Message.Type, from descriptor: Int32, within limit: TimeInterval? = nil
  ) throws -> Message {
    try JSONDecoder().decode(type, from: try readLine(from: descriptor, within: limit))
  }

  private static func makeAddress(_ path: String) throws -> sockaddr_un {
    guard path.utf8.count <= PathLayout.maximumSocketPathLength else { throw SocketError.pathTooLong(path) }
    var address = sockaddr_un()
    address.sun_family = sa_family_t(AF_UNIX)
    let capacity = MemoryLayout.size(ofValue: address.sun_path)
    withUnsafeMutablePointer(to: &address.sun_path) { pointer in
      pointer.withMemoryRebound(to: CChar.self, capacity: capacity) { destination in
        _ = strlcpy(destination, path, capacity)
      }
    }
    return address
  }
}
