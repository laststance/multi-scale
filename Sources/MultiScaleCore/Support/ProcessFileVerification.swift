import Foundation

/// Verification of what file a local peer process holds open.
///
/// A legacy endpoint below shared `/tmp` can collide for two long state paths.
/// The kernel's peer process number and file descriptors are evidence that the
/// listener is the process holding this installation's lock; a message field
/// cannot provide that evidence for a peer old enough not to understand it.
public enum ProcessFileVerification {
  /// Whether the peer of a connected socket holds the exact lock file open
  /// and somebody holds that file's exclusive lock.
  ///
  /// Opening the lock proves nothing: every same-user process may do that. The
  /// peer must have the lock file's current inode open, and an independent
  /// nonblocking attempt at the exclusive lock must fail because it is held.
  /// macOS has no interface that names the holder of a `flock`; a same-user
  /// pair of processes could therefore collude to have one hold the lock for
  /// the other. That collusion has no more power than locking the file in the
  /// listener itself, while merely opening it is correctly rejected.
  ///
  /// - Parameters:
  ///   - connection: The connected socket whose peer is verified.
  ///   - lockURL: The installation lock the peer must hold.
  /// - Returns: `false` for a foreign peer, an unreadable process, a replaced
  ///   lock file, or a peer without the lock; verification never fails open.
  public static func connection(_ connection: Int32, ownsLockAt lockURL: URL) -> Bool {
    guard UnixSocket.peerIsSameUser(connection), let pid = UnixSocket.peerPID(connection) else { return false }
    var current = stat()
    guard stat(lockURL.path, &current) == 0, (current.st_mode & S_IFMT) == S_IFREG else { return false }
    let device = UInt64(bitPattern: Int64(current.st_dev))
    let inode = current.st_ino
    guard process(pid, hasOpenFileWithDevice: device, inode: inode), lockIsHeld(at: lockURL, device: device, inode: inode) else { return false }
    // A replacement during the checks is not the file whose identity and lock
    // were verified. Fail closed; the next connection can verify the new one.
    var after = stat()
    guard stat(lockURL.path, &after) == 0 else { return false }
    return UInt64(bitPattern: Int64(after.st_dev)) == device && after.st_ino == inode
  }

  /// Whether a process holds a file open with a device and inode.
  ///
  /// The vnode identity is supplied by the kernel for the peer's own
  /// descriptor, so a process cannot choose it in a message. Unlike a path it
  /// also cannot be made true again by putting a new file at the old name.
  static func process(_ pid: Int32, hasOpenFileWithDevice device: UInt64, inode: UInt64) -> Bool {
    let listedSize = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, nil, 0)
    guard listedSize > 0 else { return false }
    // Files can open between sizing and reading; leave slack for them.
    let room = Int(listedSize) / MemoryLayout<proc_fdinfo>.stride + 16
    var files = [proc_fdinfo](repeating: proc_fdinfo(), count: room)
    let used = proc_pidinfo(pid, PROC_PIDLISTFDS, 0, &files, Int32(MemoryLayout<proc_fdinfo>.stride * room))
    guard used > 0 else { return false }
    for file in files.prefix(Int(used) / MemoryLayout<proc_fdinfo>.stride) where file.proc_fdtype == UInt32(PROX_FDTYPE_VNODE) {
      var information = vnode_fdinfowithpath()
      let size = proc_pidfdinfo(pid, file.proc_fd, PROC_PIDFDVNODEPATHINFO, &information, Int32(MemoryLayout<vnode_fdinfowithpath>.stride))
      guard size == Int32(MemoryLayout<vnode_fdinfowithpath>.stride) else { continue }
      let stat = information.pvip.vip_vi.vi_stat
      if UInt64(stat.vst_dev) == device && stat.vst_ino == inode { return true }
    }
    return false
  }

  /// Whether the exclusive lock of the file at `url` is held by somebody.
  ///
  /// The probe opens the very inode whose identity was checked, tries to take
  /// the lock, and lets go at once when it succeeds. `nil` and every unusual
  /// answer are treated as not verified by the caller.
  private static func lockIsHeld(at url: URL, device: UInt64, inode: UInt64) -> Bool {
    let descriptor = open(url.path, O_RDWR | O_CLOEXEC)
    guard descriptor >= 0 else { return false }
    defer { close(descriptor) }
    var opened = stat()
    guard fstat(descriptor, &opened) == 0,
      UInt64(bitPattern: Int64(opened.st_dev)) == device,
      opened.st_ino == inode
    else { return false }
    var locked = flock(descriptor, LOCK_EX | LOCK_NB)
    while locked != 0 && errno == EINTR { locked = flock(descriptor, LOCK_EX | LOCK_NB) }
    if locked == 0 {
      flock(descriptor, LOCK_UN)
      return false
    }
    return errno == EWOULDBLOCK || errno == EAGAIN
  }
}
