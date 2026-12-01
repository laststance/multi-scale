import Foundation

/// Verification of what file a local peer process holds open.
///
/// A legacy endpoint below shared `/tmp` can collide for two long state paths.
/// The kernel's peer process number and file descriptors are evidence that the
/// listener is the process holding this installation's lock; a message field
/// cannot provide that evidence for a peer old enough not to understand it.
public enum ProcessFileVerification {
  /// Whether the peer of a connected socket holds the exact lock file open.
  ///
  /// - Parameters:
  ///   - connection: The connected socket whose peer is verified.
  ///   - lockURL: The installation lock the peer must hold.
  /// - Returns: `false` for a foreign peer, an unreadable process, or a peer
  ///   without the lock; verification never fails open.
  public static func connection(_ connection: Int32, ownsLockAt lockURL: URL) -> Bool {
    guard UnixSocket.peerIsSameUser(connection), let pid = UnixSocket.peerPID(connection) else { return false }
    return process(pid, hasOpenFileAtPath: lockURL.path)
  }

  /// Whether a process holds a file open at a path.
  ///
  /// The vnode path is supplied by the kernel for the peer's own descriptor,
  /// so a process cannot choose it in a message. A missing or unreadable path
  /// is treated as not owned.
  static func process(_ pid: Int32, hasOpenFileAtPath path: String) -> Bool {
    let listedSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard listedSize > 0 else { return false }
    // Files can open between sizing and reading; leave slack for them.
    let room = Int(listedSize) / MemoryLayout<proc_fdinfo>.stride + 16
    var files = [proc_fdinfo](repeating: proc_fdinfo(), count: room)
    let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, Int32(MemoryLayout<proc_fdinfo>.stride * room))
    guard used > 0 else { return false }
    // Foundation does not always resolve the `/var` compatibility link that
    // the kernel reports as `/private/var`; POSIX realpath does.
    var canonicalPath: String?
    if let canonical = realpath(path, nil) {
      canonicalPath = String(cString: canonical)
      free(canonical)
    }
    for file in files.prefix(Int(used) / MemoryLayout<proc_fdinfo>.stride) where file.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
      var information = vnode_fdinfowithpath()
      let size = proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDVNODEPATHINFO, &information, Int32(MemoryLayout<vnode_fdinfowithpath>.stride))
      guard size == Int32(MemoryLayout<vnode_fdinfowithpath>.stride) else { continue }
      let openPath = withUnsafeBytes(of: information.pvip.vip_path) { bytes in
        bytes.baseAddress.map { String(cString: $0.assumingMemoryBound(to: CChar.self)) } ?? ""
      }
      if openPath == path || openPath == canonicalPath { return true }
    }
    return false
  }
}
