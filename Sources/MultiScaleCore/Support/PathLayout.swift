import CryptoKit
import Foundation

/// Where the tool keeps its files.
///
/// Everything lives in one folder with mode 0700 (decision R8):
/// `~/Library/Application Support/multi-scale`. The environment variable
/// `MULTI_SCALE_HOME` points the whole tool at another folder; the unit tests
/// and the live gates use it so that they never touch a user's real state.
public struct PathLayout: Equatable, Sendable {
  /// The folder that holds the journal, the settings, the lock and the sockets.
  public let stateDirectory: URL

  /// The layout for this process, from the environment.
  public static var current: PathLayout {
    if let override = ProcessInfo.processInfo.environment["MULTI_SCALE_HOME"], !override.isEmpty {
      return forOverride(override)
    }
    let support =
      FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
      ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
    return PathLayout(stateDirectory: support.appendingPathComponent("multi-scale", isDirectory: true))
  }

  public init(stateDirectory: URL) {
    self.stateDirectory = stateDirectory
  }

  /// The layout for a folder named by `MULTI_SCALE_HOME`, under the one
  /// name every process arrives at.
  ///
  /// The variable can name the same folder in several ways: relative to
  /// where a command was typed, through `..`, or through a symbolic link.
  /// Taken as written, the agent and the command line could work out two
  /// socket paths for one folder (the socket is named after the canonical
  /// path), an app started through Launch Services
  /// would read a relative name from another working directory, and a
  /// report would show the folders a `..` passes through. So the name is
  /// made absolute, `.` and `..` are taken out, and links are followed.
  ///
  /// - Parameters:
  ///   - path: The value of `MULTI_SCALE_HOME`.
  ///   - workingDirectory: The folder a relative value counts from.
  ///
  /// ```swift
  /// PathLayout.forOverride("state/../other", workingDirectory: "/Users/me/work").stateDirectory.path  // "/Users/me/work/other"
  /// ```
  public static func forOverride(_ path: String, workingDirectory: String = FileManager.default.currentDirectoryPath) -> PathLayout {
    let absolute = path.hasPrefix("/") ? path : workingDirectory + "/" + path
    let folder = URL(fileURLWithPath: absolute, isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
    return PathLayout(stateDirectory: folder)
  }

  /// The record of every window's real frame. See ``Journal``.
  public var journalURL: URL { stateDirectory.appendingPathComponent("journal.json") }

  /// Remembered zoom per app and shortcut ownership.
  public var settingsURL: URL { stateDirectory.appendingPathComponent("settings.json") }

  /// The lock that makes one process the owner of the journal and the socket.
  public var agentLockURL: URL { stateDirectory.appendingPathComponent("agent.lock") }

  /// The installation-wide ownership lock, outside the replaceable state folder.
  ///
  /// The inner ``agentLockURL`` stays for compatibility with earlier versions.
  /// This one names the state folder through the collision-resistant installation
  /// identifier, so restoring or replacing the folder cannot give a second
  /// current-version owner a different inode to lock.
  public var agentOwnershipLockURL: URL {
    URL(fileURLWithPath: Self.controlSocketDirectory + "/\(installationIdentifier)-agent-ownership.lock")
  }

  /// What the last restore-only run did, as an encoded ``ControlReply``.
  ///
  /// `multi-scale restore` starts that run through Launch Services, where it
  /// cannot read the run's exit code or its output, so the run leaves its
  /// result here and the command line reads it. It holds no window title.
  public var restoreResultURL: URL { stateDirectory.appendingPathComponent("restore-result.json") }

  /// Where a restore-only run leaves its result for the `multi-scale restore`
  /// that started it: a file with that caller's own name in it.
  /// A run nobody asked for (the keeper's, after a crash) uses
  /// ``restoreResultURL``.
  public func restoreResultURL(askedBy asker: RestoreAsker?) -> URL {
    guard let asker else { return restoreResultURL }
    return stateDirectory.appendingPathComponent("restore-result-\(asker.name).json")
  }

  /// Where a restore-only run leaves its result when the state folder takes
  /// no file: in the user's own temporary folder, under the asker's name.
  ///
  /// The result file is how `multi-scale restore` learns what the run did.
  /// With a state folder that cannot be written to, the run can write
  /// neither the record nor that file, and the command would read the old
  /// record and answer that no window is back, when all of them are and the
  /// record is what failed. Read by the command only when the file in the
  /// state folder is missing.
  ///
  /// - Parameter asker: The `multi-scale restore` that started the run.
  public func restoreResultFallbackURL(askedBy asker: RestoreAsker) -> URL? {
    restoreResultFallbackURL(askedBy: asker, in: Self.userTemporaryDirectory)
  }

  /// The second place of a restore's result, for a given folder of the
  /// user's own.
  ///
  /// The command reads the file it finds there as the answer of the run it
  /// started. In a folder that other users can write to, that answer could
  /// be anybody's: a file saying "every window is back" while none is. So
  /// without a folder that is the user's alone there is no trusted second
  /// place at all, which `nil` says.
  ///
  /// - Parameters:
  ///   - asker: The `multi-scale restore` that started the run.
  ///   - folder: The user's own temporary folder, or `nil` when the system
  ///     has none (``userTemporaryDirectory``).
  func restoreResultFallbackURL(askedBy asker: RestoreAsker, in folder: URL?) -> URL? {
    // No folder of the user's own: there is no trustworthy second place.
    guard let folder else { return nil }
    return folder.appendingPathComponent("multi-scale-restore-result-\(asker.name).json")
  }

  /// The folder macOS keeps for this user's temporary files, asked of the
  /// system itself and not read from `TMPDIR`; `nil` when the system gives
  /// none, or one that is not this user's alone.
  ///
  /// The command that asks for a restore and the run that does it are two
  /// processes, and the run can be started through Launch Services with
  /// none of the terminal's variables. A folder taken from `TMPDIR` could be
  /// one folder for the command and another for the run, and a shared one
  /// (`/tmp`) can be written to by every user. This one is the user's own
  /// (mode 0700) and the same for both. Foundation's own answer is this
  /// folder as well on macOS 26.5 and 27.2, with `TMPDIR` set to another
  /// folder and unset; asking here does not depend on that. Where the
  /// system cannot say (a process in a sandbox), Foundation falls back to
  /// `TMPDIR`, and so to a folder that may be shared: that answer is never
  /// taken.
  static var userTemporaryDirectory: URL? {
    var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
    let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
    // No answer: the system could not make the folder, and nothing else is asked.
    guard length > 0, length <= buffer.count else { return nil }
    return privateFolder(at: String(cString: buffer))
  }

  /// The folder at a path when it is this user's alone: a folder, not a
  /// link to one, that the user owns and that nobody else can write to or
  /// look into, by its mode or by its access list. `nil` for anything else.
  /// A slash at the end of the path changes none of that.
  ///
  /// What is read from such a folder was written by this user. Called for
  /// the folder a restore's result is read from (``userTemporaryDirectory``).
  static func privateFolder(at path: String) -> URL? {
    // With a slash at its end, a path names what a link at it points to, and
    // the system's name for this user's temporary folder always has one.
    var name = path
    while name.count > 1, name.hasSuffix("/") { name.removeLast() }
    var entry = stat()
    // `lstat`: a link at the path is judged as a link, whatever it points to.
    guard lstat(name, &entry) == 0, (entry.st_mode & S_IFMT) == S_IFDIR, entry.st_uid == getuid(), entry.st_mode & 0o077 == 0 else {
      return nil
    }
    // The mode is not all: an entry of the access list can let others in as well.
    guard !accessListMayLetOthersIn(at: name) else { return nil }
    return URL(fileURLWithPath: name, isDirectory: true)
  }

  /// Whether the access list of the item at a path may let somebody besides
  /// its owner in, whatever its mode says.
  ///
  /// Called by ``privateFolder(at:)`` once the owner and the mode were found
  /// right. Only entries that deny are taken as harmless: they keep others out.
  /// An entry that allows counts even when it names the owner, and a list that
  /// cannot be read counts as one that lets others in.
  ///
  /// - Parameter path: The path of the item, without a slash at its end; a
  ///   link at it is not followed.
  /// - Returns: `false` when the item has no access list, or only entries that deny.
  private static func accessListMayLetOthersIn(at path: String) -> Bool {
    // `acl_get_link_np`: like `lstat`, the item at the path itself.
    guard let list = acl_get_link_np(path, ACL_TYPE_EXTENDED) else {
      // No list at all is the usual case; any other failure is not taken for it.
      return errno != ENOENT
    }
    defer { acl_free(UnsafeMutableRawPointer(list)) }
    var entry: acl_entry_t?
    var position = ACL_FIRST_ENTRY.rawValue
    // Every entry, until the list has no next one.
    while acl_get_entry(list, position, &entry) == 0 {
      position = ACL_NEXT_ENTRY.rawValue
      var kind = ACL_UNDEFINED_TAG
      // An entry that allows, or one whose kind cannot be read, may open the item.
      guard acl_get_tag_type(entry, &kind) == 0, kind == ACL_EXTENDED_DENY else { return true }
    }
    return false
  }

  /// The lock that keeps a single keeper.
  public var keeperLockURL: URL { stateDirectory.appendingPathComponent("keeper.lock") }

  /// Logs. Beside the state when `MULTI_SCALE_HOME` is set, otherwise in
  /// `~/Library/Logs/multi-scale`.
  public var logDirectory: URL {
    if ProcessInfo.processInfo.environment["MULTI_SCALE_HOME"] != nil {
      return stateDirectory.appendingPathComponent("logs", isDirectory: true)
    }
    return URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Logs/multi-scale", isDirectory: true)
  }

  /// The socket the command line uses to talk to the agent.
  public var agentSocketPath: String { socketPath(named: "agent.sock") }

  /// The socket the agent and restore-only mode use to talk to the keeper.
  public var keeperSocketPath: String { socketPath(named: "keeper.sock") }

  /// The endpoints a new client tries for the agent: its own first, then the
  /// endpoint a surviving agent of the previous version may still listen on.
  public var agentSocketPaths: [String] { socketPaths(named: "agent.sock") }

  /// The endpoints a new client tries for the keeper: its own first, then the
  /// endpoint a surviving keeper of the previous version may still listen on.
  public var keeperSocketPaths: [String] { socketPaths(named: "keeper.sock") }

  /// The endpoint an agent of the previous version may still listen on.
  public var legacyAgentSocketPath: String { legacySocketPath(named: "agent.sock") }

  /// The endpoint a keeper of the previous version may still listen on.
  public var legacyKeeperSocketPath: String { legacySocketPath(named: "keeper.sock") }

  /// The longest path a Unix domain socket address can hold on macOS.
  public static let maximumSocketPathLength = 103

  /// A collision-resistant identifier of this state folder.
  ///
  /// The identifier is not a secret and does not try to be one. It makes an
  /// accidental meeting of two state folders at one socket practically
  /// impossible, and lets a server check that its client meant this folder.
  public var installationIdentifier: String { Self.stableInstallationIdentifier(forStatePath: stateDirectory.path) }

  /// The installation identity one process commits to. Resolving the live
  /// filesystem on every access lets a rebind of the state folder rename the
  /// installation underneath a running agent: its listener keeps the first
  /// name while later answers take another, and no client reaches it again.
  /// The first resolution of a state path is the identity for the lifetime
  /// of the process — a rebind then reads as what it is, another folder.
  private static let identifierLock = NSLock()
  private static var identifierCache: [String: String] = [:]
  static func stableInstallationIdentifier(forStatePath path: String) -> String {
    identifierLock.lock()
    defer { identifierLock.unlock() }
    if let cached = identifierCache[path] { return cached }
    let resolved = installationIdentifier(for: canonicalPathForIdentifier(of: path))
    identifierCache[path] = resolved
    return resolved
  }

  /// The spelling of a path that every alias of the same existing directory
  /// arrives at. Components that do not exist yet keep their spelling, while
  /// the deepest existing ancestor is resolved by the filesystem itself.
  static func canonicalPathForIdentifier(of path: String) -> String {
    var missing: [String] = []
    var candidate = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
    while true {
      var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
      if realpath(candidate.path, &buffer) != nil {
        var resolved = URL(fileURLWithPath: String(cString: buffer), isDirectory: true)
        for component in missing { resolved.appendPathComponent(component, isDirectory: true) }
        return resolved.path
      }
      let parent = candidate.deletingLastPathComponent()
      guard parent.path != candidate.path else { return candidate.path }
      missing.insert(candidate.lastPathComponent, at: 0)
      candidate = parent
    }
  }

  /// A 128-bit, file-name-safe prefix of SHA-256 over a domain-separated path.
  static func installationIdentifier(for path: String) -> String {
    var input = Data("multi-scale-state-v1\0".utf8)
    input.append(Data(path.utf8))
    let digest = SHA256.hash(data: input)
    let encoded = Data(digest.prefix(16)).base64EncodedString()
    return encoded.replacingOccurrences(of: "+", with: "-")
      .replacingOccurrences(of: "/", with: "_")
      .replacingOccurrences(of: "=", with: "")
  }

  /// A socket path under the per-user temporary folder macOS provides, named
  /// for the public state folder.
  ///
  /// The socket does not live inside the state folder: that folder can be
  /// renamed or replaced while the agent keeps running. It does not live in
  /// predictable shared `/tmp` either, where another account could claim the
  /// namespace first. The folder beneath the system temporary folder is made
  /// private by ``UnixSocket/listen(at:)``.
  ///
  /// - Parameter name: The file name of the socket.
  /// - Returns: A path of at most ``maximumSocketPathLength`` bytes on a
  ///   normally configured macOS system.
  public func socketPath(named name: String) -> String {
    "\(Self.controlSocketDirectory)/\(installationIdentifier)-\(name)"
  }

  /// The endpoint used before sockets moved out of the state folder.
  ///
  /// It is only a compatibility endpoint for a surviving agent or keeper
  /// started by the previous version. New processes listen on ``socketPath(named:)``.
  public func legacySocketPath(named name: String) -> String {
    let preferred = stateDirectory.appendingPathComponent(name).path
    if preferred.utf8.count <= Self.maximumSocketPathLength { return preferred }
    return "/tmp/multi-scale-\(getuid())/\(Self.shortName(of: stateDirectory.path))-\(name)"
  }

  /// Whether the legacy endpoint is the collision-prone fallback under `/tmp`.
  ///
  /// Only the endpoint inside the state directory is installation-specific by
  /// its location. The hash fallback cannot prove which installation its peer
  /// owns on macOS, so it is never a command endpoint.
  public func legacySocketUsesHashedFallback(named name: String) -> Bool {
    let preferred = stateDirectory.appendingPathComponent(name).path
    return preferred.utf8.count > Self.maximumSocketPathLength
  }

  /// Whether an in-folder legacy endpoint is independently tied to this
  /// installation: its ownership lock is held, and the endpoint itself is a
  /// socket of this user rather than a link to somebody else's socket.
  ///
  /// The lock is the installation evidence. The `lstat` is the endpoint
  /// evidence: without it, a symbolic link inside the state folder would make
  /// a command reach whichever installation the link points to.
  public func legacyEndpointIsVerified(at path: String, lockURL: URL) -> Bool {
    legacyEndpointVerification(at: path, lockURL: lockURL) != nil
  }

  /// The filesystem identity of a verified legacy endpoint.
  ///
  /// A client compares this token before and after `connect(2)`: an unchanged
  /// inode means no replacement could win the race in between, because the
  /// original socket inode cannot be reused while its listener holds it.
  public struct LegacyEndpointVerification: Equatable {
    public let device: dev_t
    public let inode: ino_t
  }

  /// Returns the endpoint identity when lock and endpoint evidence both hold.
  public func legacyEndpointVerification(at path: String, lockURL: URL) -> LegacyEndpointVerification? {
    // Endpoint evidence first: without a legacy socket there is no reason to
    // ask about ownership at all.
    var entry = stat()
    guard lstat(path, &entry) == 0 else { return nil }
    guard entry.st_uid == getuid(), (entry.st_mode & S_IFMT) == S_IFSOCK else { return nil }
    // The inode checks around `connect` are only as strong as the directory
    // the name lives in. An account that can write it can swap a foreign
    // socket in for the connect and the original back for the check, so the
    // legacy endpoint is only ever used inside a folder no other account can
    // write. A backup that restores a writable folder fails closed here.
    let parent = URL(fileURLWithPath: path).deletingLastPathComponent().path
    // Access lists are part of it: one can hand a neighbour the right to
    // replace entries while the mode stays closed, so both are examined.
    guard directoryIsClosedToOthers(atPath: parent) else { return nil }
    guard FileLock.isHeld(url: lockURL) == true else { return nil }
    return LegacyEndpointVerification(device: entry.st_dev, inode: entry.st_ino)
  }

  /// The modern endpoint first and the verifiable transition endpoint second.
  private func socketPaths(named name: String) -> [String] {
    let modern = socketPath(named: name)
    // A hashed legacy path can collide for two long state paths. macOS cannot
    // attribute a `flock` to the peer, so there is no independent proof that
    // the listener is this installation; fail closed by not using it at all.
    guard !legacySocketUsesHashedFallback(named: name) else { return [modern] }
    let legacy = legacySocketPath(named: name)
    return modern == legacy ? [modern] : [modern, legacy]
  }

  /// The private namespace for this user's control sockets.
  ///
  /// `confstr` names a per-user folder even when `TMPDIR` is absent or foreign.
  /// Without a folder that is verified as this user's own there is no control
  /// socket: the impossible path below `/dev/null` fails closed rather than
  /// falling back to predictable shared `/tmp`.
  static var controlSocketDirectory: String {
    guard let root = userTemporaryDirectory else { return "/dev/null/multi-scale" }
    return root.path + "/multi-scale"
  }

  /// Eight hexadecimal digits that stand for a path: the same in every
  /// process and on every launch (FNV-1a over the path's bytes).
  static func shortName(of path: String) -> String {
    var hash: UInt32 = 0x811c_9dc5
    for byte in path.utf8 {
      hash ^= UInt32(byte)
      hash = hash &* 0x0100_0193
    }
    let digits = String(hash, radix: 16)
    return String(repeating: "0", count: 8 - digits.count) + digits
  }

  /// Creates the state folder with mode 0700 if it does not exist.
  ///
  /// - Throws: The file system error when the folder cannot be created.
  public func ensureStateDirectory() throws {
    try FileManager.default.createDirectory(
      at: stateDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    // An existing folder keeps its old mode unless it is set again.
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: stateDirectory.path)
  }
}
