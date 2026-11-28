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

  /// Tries to take the lock without waiting.
  ///
  /// - Parameter url: The lock file. It is created when missing.
  /// - Returns: `nil` when another process holds the lock.
  public init?(url: URL) {
    try? FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    // Close-on-exec matters: a lock is shared with every process that inherits
    // its descriptor, so a child (the keeper) would keep the agent's lock held
    // after the agent died, and restore-only mode could never take it.
    let descriptor = open(url.path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { return nil }
    guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
      close(descriptor)
      return nil
    }
    self.descriptor = descriptor
  }

  deinit {
    flock(descriptor, LOCK_UN)
    close(descriptor)
  }
}
