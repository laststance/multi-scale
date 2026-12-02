import Foundation

/// The state directory whose public path restore-only mode will use.
///
/// The first descriptor is pinned to the directory whose agent lock was taken,
/// so a path replacement cannot steal a write in the middle of it. Before every
/// use the public path is compared with that descriptor. When the path was
/// renamed away, or its volume came back after a forced unmount, the public
/// directory is the only one a crash helper will open. It is adopted only after
/// its lock is taken; without that lock nothing may be written there.
/// Whether an ACL qualifier is the item's owner.
///
/// macOS stores the principal as a UUID. A group is never taken for the owner:
/// even the owner's primary group can have other members. An unknown principal
/// is not owner either.
private func aclQualifierIsOwner(_ entry: acl_entry_t, owner: uid_t) -> Bool {
  guard let qualifier = acl_get_qualifier(entry) else { return false }
  var uuid: uuid_t = (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
  _ = withUnsafeMutableBytes(of: &uuid) { destination in
    memcpy(destination.baseAddress!, qualifier, MemoryLayout<uuid_t>.size)
  }
  acl_free(qualifier)
  return withUnsafeMutableBytes(of: &uuid) { bytes in
    guard let user = getpwuuid(bytes.baseAddress!.assumingMemoryBound(to: UInt8.self)) else { return false }
    return user.pointee.pw_uid == owner
  }
}

/// Whether an opened item's access list may let somebody else change it.
///
/// Entries that deny are harmless. An entry that allows is unsafe only when it
/// grants a mutating right to a principal other than the owner: an explicit
/// owner-only rule must not make a private restored folder impossible to use.
/// A list, entry, or principal that cannot be read is treated as unsafe because
/// recovery files are written with the agent's Accessibility power.
private func accessListMayLetOthersWrite(descriptor: Int32) -> Bool {
  guard let list = acl_get_fd_np(descriptor, ACL_TYPE_EXTENDED) else { return errno != ENOENT }
  defer { acl_free(UnsafeMutableRawPointer(list)) }
  let mutatingRights = UInt64(
    ACL_WRITE_DATA.rawValue | ACL_DELETE.rawValue | ACL_APPEND_DATA.rawValue | ACL_DELETE_CHILD.rawValue | ACL_WRITE_ATTRIBUTES.rawValue
      | ACL_WRITE_EXTATTRIBUTES.rawValue | ACL_WRITE_SECURITY.rawValue | ACL_CHANGE_OWNER.rawValue)
  var entry: acl_entry_t?
  var position = ACL_FIRST_ENTRY.rawValue
  while acl_get_entry(list, position, &entry) == 0 {
    position = ACL_NEXT_ENTRY.rawValue
    guard let entry else { return true }
    var kind = ACL_UNDEFINED_TAG
    guard acl_get_tag_type(entry, &kind) == 0 else { return true }
    guard kind != ACL_EXTENDED_DENY else { continue }
    guard kind == ACL_EXTENDED_ALLOW else { return true }
    var rights: acl_permset_mask_t = 0
    guard acl_get_permset_mask_np(entry, &rights) == 0 else { return true }
    guard UInt64(rights) & mutatingRights != 0 else { continue }
    guard aclQualifierIsOwner(entry, owner: getuid()) else { return true }
  }
  return false
}

/// Whether a state directory's owner and permissions keep its recovery files
/// under this user's control. The journal is acted on with this user's
/// Accessibility grant, so write access for anybody else makes the input unsafe.
private func stateDirectoryIsSafe(descriptor: Int32) -> Bool {
  var folder = stat()
  return fstat(descriptor, &folder) == 0 && (folder.st_mode & S_IFMT) == S_IFDIR && folder.st_uid == getuid()
    && (folder.st_mode & 0o022) == 0 && !accessListMayLetOthersWrite(descriptor: descriptor)
}

/// Whether the directory at a path is closed to every other account, access
/// lists included. A mode check alone misses an ACL that grants a neighbour
/// the right to replace entries, so both are examined on the opened directory.
func directoryIsClosedToOthers(atPath path: String) -> Bool {
  let descriptor = open(path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
  guard descriptor >= 0 else { return false }
  defer { close(descriptor) }
  return stateDirectoryIsSafe(descriptor: descriptor)
}

/// Whether a held lock descriptor and a name inside one directory still mean
/// the same lock file inode. A backup can replace the name while the process
/// keeps the old inode locked; the directory's identity alone proves nothing then.
private func lockFileIsCurrent(lockDescriptor: Int32, named name: String, inDirectory directory: Int32) -> Bool {
  var held = stat()
  guard fstat(lockDescriptor, &held) == 0 else { return false }
  let candidate = openat(directory, name, O_RDWR | O_CLOEXEC)
  guard candidate >= 0 else { return false }
  defer { close(candidate) }
  var named = stat()
  return fstat(candidate, &named) == 0 && held.st_dev == named.st_dev && held.st_ino == named.st_ino
}

public final class PinnedStateDirectory {
  public let url: URL
  private let lockFileName: String
  /// The lock taken in the directory the agent started with. Retaining it is
  /// what lets that directory come back without flocking the same file twice.
  private let originalLock: FileLock
  /// The directory the agent started with, kept for identity comparisons.
  private let originalDirectory: Int32
  private var descriptor: Int32
  /// The lock taken when a later public directory was adopted. The original
  /// ``FileLock`` owns its own descriptor; this one is only the rebind's.
  private var reboundLockDescriptor: Int32?
  private let accessLock = NSLock()

  /// - Parameters:
  ///   - lock: The lock whose directory is pinned first. The descriptor is duplicated, so both owners close their own copy.
  ///   - url: The state directory's public path.
  public init?(lock: FileLock, url: URL) {
    let original = lock.duplicateStateDirectory()
    guard original >= 0 else { return nil }
    let copy = lock.duplicateStateDirectory()
    guard copy >= 0 else {
      close(original)
      return nil
    }
    originalLock = lock
    originalDirectory = original
    descriptor = copy
    lockFileName = lock.fileName
    self.url = url
  }

  /// A close-on-exec copy of the descriptor that currently belongs to the
  /// public state path, or `nil` when that path cannot be owned right now.
  ///
  /// The caller owns the copy and must close it. Rebinding takes the public
  /// directory's lock first: a replacement owned by another agent is never
  /// written behind its back, and after a forced unmount the old dead lock is
  /// not mistaken for ownership.
  public func duplicateUsableFileDescriptor() -> Int32? {
    accessLock.lock()
    guard let usable = usableDescriptorLocked() else {
      accessLock.unlock()
      return nil
    }
    let copy = dup(usable)
    accessLock.unlock()
    guard copy >= 0 else { return nil }
    _ = fcntl(copy, F_SETFD, FD_CLOEXEC)
    return copy
  }

  /// The current descriptor when the public path still names it; otherwise
  /// the rebound public directory after its lock was taken. Caller holds `accessLock`.
  private func usableDescriptorLocked() -> Int32? {
    var pinned = stat()
    var named = stat()
    if fstat(descriptor, &pinned) == 0, stat(url.path, &named) == 0,
      pinned.st_dev == named.st_dev, pinned.st_ino == named.st_ino,
      (named.st_mode & S_IFMT) == S_IFDIR
    {
      // Permissions can change in place without changing either inode. A
      // descriptor issued before that point must stop being usable at once.
      guard stateDirectoryIsSafe(descriptor: descriptor) else { return nil }
      let lockIsCurrent: Bool
      if let reboundLockDescriptor {
        lockIsCurrent = lockFileIsCurrent(lockDescriptor: reboundLockDescriptor, named: lockFileName, inDirectory: descriptor)
      } else {
        lockIsCurrent = originalLock.ownsLockFile(inDirectory: descriptor)
      }
      // A backup can replace the lock file while the directory inode stays the
      // same. The old inode's lock then protects nothing at this path. If that
      // original inode returns, the lock this process already keeps is current
      // again; opening it once more would contend with itself.
      guard lockIsCurrent else {
        if originalLock.ownsLockFile(inDirectory: descriptor) {
          replaceReboundLock(with: nil)
          return descriptor
        }
        // Once the replacement is free it can be taken instead; while another
        // holder has it, this process owns nothing at the public path.
        guard let taken = takeReplacementLock(inDirectory: descriptor) else { return nil }
        replaceReboundLock(with: taken)
        return descriptor
      }
      return descriptor
    }
    return rebindLocked()
  }

  /// Opens the public state directory and takes its lock. Caller holds `accessLock`.
  private func rebindLocked() -> Int32? {
    let newDirectory = open(url.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
    guard newDirectory >= 0 else { return nil }
    var folder = stat()
    // Recovery files are acted on with this user's Accessibility grant. A
    // replacement that another local account may change is not a state folder.
    guard fstat(newDirectory, &folder) == 0, stateDirectoryIsSafe(descriptor: newDirectory) else {
      close(newDirectory)
      return nil
    }
    var original = stat()
    if fstat(originalDirectory, &original) == 0,
      original.st_dev == folder.st_dev, original.st_ino == folder.st_ino
    {
      // This process already holds the lock in that very directory. Opening
      // the same lock file again would contend with itself — but only when the
      // public name still means the inode whose lock this process holds.
      var replacementLock: Int32?
      if !originalLock.ownsLockFile(inDirectory: newDirectory) {
        // The inner file was replaced while this process was away from the
        // public path. Its new inode is a different lock, so it must be taken
        // rather than assumed. The installation-wide ownership lock is what
        // keeps another current owner from doing the same at the same time.
        guard let taken = takeReplacementLock(inDirectory: newDirectory) else {
          close(newDirectory)
          return nil
        }
        replacementLock = taken
      }
      close(descriptor)
      replaceReboundLock(with: replacementLock)
      descriptor = newDirectory
      return descriptor
    }
    guard let newLock = takeReplacementLock(inDirectory: newDirectory) else {
      close(newDirectory)
      return nil
    }
    close(descriptor)
    replaceReboundLock(with: newLock)
    descriptor = newDirectory
    return descriptor
  }

  /// Takes the lock file currently named inside a directory, without waiting.
  /// Caller holds `accessLock` and owns the returned descriptor.
  private func takeReplacementLock(inDirectory directory: Int32) -> Int32? {
    let lockDescriptor = openat(directory, lockFileName, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard lockDescriptor >= 0 else { return nil }
    var locked = flock(lockDescriptor, LOCK_EX | LOCK_NB)
    while locked != 0 && errno == EINTR { locked = flock(lockDescriptor, LOCK_EX | LOCK_NB) }
    guard locked == 0 else {
      close(lockDescriptor)
      return nil
    }
    return lockDescriptor
  }

  /// Replaces the rebound inner lock. Caller holds `accessLock`.
  private func replaceReboundLock(with newLock: Int32?) {
    if let oldLock = reboundLockDescriptor, oldLock != newLock { close(oldLock) }
    reboundLockDescriptor = newLock
  }

  /// Whether a descriptor still names the directory at the public state path.
  ///
  /// This is a check, not a rebind: a write that is already inside one directory
  /// must not move itself into a replacement halfway through.
  public func namesPublicDirectory(_ directory: Int32) -> Bool {
    var opened = stat()
    var named = stat()
    return fstat(directory, &opened) == 0 && stat(url.path, &named) == 0 && opened.st_dev == named.st_dev && opened.st_ino == named.st_ino
      && (named.st_mode & S_IFMT) == S_IFDIR
  }

  /// Whether a descriptor still names the public state directory and that
  /// directory remains private enough for recovery evidence.
  ///
  /// Mode and ACL changes keep both directory and lock inodes unchanged, so
  /// identity alone cannot confirm a write whose input the agent will trust
  /// with its Accessibility power.
  public func namesSafePublicDirectory(_ directory: Int32) -> Bool {
    // The lock is part of ownership: a backup can replace `agent.lock` while
    // the directory inode is unchanged, and whoever then takes the replacement
    // would write beside this process while the directory checks still pass.
    namesPublicDirectory(directory) && stateDirectoryIsSafe(descriptor: directory) && lockFileIsCurrentIn(directory)
  }

  /// Whether the lock file inside a directory is the inode this process holds.
  private func lockFileIsCurrentIn(_ directory: Int32) -> Bool {
    if let reboundLockDescriptor {
      return lockFileIsCurrent(lockDescriptor: reboundLockDescriptor, named: lockFileName, inDirectory: directory)
    }
    return originalLock.ownsLockFile(inDirectory: directory)
  }

  /// Runs one file operation with an owned copy of the currently usable descriptor.
  ///
  /// The copy keeps the operation in one directory even when a later use rebinds.
  ///
  /// - Throws: `POSIXError(.ENOTDIR)` when the public state directory cannot be owned.
  public func withUsableFileDescriptor<T>(_ body: (Int32) throws -> T) throws -> T {
    guard let copy = duplicateUsableFileDescriptor() else { throw POSIXError(.ENOTDIR) }
    defer { close(copy) }
    return try body(copy)
  }

  /// Proves that crash-recovery attributes can be written and read in this state directory.
  ///
  /// The journal and settings use an inode attribute to tell an interrupted
  /// atomic swap from recovery evidence. A directory that cannot store that
  /// attribute must be refused at startup, before the first save depends on it.
  ///
  /// - Parameter attributeWriter: Test seam for the one extended-attribute write.
  ///   Production passes `nil` and uses `fsetxattr`.
  /// - Throws: ``StateStorageError`` when the attribute cannot be written or read back;
  ///   `POSIXError` when the directory itself cannot be used.
  public func validateCrashRecoveryAttributes(
    attributeWriter: ((Int32, String, String) -> Int32)? = nil
  ) throws {
    try withUsableFileDescriptor { directory in
      try AtomicFile.validateCrashRecoveryAttributes(inDirectory: directory, path: url.path, attributeWriter: attributeWriter)
    }
  }

  deinit {
    close(descriptor)
    close(originalDirectory)
    if let reboundLockDescriptor { close(reboundLockDescriptor) }
  }
}

/// Why a state directory cannot safely hold recovery state.
public enum StateStorageError: Error, Equatable, CustomStringConvertible {
  /// The filesystem cannot store the extended attributes atomic recovery writes require.
  case crashRecoveryAttributesUnavailable(path: String, reason: String)

  public var description: String {
    switch self {
    case .crashRecoveryAttributesUnavailable(let path, let reason):
      return "crash-recovery attributes cannot be written in \(path): \(reason)"
    }
  }
}

/// Writes a file so that a reader sees either the old content or the new one,
/// never a torn mix, even if the process dies in the middle.
public enum AtomicFile {
  /// Writes `data` to `url` through a temporary file in the same folder.
  ///
  /// The temporary file is flushed before it replaces the target, so the
  /// journal survives a crash of the tool right after a write: a reader
  /// finds the old content or the new one. Against a crash of the system
  /// this is as good as it gets without slowing every step down, and no
  /// promise: the folder's new entry is flushed too, and a failure of that
  /// flush is not reported. The file gets mode 0600.
  ///
  /// The flush is `fsync`, which hands the data to the drive but does not
  /// make the drive write its own cache. Only `F_FULLFSYNC` does that, and
  /// it was measured at 5 ms a write and up to 31 ms (2026-11-29, internal
  /// SSD; `fsync`: 0.03 ms), several times in every zoom step. A power cut
  /// in that last moment can therefore lose the newest write. It also ends
  /// the session and every virtual display with it, so no window is left
  /// where nobody can reach it: what can be lost is a record that gives a
  /// window of a relaunched app its size back.
  ///
  /// The folder is not made here: the journal's folder is created when its
  /// lock is taken. Making it again in the write would put the record into a
  /// replacement folder after the locked one was renamed away, while the lock
  /// and the record stayed behind.
  ///
  /// - Parameters:
  ///   - data: The new content.
  ///   - url: The file to replace.
  /// - Throws: `CocoaError` or `POSIXError` when the write or the rename fails.
  public static func write(_ data: Data, to url: URL) throws {
    let directory = url.deletingLastPathComponent()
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
    // The new name is in the folder's own data, which has to reach the drive
    // too: without it a crash of the system right after the rename can bring
    // the old file back, or none. A failure here is not a failure of the
    // write: every reader has the new file already, and only its surviving
    // such a crash in the next moment is not certain.
    let folder = open(directory.path, O_RDONLY | O_CLOEXEC)
    if folder >= 0 {
      fsync(folder)
      close(folder)
    }
  }
}

extension AtomicFile {
  /// ``AtomicFile/write(_:to:)`` inside an already pinned directory.
  ///
  /// The temporary file and the rename never leave the directory whose lock
  /// owns the journal, even when the directory's former path now names a replacement.
  public static func write(
    _ data: Data, named name: String, inDirectory directory: Int32,
    ownershipIsCurrent: ((Int32) -> Bool)? = nil
  ) throws {
    let temporary = ".\(name).\(UUID().uuidString).tmp"
    let descriptor = openat(directory, temporary, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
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
      unlinkat(directory, temporary, 0)
      throw error
    }
    if renameat(directory, temporary, directory, name) != 0 {
      let code = POSIXErrorCode(rawValue: errno) ?? .EIO
      unlinkat(directory, temporary, 0)
      throw POSIXError(code)
    }
    // The pinned directory itself is flushed: its new name reaches the drive too.
    if fsync(directory) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    // The rename may have landed in a directory whose public name was moved
    // away while the write was in progress. Those bytes are harmless there,
    // but the write is not evidence a crash helper can find them.
    if let ownershipIsCurrent, !ownershipIsCurrent(directory) { throw POSIXError(.ENOTDIR) }
  }

  /// Proves one small extended attribute round trip inside a pinned directory.
  ///
  /// The probe writes only a hidden file and unlinks it before returning. It is
  /// called when a state directory is accepted, so a filesystem that rejects
  /// attributes fails startup instead of every later journal and settings save.
  ///
  /// - Parameters:
  ///   - directory: The pinned state directory.
  ///   - attributeWriter: Test seam for the one attribute write. Production uses `fsetxattr`.
  /// - Throws: `POSIXError` when the probe file or the attribute round trip fails.
  static func validateCrashRecoveryAttributes(
    inDirectory directory: Int32, path: String,
    attributeWriter: ((Int32, String, String) -> Int32)? = nil
  ) throws {
    let writer =
      attributeWriter ?? { descriptor, name, value in
        name.withCString { attribute in
          value.withCString { bytes in
            fsetxattr(descriptor, attribute, bytes, strlen(bytes), 0, 0)
          }
        }
      }
    let probe = ".multi-scale-xattr-probe-\(UUID().uuidString)"
    let descriptor = openat(directory, probe, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    defer {
      close(descriptor)
      unlinkat(directory, probe, 0)
    }
    let value = "probe"
    guard writer(descriptor, inflightXattrName, value) == 0 else {
      throw StateStorageError.crashRecoveryAttributesUnavailable(
        path: path, reason: String(cString: strerror(errno)))
    }
    var bytes = [CChar](repeating: 0, count: 16)
    let count = inflightXattrName.withCString { fgetxattr(descriptor, $0, &bytes, bytes.count, 0, 0) }
    guard count >= 0 else {
      throw StateStorageError.crashRecoveryAttributesUnavailable(
        path: path, reason: String(cString: strerror(errno)))
    }
    let readBack = bytes.prefix(count).map { UInt8(bitPattern: $0) }
    guard readBack == Array(value.utf8) else {
      throw StateStorageError.crashRecoveryAttributesUnavailable(path: path, reason: "the attribute did not round-trip")
    }
  }

  /// Writes inside a pinned directory while capturing the exact file the write displaces.
  ///
  /// An atomic swap turns the target into the temporary name instead of deleting it.
  /// The caller can then decide whether that exact file has to be kept: a backup can
  /// replace the target after it was inspected, and compare-then-write cannot see that.
  ///
  /// - Parameter displaced: Called with the temporary name when a target was swapped out.
  ///   Return whether the file was consumed or deliberately left in place; otherwise it is removed.
  static func writeCapturingDisplaced(
    _ data: Data, named name: String, inDirectory directory: Int32,
    ownershipIsCurrent: ((Int32) -> Bool)? = nil,
    temporaryName: String? = nil,
    predecessorDigest: String? = nil,
    recoveryVisibleCaptures: Bool = false,
    beforeExclusiveCreate: (() -> Void)? = nil,
    onExclusiveCreate: (() -> Void)? = nil,
    displaced: (String) throws -> Bool
  ) throws {
    let temporary = temporaryName ?? ".\(name).\(UUID().uuidString).tmp"
    // A visible recovery name is never created before its inode is marked. The
    // write starts under a hidden name; only the fully marked inode receives the
    // recovery-visible name immediately before the atomic swap.
    let staging = temporaryName.map { ".\($0).staged" } ?? temporary
    var stagedIsVisible = staging == temporary
    let descriptor = openat(directory, staging, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    do {
      // The inode, not merely its current name, says that this write has not
      // committed. RENAME_SWAP exchanges the name onto the displaced inode, so
      // a matching value after a crash means a staged write rather than evidence.
      let marked = temporary.withCString { fsetxattr(descriptor, Self.inflightXattrName, $0, strlen($0), 0, 0) }
      guard marked == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      if let predecessorDigest {
        let predecessorMarked = predecessorDigest.withCString { fsetxattr(descriptor, Self.predecessorXattrName, $0, strlen($0), 0, 0) }
        guard predecessorMarked == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      }
      try data.withUnsafeBytes { buffer in
        var offset = 0
        // write() may accept fewer bytes than asked; loop until all are out.
        while offset < buffer.count {
          let written = Darwin.write(descriptor, buffer.baseAddress!.advanced(by: offset), buffer.count - offset)
          if written < 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
          offset += written
        }
      }
      if fsync(descriptor) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
      close(descriptor)
    } catch {
      close(descriptor)
      unlinkat(directory, stagedIsVisible ? temporary : staging, 0)
      throw error
    }

    // Ownership is part of the compare-then-write contract too: a directory
    // that is no longer current must not even reach the atomic swap.
    if let ownershipIsCurrent, !ownershipIsCurrent(directory) {
      unlinkat(directory, stagedIsVisible ? temporary : staging, 0)
      throw POSIXError(.ENOTDIR)
    }

    if staging != temporary {
      guard renameat(directory, staging, directory, temporary) == 0 else {
        let code = POSIXErrorCode(rawValue: errno) ?? .EIO
        unlinkat(directory, staging, 0)
        throw POSIXError(code)
      }
      stagedIsVisible = true
    }

    if renameatx_np(directory, temporary, directory, name, UInt32(RENAME_SWAP)) == 0 {
      // The exact displaced file is now ours at the temporary name. Its inode
      // identity is taken before the callback: what the callback judges is
      // this inode, so only this inode may be deleted afterwards.
      var displacedStat = stat()
      let displacedKnown = fstatat(directory, temporary, &displacedStat, 0) == 0
      let consumed = try displaced(temporary)
      if !consumed {
        // Capture before deletion: a backup or sync can replace the name
        // between the callback's look and the unlink, and the replacement
        // must never be deleted by this hand. The rename takes whatever the
        // name holds now; only the very inode the callback turned away is
        // unlinked, anything else goes back.
        // A capture of journal evidence stays where recovery scans, whatever
        // happens next; anything else keeps a hidden name either way.
        let capture =
          recoveryVisibleCaptures
          ? "journal.displaced-reclaim-\(UUID().uuidString).json"
          : ".reclaim-\(UUID().uuidString).tmp"
        if renameat(directory, temporary, directory, capture) == 0 {
          var captured = stat()
          // Device and inode alone cannot exclude a writer that had the file
          // open all along and writes in place: the inode is the same, but its
          // content is not what the callback judged. Size and the change times
          // move with every such write, so their match is what proves the
          // bytes deleted are the bytes read.
          let same =
            displacedKnown && fstatat(directory, capture, &captured, 0) == 0
            && captured.st_dev == displacedStat.st_dev && captured.st_ino == displacedStat.st_ino
            && captured.st_size == displacedStat.st_size
            && captured.st_mtimespec.tv_sec == displacedStat.st_mtimespec.tv_sec
            && captured.st_mtimespec.tv_nsec == displacedStat.st_mtimespec.tv_nsec
            && captured.st_ctimespec.tv_sec == displacedStat.st_ctimespec.tv_sec
            && captured.st_ctimespec.tv_nsec == displacedStat.st_ctimespec.tv_nsec
          if same {
            unlinkat(directory, capture, 0)
          } else {
            _ = renameatx_np(directory, capture, directory, temporary, UInt32(RENAME_EXCL))
          }
        }
      }
    } else {
      let firstError = errno
      guard firstError == ENOENT else {
        unlinkat(directory, temporary, 0)
        throw POSIXError(POSIXErrorCode(rawValue: firstError) ?? .EIO)
      }
      // No target was there for the swap. Never overwrite one that arrives meanwhile.
      beforeExclusiveCreate?()
      guard renameatx_np(directory, temporary, directory, name, UInt32(RENAME_EXCL)) == 0 else {
        let code = POSIXErrorCode(rawValue: errno) ?? .EIO
        unlinkat(directory, temporary, 0)
        throw POSIXError(code)
      }
      // The swap found no target: a caller that read a file before writing
      // needs to know the file meanwhile disappeared — a deletion is an edit.
      onExclusiveCreate?()
    }
    if fsync(directory) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    if let ownershipIsCurrent, !ownershipIsCurrent(directory) { throw POSIXError(.ENOTDIR) }
  }

  /// Removes the hidden staging files of writes that never committed.
  ///
  /// A staged or temporary file only exists while a write is in flight, and
  /// the caller holds the installation lock, so no write can be in flight:
  /// every such file is the remains of a process that exited mid-write. They
  /// are never recovery evidence — the recovery-visible name appears only
  /// after the staging rename — so they are reclaimed here rather than
  /// accumulating private journal copies on the state volume.
  public static func reclaimInterruptedWrites(inDirectory directory: Int32) {
    let copy = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard copy >= 0 else { return }
    guard let stream = fdopendir(copy) else {
      close(copy)
      return
    }
    defer { closedir(stream) }
    var names: [String] = []
    while true {
      errno = 0
      guard let entry = readdir(stream) else { break }
      var bytes = entry.pointee.d_name
      let name = withUnsafeBytes(of: &bytes) { raw -> String in
        String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
      }
      guard interruptedWriteDebris(name, inDirectory: directory) else { continue }
      names.append(name)
    }
    var reclaimed = false
    for name in names {
      // Capture before deletion: the check above read an inode that a backup
      // restoring into this folder can since have replaced at the same name.
      // The rename takes whatever the name holds now; only a capture whose own
      // mark still proves it is this interrupted write is unlinked. Anything
      // else goes back to its name, or keeps a recovery-visible one, so a
      // restored record is never deleted by this hand.
      // The capture name is always recovery-visible: a crash anywhere in
      // this sweep must never leave a captured journal copy where the scan
      // cannot see it. What proves to be debris is unlinked within a line of
      // the rename, and what proves nothing is never deleted either way.
      let quarantine = "journal.displaced-reclaim-\(UUID().uuidString).json"
      // Mark before the capture: no legitimate write is ever staged under a
      // capture name, so this mark — written by this hand, onto this inode —
      // is proof a later launch can still read after any crash, wherever the
      // interrupted write sits by then. A foreign replacement at either name
      // never carries it.
      let descriptor = openat(directory, name, O_RDWR | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
      guard descriptor >= 0 else { continue }
      // The enumeration read its inode and closed it, so the name can hold a
      // replacement — a committed journal — by now. Only this descriptor's own
      // inode can be stamped, and only when the proof is read back from this
      // very descriptor: a birth mark naming this interruption, or the stamp
      // of a sweep that verified it before. Anything else is left unmarked,
      // so an innocent file can never carry the signature into a later sweep.
      var proof = [CChar](repeating: 0, count: 4096)
      let proofCount = Self.inflightXattrName.withCString { fgetxattr(descriptor, $0, &proof, proof.count, 0, 0) }
      let birthMark = proofCount > 0 ? String(cString: proof.prefix(proofCount) + [0]) : ""
      let birthProven = birthMark == name || (name.hasPrefix(".") && name == "." + birthMark + ".staged")
      let alreadyStamped = Self.reclaimXattrName.withCString { fgetxattr(descriptor, $0, nil, 0, 0, 0) } > 0
      guard birthProven || alreadyStamped else {
        close(descriptor)
        continue
      }
      // The stamp rides on a second attribute so the inode's own birth mark —
      // the proof this is the interrupted write the check read — survives for
      // the verification after the capture.
      let stamped =
        alreadyStamped
        || quarantine.withCString { fsetxattr(descriptor, Self.reclaimXattrName, $0, strlen($0), 0, 0) } == 0
      close(descriptor)
      guard stamped, renameat(directory, name, directory, quarantine) == 0 else { continue }
      if interruptedWriteDebris(name, inDirectory: directory, capturedAs: quarantine, reclaimStampedAs: quarantine) {
        unlinkat(directory, quarantine, 0)
        reclaimed = true
      } else {
        // Not this write's debris: put it back. When the name is taken again
        // the capture keeps its quarantine name — visible ones still scan as
        // evidence — but it is never deleted by this hand.
        _ = renameatx_np(directory, quarantine, directory, name, UInt32(RENAME_EXCL))
      }
    }
    if reclaimed { fsync(directory) }
  }

  /// Whether a name in the state folder is the remains of a write that never
  /// committed — never somebody else's file that merely looks like one.
  ///
  /// The proof is the inode's own mark, not the name: every capturing write
  /// stamps its staged inode with the recovery name the write is for. A file
  /// that still sits at exactly that name never finished its swap, and a
  /// hidden `.staged` file is the same write one rename earlier. Anything
  /// without the mark — a user's `.draft.tmp`, a backup's copy — is left alone.
  private static func interruptedWriteDebris(
    _ name: String, inDirectory directory: Int32, capturedAs capture: String? = nil, reclaimStampedAs stamp: String? = nil
  ) -> Bool {
    guard name != ".", name != ".." else { return false }
    // O_NONBLOCK: a FIFO at this name would otherwise hold the open — and
    // with it the whole startup — for a writer that never comes.
    let descriptor = openat(directory, capture ?? name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
    guard descriptor >= 0 else { return false }
    defer { close(descriptor) }
    var entry = stat()
    guard fstat(descriptor, &entry) == 0, (entry.st_mode & S_IFMT) == S_IFREG else { return false }
    let count = inflightXattrName.withCString { fgetxattr(descriptor, $0, nil, 0, 0, 0) }
    guard count > 0, count < 4096 else { return false }
    var bytes = [CChar](repeating: 0, count: count)
    let read = inflightXattrName.withCString { fgetxattr(descriptor, $0, &bytes, bytes.count, 0, 0) }
    guard read == count else { return false }
    let marked = String(cString: bytes + [0])
    // A capture name is only ever written by the reclaim sweep itself, onto
    // the inode it is about to remove: a reclaim stamp is the sweep's own
    // signature, and debris once stamped stays debris however a crash left
    // it — no legitimate write ever carries one.
    let birthProven = marked == name || (name.hasPrefix(".") && name == "." + marked + ".staged")
    if let stamp {
      var stampBytes = [CChar](repeating: 0, count: 4096)
      let stampCount = reclaimXattrName.withCString { fgetxattr(descriptor, $0, &stampBytes, stampBytes.count, 0, 0) }
      guard stampCount > 0 else { return birthProven }
      let stamped = String(cString: stampBytes.prefix(stampCount) + [0])
      // A stamp this sweep just wrote can sit on a foreign replacement, so it
      // is proof only together with the birth mark; one written by an earlier
      // sweep — it names a capture this sweep never made — is proof by itself,
      // because the sweep only ever stamps what already verified as debris.
      return birthProven || stamped != stamp
    }
    if xattrPresent(named: reclaimXattrName, on: descriptor) { return true }
    // A visible file at its marked name never reached the swap; a hidden
    // `.staged` file is the same write before its recovery-visible rename.
    return marked == name || (name.hasPrefix(".") && name == "." + marked + ".staged")
  }

  /// Reads one small state file inside a pinned directory.
  public static func data(named name: String, inDirectory directory: Int32) throws -> Data {
    guard let data = try dataIfPresent(named: name, inDirectory: directory) else {
      throw POSIXError(.ENOENT)
    }
    return data
  }

  /// Extended attribute that marks an inode as a write that has not committed.
  static let inflightXattrName = "com.multiscale.inflight"
  static let reclaimXattrName = "com.multiscale.reclaim"

  private static func xattrPresent(named attribute: String, on descriptor: Int32) -> Bool {
    attribute.withCString { fgetxattr(descriptor, $0, nil, 0, 0, 0) } > 0
  }
  /// Extended attribute that records which exact predecessor bytes a committed write superseded.
  static let predecessorXattrName = "com.multiscale.replaces"

  /// The most a journal or settings file may hold. These files name windows,
  /// displays and a handful of preferences; a larger file is damage, not state.
  static let maximumStateFileBytes = 1_048_576
  /// The most recovery may read to rescue a valid journal written before the
  /// writer enforced the ceiling. This is not the normal input ceiling.
  static let maximumRecoverableStateFileBytes = 16 * 1_048_576

  /// A regular state file as the filesystem knows it, compact enough to keep
  /// when the file itself is too large to read.
  struct FileIdentity: Hashable {
    let device: UInt64
    let inode: UInt64
    let size: Int64
  }

  /// Identifies one regular state file inside a pinned directory without reading it.
  ///
  /// The same ownership checks as a read apply: a file another account can
  /// choose is not recovery input, however large or small it is.
  static func regularFileIdentityIfPresent(named name: String, inDirectory directory: Int32) throws -> FileIdentity? {
    let descriptor = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
    guard descriptor >= 0 else {
      if errno == ENOENT { return nil }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { close(descriptor) }
    var information = stat()
    guard fstat(descriptor, &information) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    guard information.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
    guard information.st_uid == getuid(), (information.st_mode & 0o022) == 0,
      !accessListMayLetOthersWrite(descriptor: descriptor)
    else { throw POSIXError(.EPERM) }
    return FileIdentity(device: UInt64(bitPattern: Int64(information.st_dev)), inode: information.st_ino, size: information.st_size)
  }

  /// Reads one small state file inside a pinned directory, or answers `nil` when no such file is there.
  public static func dataIfPresent(named name: String, inDirectory directory: Int32) throws -> Data? {
    try dataIfPresent(named: name, inDirectory: directory, maximumBytes: maximumStateFileBytes)
  }

  /// Reads enough of a state file to rescue a valid journal written before the
  /// writer enforced the ceiling. Damage is still bounded, just not mistaken
  /// for unrecoverable only because an affected writer made it validly large.
  static func recoveryDataIfPresent(named name: String, inDirectory directory: Int32) throws -> Data? {
    try dataIfPresent(named: name, inDirectory: directory, maximumBytes: maximumRecoverableStateFileBytes)
  }

  private static func dataIfPresent(named name: String, inDirectory directory: Int32, maximumBytes: Int) throws -> Data? {
    // Nonblocking first: a pipe with no writer must never suspend the agent
    // while it holds the state lock. The descriptor itself is then checked:
    // whatever the name does later cannot turn this input into another file.
    let descriptor = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
    guard descriptor >= 0 else {
      if errno == ENOENT { return nil }
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    defer { close(descriptor) }
    var information = stat()
    guard fstat(descriptor, &information) == 0 else {
      throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
    guard information.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
    // Recovery input is acted on with this user's Accessibility grant. Its owner,
    // mode, and access list must not let another account choose those bytes.
    guard information.st_uid == getuid(), (information.st_mode & 0o022) == 0,
      !accessListMayLetOthersWrite(descriptor: descriptor)
    else { throw POSIXError(.EPERM) }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 16_384)
    // A disconnected volume can make FileHandle raise an Objective-C exception that Swift cannot catch.
    while true {
      let count = Darwin.read(descriptor, &buffer, buffer.count)
      if count > 0 {
        data.append(contentsOf: buffer.prefix(count))
        // Even a regular file can be endless damage: state input has a hard ceiling.
        if data.count > maximumBytes { throw POSIXError(.EFBIG) }
      } else if count == 0 {
        return data
      } else if errno != EINTR {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
    }
  }
}

/// An exclusive lock on a file, held for as long as this object lives.
///
/// The agent and restore-only mode take the same lock before they touch the
/// journal or the socket file (decision R25). The kernel releases the lock
/// when the process dies, so a crash never leaves a stale lock behind.
public final class FileLock {
  /// The lock file's name inside its state directory.
  public let fileName: String
  private let descriptor: Int32
  /// The directory this lock file was opened in. Keeping it open keeps the
  /// lock, the journal and the settings tied to the same directory even when
  /// its name is later given to a replacement.
  private let directoryDescriptor: Int32
  /// An installation-wide lock outside the replaceable state folder. Unlike
  /// the inner lock file, a backup cannot replace it together with that folder.
  private let ownershipDescriptor: Int32?

  private init(fileName: String, descriptor: Int32, directoryDescriptor: Int32, ownershipDescriptor: Int32?) {
    self.fileName = fileName
    self.descriptor = descriptor
    self.directoryDescriptor = directoryDescriptor
    self.ownershipDescriptor = ownershipDescriptor
  }

  /// Tries to take the lock without waiting.
  ///
  /// "Another process holds it" and "the file cannot be opened" are two
  /// things. The first means that somebody is at work and this process has
  /// nothing to do. The second means that nobody can take the lock until the
  /// folder is repaired, and a caller that took it for the first would wait
  /// for a process that does not exist.
  ///
  /// - Parameters:
  ///   - url: The lock file. It is created when missing.
  ///   - ownershipLockURL: An additional lock outside the state folder, for the
  ///     one ownership decision that must survive restoration of that folder.
  /// - Returns: The lock, or `nil` when another process holds it.
  /// - Throws: ``FileLockError`` when the file cannot be opened or created.
  ///
  /// ```swift
  /// guard let lock = try FileLock.take(url: layout.agentLockURL) else { return }  // somebody else runs
  /// ```
  public static func take(url: URL, ownershipLockURL: URL? = nil) throws -> FileLock? {
    var ownershipDescriptor: Int32?
    var keepOwnership = false
    defer {
      if !keepOwnership, let ownershipDescriptor {
        flock(ownershipDescriptor, LOCK_UN)
        close(ownershipDescriptor)
      }
    }
    if let ownershipLockURL {
      try? FileManager.default.createDirectory(
        at: ownershipLockURL.deletingLastPathComponent(), withIntermediateDirectories: true,
        attributes: [.posixPermissions: 0o700])
      let ownership = open(ownershipLockURL.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
      guard ownership >= 0 else {
        let code = errno
        throw FileLockError.unavailable(path: ownershipLockURL.path, reason: String(cString: strerror(code)))
      }
      ownershipDescriptor = ownership
      var ownershipLocked = flock(ownership, LOCK_EX | LOCK_NB)
      while ownershipLocked != 0 && errno == EINTR { ownershipLocked = flock(ownership, LOCK_EX | LOCK_NB) }
      guard ownershipLocked == 0 else {
        let code = errno
        if code == EWOULDBLOCK { return nil }
        throw FileLockError.unavailable(path: ownershipLockURL.path, reason: String(cString: strerror(code)))
      }
    }
    try? FileManager.default.createDirectory(
      at: url.deletingLastPathComponent(), withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    // Close-on-exec matters: a lock is shared with every process that inherits
    // its descriptor, so a child (the keeper) would keep the agent's lock held
    // after the agent died, and restore-only mode could never take it.
    let directory = url.deletingLastPathComponent()
    let directoryDescriptor = open(directory.path, O_RDONLY | O_CLOEXEC | O_DIRECTORY)
    guard directoryDescriptor >= 0 else {
      let code = errno
      throw FileLockError.unavailable(path: url.path, reason: String(cString: strerror(code)))
    }
    guard stateDirectoryIsSafe(descriptor: directoryDescriptor) else {
      close(directoryDescriptor)
      throw FileLockError.unavailable(path: url.path, reason: "the state folder is not private to this user")
    }
    // openat, not the full path: the lock is in this very directory also when
    // the path is made to name another directory a moment later.
    let descriptor = openat(directoryDescriptor, url.lastPathComponent, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else {
      let code = errno
      close(directoryDescriptor)
      throw FileLockError.unavailable(path: url.path, reason: String(cString: strerror(code)))
    }
    var locked = flock(descriptor, LOCK_EX | LOCK_NB)
    // A signal can interrupt the call; that says nothing about the lock.
    while locked != 0 && errno == EINTR { locked = flock(descriptor, LOCK_EX | LOCK_NB) }
    guard locked == 0 else {
      let code = errno
      close(descriptor)
      close(directoryDescriptor)
      // Only "would block" says that somebody holds it.
      if code == EWOULDBLOCK { return nil }
      throw FileLockError.unavailable(path: url.path, reason: String(cString: strerror(code)))
    }
    keepOwnership = true
    return FileLock(
      fileName: url.lastPathComponent, descriptor: descriptor, directoryDescriptor: directoryDescriptor,
      ownershipDescriptor: ownershipDescriptor)
  }

  /// Whether the lock file's name in this directory still means the inode this lock holds.
  func ownsLockFile(inDirectory directory: Int32) -> Bool {
    lockFileIsCurrent(lockDescriptor: descriptor, named: fileName, inDirectory: directory)
  }

  /// A close-on-exec copy of the pinned state directory's descriptor.
  ///
  /// The caller owns the copy and must close it. The lock keeps its own copy
  /// for as long as it is held.
  public func duplicateStateDirectory() -> Int32 {
    let copy = dup(directoryDescriptor)
    if copy >= 0 { _ = fcntl(copy, F_SETFD, FD_CLOEXEC) }
    return copy
  }

  deinit {
    flock(descriptor, LOCK_UN)
    close(descriptor)
    close(directoryDescriptor)
    if let ownershipDescriptor {
      flock(ownershipDescriptor, LOCK_UN)
      close(ownershipDescriptor)
    }
  }

  /// Whether some process holds a lock, without keeping it.
  ///
  /// A process that holds its lock is alive, also when it does not answer on
  /// its socket: this is the question "does a keeper run" when the socket
  /// said nothing. The lock is taken for an instant to find out, so it is
  /// asked only when the answer matters.
  ///
  /// - Parameter url: The lock file. It is not created.
  /// - Returns: `false` when nobody holds it or the file does not exist,
  ///   `nil` when the file is there and could not be asked.
  ///
  /// ```swift
  /// let keeperRuns = FileLock.isHeld(url: layout.keeperLockURL) ?? true
  /// ```
  public static func isHeld(url: URL) -> Bool? {
    // The query never writes, so a lock file a backup restored read-only still
    // answers. It never waits either: a FIFO at the path would otherwise hold
    // this open forever, and only a regular file can hold an flock at all.
    let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
    guard descriptor >= 0 else {
      // No lock file: nobody ever took the lock.
      return errno == ENOENT ? false : nil
    }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG else { return nil }
    // `F_GETLK` asks without taking the lock. A probe must never keep a
    // starting agent or keeper out, even for an instant.
    var query = Darwin.flock()
    query.l_type = Int16(F_WRLCK)
    query.l_whence = Int16(SEEK_SET)
    query.l_start = 0
    query.l_len = 0
    var answered = fcntl(descriptor, F_GETLK, &query)
    while answered != 0 && errno == EINTR { answered = fcntl(descriptor, F_GETLK, &query) }
    guard answered == 0 else { return nil }
    return query.l_type != Int16(F_UNLCK)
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
    setAsideIfFull(path, sizeLimit: sizeLimit)
    let descriptor = open(path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { return }
    defer { close(descriptor) }
    // One write per call: with O_APPEND it goes to the end as a whole.
    let bytes = Array(text.utf8)
    _ = bytes.withUnsafeBytes { Darwin.write(descriptor, $0.baseAddress, $0.count) }
  }

  /// Renames a log that reached the limit to `<name>.1`, replacing the one before it.
  ///
  /// Two processes can find the same log full at the same moment. If both
  /// renamed, the second would put the new, nearly empty log over the full
  /// one, and what the first had just set aside would be lost. So the rename
  /// happens under a lock on the full file itself, and only while that file
  /// is still the one at the path.
  private static func setAsideIfFull(_ path: String, sizeLimit: Int) {
    var info = stat()
    guard stat(path, &info) == 0, Int(info.st_size) >= sizeLimit else { return }
    let full = open(path, O_RDONLY | O_CLOEXEC)
    guard full >= 0 else { return }
    // Closing the file lets go of the lock.
    defer { close(full) }
    // Somebody else holds the lock: that process is setting this file aside right now.
    guard flock(full, LOCK_EX | LOCK_NB) == 0 else { return }
    var held = stat()
    var current = stat()
    // Still full, and still the file at the path: nobody set it aside in between.
    guard fstat(full, &held) == 0, stat(path, &current) == 0, held.st_ino == current.st_ino, held.st_dev == current.st_dev,
      Int(held.st_size) >= sizeLimit
    else { return }
    // A rename replaces the older log in one step.
    rename(path, path + ".1")
  }
}
