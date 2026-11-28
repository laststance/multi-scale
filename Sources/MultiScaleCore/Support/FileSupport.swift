import Foundation

/// Writes a file so that a reader sees either the old content or the new one,
/// never a torn mix, even if the process dies in the middle.
public enum AtomicFile {
  /// Writes `data` to `url` through a temporary file in the same folder.
  ///
  /// The temporary file is flushed to disk before it replaces the target, so
  /// the journal survives a crash right after a write. The file gets mode 0600.
  ///
  /// - Parameters:
  ///   - data: The new content.
  ///   - url: The file to replace.
  /// - Throws: `CocoaError` or `POSIXError` when the write or the rename fails.
  public static func write(_ data: Data, to url: URL) throws {
    let directory = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let temporary = directory.appendingPathComponent(".\(url.lastPathComponent).\(UUID().uuidString).tmp")

    let descriptor = open(temporary.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    do {
      try data.withUnsafeBytes { buffer in
        var offset = 0
        // write() may accept fewer bytes than asked; loop until all are out.
        while offset < buffer.count {
          let written = Darwin.write(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
          if written < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
          offset += written
        }
      }
      // Without this the rename could survive a crash while the content does not.
      if fsync(descriptor) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      close(descriptor)
    } catch {
      close(descriptor)
      unlink(temporary.path)
      throw error
    }
    if rename(temporary.path, url.path) != 0 {
      let code = POSIXErrorCode(rawValue: errno) ?? .EIO
      unlink(temporary.path)
      throw POSIXError(code)
    }
  }
}

/// An exclusive lock on a file, held for as long as this object lives.
///
/// The agent and restore-only mode take the same lock before they touch the
/// journal or the socket file (decision R25). The kernel releases the lock
/// when the process dies, so a crash never leaves a stale lock behind.
public final class FileLock {
  private let descriptor: Int32

  private init(descriptor: Int32) {
    self.descriptor = descriptor
  }

  /// Tries to take the lock without waiting.
  ///
  /// "Another process holds it" and "the file cannot be opened" are two
  /// things. The first means that somebody is at work and this process has
  /// nothing to do. The second means that nobody can take the lock until the
  /// folder is repaired, and a caller that took it for the first would wait
  /// for a process that does not exist.
  ///
  /// - Parameter url: The lock file. It is created when missing.
  /// - Returns: The lock, or `nil` when another process holds it.
  /// - Throws: ``FileLockError`` when the file cannot be opened or created.
  ///
  /// ```swift
  /// guard let lock = try FileLock.take(url: layout.agentLockURL) else { return }  // somebody else runs
  /// ```
  public static func take(url: URL) throws -> FileLock? {
    try? FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    // Close-on-exec matters: a lock is shared with every process that inherits
    // its descriptor, so a child (the keeper) would keep the agent's lock held
    // after the agent died, and restore-only mode could never take it.
    let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else {
      let code = errno
      throw FileLockError.unavailable(path: url.path, reason: String(cString: strerror(code)))
    }
    var locked = flock(descriptor, LOCK_EX | LOCK_NB)
    // A signal can interrupt the call; that says nothing about the lock.
    while locked != 0 && errno == EINTR { locked = flock(descriptor, LOCK_EX | LOCK_NB) }
    guard locked == 0 else {
      let code = errno
      close(descriptor)
      // Only "would block" says that somebody holds it.
      if code == EWOULDBLOCK { return nil }
      throw FileLockError.unavailable(path: url.path, reason: String(cString: strerror(code)))
    }
    return FileLock(descriptor: descriptor)
  }

  deinit {
    flock(descriptor, LOCK_UN)
    close(descriptor)
  }
}

/// Why a lock could not even be tried.
public enum FileLockError: Error, Equatable, CustomStringConvertible {
  /// The lock file could not be opened or created.
  case unavailable(path: String, reason: String)

  public var description: String {
    switch self {
    case .unavailable(let path, let reason): return "the lock file \(path) could not be opened: \(reason)"
    }
  }
}

/// A log file that several processes write to.
///
/// The agent, the keeper and restore-only mode log into the same folder, and
/// the agent and restore-only mode into the same file.
public enum LogFile {
  /// The size at which a log is set aside and a new one is begun.
  public static let sizeLimit = 5 * 1024 * 1024

  /// Appends text to a log.
  ///
  /// The file is opened for appending, so a line of one process never lands
  /// on top of a line of another. A log that reached the limit is renamed to
  /// `<name>.1`, replacing the one before it: the logs of one file take at
  /// most twice the limit, however long the tool runs.
  ///
  /// - Parameters:
  ///   - text: What to append, normally one line with its line break.
  ///   - url: The log file. It is created with mode 0600 when missing.
  ///   - sizeLimit: The size, in bytes, at which the file is set aside.
  public static func append(_ text: String, to url: URL, sizeLimit: Int = sizeLimit) {
    let path = url.path
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    var info = stat()
    // A rename replaces the older log in one step.
    if stat(path, &info) == 0, Int(info.st_size) >= sizeLimit { rename(path, path + ".1") }
    let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { return }
    defer { close(descriptor) }
    // One write per call: with O_APPEND it goes to the end as a whole.
    let bytes = Array(text.utf8)
    _ = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
  }
}
