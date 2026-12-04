import CoreGraphics
import CryptoKit
import Foundation

/// What a journal entry is waiting for.
///
/// A string and not a closed enum, so that a build reading a newer journal
/// keeps states it does not know instead of failing to decode.
public struct EntryState: RawRepresentable, Hashable, Codable, Sendable {
  public let rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  /// The window is tracked and where the journal says.
  public static let active = EntryState(rawValue: "active")
  /// A restore or a rollback could not put the window back. It is tried again.
  public static let unresolved = EntryState(rawValue: "unresolved")
  /// The window disappeared. The entry waits 3 seconds to learn whether its
  /// app is quitting (decision R28).
  public static let closing = EntryState(rawValue: "closing")
  /// The app quit while zoomed. The entry corrects the window's size when the
  /// app is launched again.
  public static let record = EntryState(rawValue: "record")

  /// Whether this build knows the state. A journal that a later version
  /// wrote can hold others. An entry in one of them is treated like one
  /// whose window is away: its recovery fields mean what they always meant.
  public var isKnown: Bool { self == .active || self == .unresolved || self == .closing || self == .record }
}

/// Where a window was at one moment: at which percentage, and its frame there.
public struct Placement: Equatable, Codable, Sendable {
  /// 100 means on the real display.
  public var percent: Int
  /// The frame at that placement, in global coordinates.
  public var frame: CGRect

  public init(percent: Int, frame: CGRect) {
    self.percent = percent
    self.frame = frame
  }
}

/// The record of one window the tool moved.
///
/// The recovery fields are the process ID, the window number and the real
/// frame. They never change meaning: later versions only add fields, and a
/// reader ignores fields it does not know.
public struct JournalEntry: Equatable, Codable, Sendable {
  public var pid: Int32
  public var bundleID: String
  public var appName: String
  public var windowNumber: WindowID
  /// The window's title, in memory only: to find the window of a relaunched
  /// app again, and to name a window in a notice.
  ///
  /// It is never written to the journal file and never logged. A file can be
  /// read by every process of the user, and a window's title is one of the
  /// things Accessibility and Screen Recording keep from a process that has
  /// neither. An entry that was read from the file has an empty title.
  public var title: String
  /// The window's frame before it was zoomed, in global coordinates.
  public var realFrame: CGRect
  /// The real display the window was on.
  public var realDisplayID: UInt32
  public var realDisplayUUID: String
  /// `realFrame` with its origin relative to that display's usable area, for
  /// a restore after the display is gone (decision R29).
  public var relativeFrame: CGRect
  /// The percentage in effect for this window. 100 until the first commit.
  public var percent: Int
  /// The frame the window took on the virtual display at the last commit.
  /// When its move was never answered, this is the frame it was asked for.
  public var zoomedFrame: CGRect?
  /// The size the window had before an unanswered move whose outcome is on
  /// record in ``zoomedFrame``. `nil` means the frame is exact.
  public var zoomedFrameUncertaintyLimit: CGSize?
  /// Where the window was before the step in progress. A failed step returns
  /// to it (decision R22). `nil` when no step is running.
  public var preStep: Placement?
  public var state: EntryState
  /// When `state` last changed.
  public var stateSince: Date
  /// Which end of the app made this a record, in the order those ends happened.
  /// `stateSince` is written only to the second, so two ends inside one second
  /// need this ordinal after the journal is read again. `nil` in a journal
  /// written before the field existed.
  public var endOrdinal: Int?
  /// The bounds of the real display, in global coordinates, when `realFrame`
  /// was recorded. A display keeps its UUID when it is moved in the
  /// arrangement or changes its mode; these bounds tell that it did, and by
  /// how much the frame has to move with it. `nil` in a journal written
  /// before this field existed.
  public var realDisplayBounds: CGRect?

  public init(
    pid: Int32, bundleID: String, appName: String, windowNumber: WindowID, title: String, realFrame: CGRect,
    realDisplayID: UInt32, realDisplayUUID: String, relativeFrame: CGRect, percent: Int = ZoomSteps.base,
    zoomedFrame: CGRect? = nil, zoomedFrameUncertaintyLimit: CGSize? = nil, preStep: Placement? = nil,
    state: EntryState = .active, stateSince: Date, realDisplayBounds: CGRect? = nil, endOrdinal: Int? = nil
  ) {
    self.pid = pid
    self.bundleID = bundleID
    self.appName = appName
    self.windowNumber = windowNumber
    self.title = title
    self.realFrame = realFrame
    self.realDisplayID = realDisplayID
    self.realDisplayUUID = realDisplayUUID
    self.relativeFrame = relativeFrame
    self.percent = percent
    self.zoomedFrame = zoomedFrame
    self.zoomedFrameUncertaintyLimit = zoomedFrameUncertaintyLimit
    self.preStep = preStep
    self.state = state
    self.stateSince = stateSince
    self.realDisplayBounds = realDisplayBounds
    self.endOrdinal = endOrdinal
  }

  // No `title`: what is not a key here is not written (see ``title``).
  private enum CodingKeys: String, CodingKey {
    case pid, bundleID, appName, windowNumber, realFrame, realDisplayID, realDisplayUUID, relativeFrame
    case percent, zoomedFrame, zoomedFrameUncertaintyLimit, preStep, state, stateSince, realDisplayBounds, endOrdinal
  }

  /// A key that builds before the first release wrote. It is read, so that
  /// such a file still loads, and never written.
  private enum EarlierKeys: String, CodingKey {
    case title
  }

  /// Decodes an entry written by this or a later version.
  ///
  /// Only the recovery fields are required. Everything else falls back to a
  /// safe value, so an older build can still restore from a newer journal.
  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    pid = try values.decode(Int32.self, forKey: .pid)
    windowNumber = try values.decode(WindowID.self, forKey: .windowNumber)
    title = (try? decoder.container(keyedBy: EarlierKeys.self).decodeIfPresent(String.self, forKey: .title)) ?? ""
    realFrame = try values.decode(CGRect.self, forKey: .realFrame)
    bundleID = try values.decodeIfPresent(String.self, forKey: .bundleID) ?? ""
    appName = try values.decodeIfPresent(String.self, forKey: .appName) ?? bundleID
    realDisplayID = try values.decodeIfPresent(UInt32.self, forKey: .realDisplayID) ?? 0
    realDisplayUUID = try values.decodeIfPresent(String.self, forKey: .realDisplayUUID) ?? ""
    relativeFrame = try values.decodeIfPresent(CGRect.self, forKey: .relativeFrame) ?? realFrame
    percent = try values.decodeIfPresent(Int.self, forKey: .percent) ?? ZoomSteps.base
    zoomedFrame = try values.decodeIfPresent(CGRect.self, forKey: .zoomedFrame)
    zoomedFrameUncertaintyLimit = try values.decodeIfPresent(CGSize.self, forKey: .zoomedFrameUncertaintyLimit)
    preStep = try values.decodeIfPresent(Placement.self, forKey: .preStep)
    state = try values.decodeIfPresent(EntryState.self, forKey: .state) ?? .active
    stateSince = try values.decodeIfPresent(Date.self, forKey: .stateSince) ?? Date(timeIntervalSince1970: 0)
    realDisplayBounds = try values.decodeIfPresent(CGRect.self, forKey: .realDisplayBounds)
    endOrdinal = try values.decodeIfPresent(Int.self, forKey: .endOrdinal)
  }
}

/// A level that existed when the journal was written.
///
/// Restore-only mode has no engine state of its own. It needs the geometry to
/// map a window the user moved while zoomed, and to return the pointer.
public struct LevelRecord: Equatable, Codable, Sendable {
  public var realDisplayID: UInt32
  public var percent: Int
  public var virtualDisplayID: UInt32
  public var geometry: LevelGeometry

  public init(realDisplayID: UInt32, percent: Int, virtualDisplayID: UInt32, geometry: LevelGeometry) {
    self.realDisplayID = realDisplayID
    self.percent = percent
    self.virtualDisplayID = virtualDisplayID
    self.geometry = geometry
  }

  public var key: LevelKey { LevelKey(realDisplayID: realDisplayID, percent: percent) }
}

/// The write-ahead record of every window the tool has moved.
///
/// It is written and flushed *before* a window moves, and every restore reads
/// it, an ordinary reset included. So the path that runs after a crash is the
/// path that runs every day (decision R2).
public struct Journal: Equatable, Codable, Sendable {
  /// The schema this build writes.
  public static let currentSchema = 1

  public var schema: Int
  /// The version of the tool that wrote the file.
  public var writer: String
  public var entries: [JournalEntry]
  public var levels: [LevelRecord]
  /// The ordinal the next end of an app leaves on its records. Kept apart
  /// from the entries because spending every record must not make a later end reuse one.
  public var nextEndOrdinal: Int

  public init(entries: [JournalEntry] = [], levels: [LevelRecord] = [], nextEndOrdinal: Int? = nil) {
    self.schema = Self.currentSchema
    self.writer = MultiScaleVersion.current
    self.entries = entries
    self.levels = levels
    self.nextEndOrdinal = nextEndOrdinal ?? ((entries.compactMap(\.endOrdinal).max() ?? 0) + 1)
  }

  private enum CodingKeys: String, CodingKey {
    case schema, writer, entries, levels, nextEndOrdinal
  }

  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    schema = try values.decodeIfPresent(Int.self, forKey: .schema) ?? 1
    writer = try values.decodeIfPresent(String.self, forKey: .writer) ?? "unknown"
    entries = try values.decode([JournalEntry].self, forKey: .entries)
    levels = try values.decodeIfPresent([LevelRecord].self, forKey: .levels) ?? []
    nextEndOrdinal = try values.decodeIfPresent(Int.self, forKey: .nextEndOrdinal) ?? ((entries.compactMap(\.endOrdinal).max() ?? 0) + 1)
  }

  /// Whether nothing is recorded: no window is away from its real frame.
  public var isEmpty: Bool { entries.isEmpty }

  /// Entries whose windows are, or may be, away from their real frames:
  /// every entry that is not the record of an app that ended.
  ///
  /// An entry whose window was not listed a moment ago
  /// (``EntryState/closing``) is among them: the window can be there again,
  /// on another desktop, and counts as closed only when its three seconds
  /// are over. So is an entry in a state that a later version of the tool
  /// wrote (``EntryState/isKnown``). Left out, either would let a reader say
  /// "nothing is away", and the displays would go with a window on one.
  /// Read by `status`, by `restore`, by a quit and by restore-only mode.
  public var outstanding: [JournalEntry] {
    entries.filter { $0.state != .record }
  }
}

/// The recovery evidence a measurement was based on, as an opaque version.
///
/// The engine does not inspect the value. It hands it back when the measured
/// positions are written, and the store accepts them only while the directory
/// and journal they came from are still the same.
public struct JournalMeasurementVersion: Equatable, Sendable {
  public let value: String

  public init(value: String) {
    self.value = value
  }
}

/// Failures of the journal file.
public enum JournalError: Error, Equatable {
  /// The file exists but cannot be decoded. It is still where it was:
  /// reading never changes anything on disk.
  case unreadable(path: String)
  /// Recovery evidence changed between measurement and the write that would
  /// make the measurement authoritative. The step must start over.
  case changedWhileMeasuring
}

/// Where the journal is kept. The engine talks to this protocol so that unit
/// tests can use memory and can make a write fail.
public protocol JournalStore: AnyObject {
  /// Reads the journal. A missing file is an empty journal.
  ///
  /// Reading has no side effect, so every caller that finds the journal
  /// damaged gets the same error, however many have looked before.
  ///
  /// - Throws: ``JournalError/unreadable(path:)`` when the file is damaged.
  func load() throws -> Journal

  /// Recovery side files the latest read could not decode. A restore whose
  /// journal came from this store cannot claim completeness while any are
  /// named here: what they alone held is not in what was recovered.
  var unreadableDisplacedEvidenceNames: [String] { get }

  /// Recovery side files whose records conflicted with another copy's in the
  /// latest read. The frame a restore put back was contested while any are
  /// named here, and a successful move is not proof the right frame won.
  var conflictedDisplacedEvidenceNames: [String] { get }

  /// Marks the last journal this store read as adopted by the caller.
  ///
  /// Reading alone is never adoption: a caller may only compare the file with
  /// what it knows. The engine calls this after the read records have entered
  /// its state; a pinned store can then treat a return to that directory as
  /// already understood rather than as a restored backup.
  func noteLastReadAsAdopted()

  /// Reads recovery evidence a replacement state folder may hold, without writing.
  ///
  /// The running journal is newer and wins every conflict; entries and levels
  /// only the replacement knows are returned with it. A store with no pinned
  /// replacement semantics returns the journal it was given.
  ///
  /// - Parameter current: The journal the running engine knows.
  /// - Returns: `current`, reconciled with any newly discovered replacement evidence.
  /// - Throws: What reading the replacement journal said. An unreadable one stays protected.
  func reconciled(with current: Journal) throws -> Journal

  /// Moves a damaged journal aside, so that a new one can be written, and
  /// keeps it for a person to look at.
  ///
  /// Only the owner of the journal calls it: the engine, which holds the
  /// agent's lock, at its start, and again while the file is still in the way.
  ///
  /// - Returns: Where the file is now, or `nil` when it could not be moved.
  func quarantine() -> String?

  /// The recovery evidence version a measurement may be tied to.
  ///
  /// Stores without replaceable state directories can use the default, which
  /// has one constant version: there is no replacement evidence to race.
  func measurementVersion() throws -> JournalMeasurementVersion

  /// Replaces the journal on disk and flushes it.
  ///
  /// Returns what was actually written. That is the journal it was given,
  /// except when an adopted replacement folder held recovery evidence that had
  /// to be reconciled into the write first.
  @discardableResult func save(_ journal: Journal) throws -> Journal

  /// Replaces the journal only while the evidence used for measurement is current.
  ///
  /// - Throws: ``JournalError/changedWhileMeasuring`` when the version no longer matches.
  @discardableResult func save(_ journal: Journal, matching version: JournalMeasurementVersion) throws -> Journal

  /// Whether the folder that holds the journal is there.
  ///
  /// ``load()`` reads a missing file as an empty journal. That is true of a
  /// file that is not in its folder, and says nothing when the folder itself
  /// went away with its volume: the file may still stand there, and come
  /// back with it. Asked before a journal that was read is taken for what the
  /// disk holds (the engine, at its start and after a write that failed).
  var folderIsReachable: Bool { get }
}

extension JournalStore {
  /// Stores without pinned replacement semantics have no directory adoption to remember.
  public func noteLastReadAsAdopted() {}

  /// Stores that have no replaceable state directory have no replacement evidence to reconcile.
  public func reconciled(with current: Journal) throws -> Journal { current }

  /// A store without replacement evidence has one unchanging measurement basis.
  public func measurementVersion() throws -> JournalMeasurementVersion {
    JournalMeasurementVersion(value: "constant")
  }

  /// The default check is enough for a store whose version already covers its state.
  public func save(_ journal: Journal, matching version: JournalMeasurementVersion) throws -> Journal {
    guard try measurementVersion() == version else { throw JournalError.changedWhileMeasuring }
    return try save(journal)
  }
}

/// The journal as a JSON file with mode 0600.
public final class FileJournalStore: JournalStore {
  private let url: URL
  /// The locked state directory when this process owns it. Writes through it
  /// cannot land in a replacement directory that later takes its path.
  private let pinnedDirectory: PinnedStateDirectory?
  /// Puts the new content in place of the file. ``AtomicFile/write(_:to:)``,
  /// except in a test of a disk that takes no write.
  private let write: (Data, URL) throws -> Void
  /// Test seam for the final ownership check of a pinned atomic write.
  private let ownershipValidation: ((Int32) -> Bool)?
  /// Test seam: evidence can arrive exactly before an exclusive create.
  private let beforePinnedExclusiveCreate: (() -> Void)?
  /// Test seam: evidence can arrive exactly before a conflict is resolved.
  private let beforePinnedConflictResolution: (() -> Void)?
  /// Test seam: evidence can be replaced exactly after retirement scans it.
  private let beforeRetiringDisplacedEvidence: (() -> Void)?
  /// Test seam: a replacement can arrive exactly before quarantine renames the public journal.
  private let beforePinnedQuarantineRename: (() -> Void)?
  /// State directories whose journals this store has written or whose records
  /// the engine has adopted. A return to one of them is not a restored backup.
  private var knownPinnedIdentities: Set<DirectoryIdentity> = []
  /// Exact journal bytes whose records this run has adopted or written, by directory.
  /// Directory identity alone cannot say this: a backup can replace only the file.
  private var adoptedEvidenceDigests: [DirectoryIdentity: Set<String>] = [:]
  /// Insertion order for the same marks, so the bound forgets the oldest first.
  private var adoptedEvidenceOrder: [DirectoryIdentity: [String]] = [:]
  /// The recovery evidence observed in each pinned directory. A generation
  /// changes only for bytes this store did not write or observe before.
  private var evidenceStates: [DirectoryIdentity: EvidenceState] = [:]
  /// The pinned directory and exact bytes of the last successful read, held only
  /// until the caller says whether its records were adopted or merely compared.
  private var lastReadEvidence: (identity: DirectoryIdentity, digests: [String])?
  /// The exact unreadable file a pinned load found, so only that evidence can be quarantined.
  private var unreadableEvidence: UnreadableEvidence?

  /// Evidence that failed to decode, tied to the directory that held it.
  private struct UnreadableEvidence {
    /// How the exact file is recognized again. Bytes are compared for ordinary
    /// damage; a file too large to read is compared by its filesystem identity.
    enum Content {
      case bytes(Data)
      case oversizedFile(AtomicFile.FileIdentity)
    }

    let identity: DirectoryIdentity
    let content: Content

    init(identity: DirectoryIdentity, data: Data) {
      self.identity = identity
      content = .bytes(data)
    }

    init(identity: DirectoryIdentity, oversizedFile: AtomicFile.FileIdentity) {
      self.identity = identity
      content = .oversizedFile(oversizedFile)
    }
  }

  /// One visible file whose journal was displaced by an interrupted write.
  private struct DisplacedEvidence {
    let name: String
    let journal: Journal
    let digest: String
    /// Whether the committed public journal declares these exact bytes as the
    /// predecessor it intentionally superseded. Such evidence is cleanup, not input.
    let superseded: Bool
  }

  /// A state directory as the filesystem knows it, not as its public path spells it.
  private struct DirectoryIdentity: Hashable {
    let device: UInt64
    let inode: UInt64
  }

  /// What this store last saw in one state directory.
  private struct EvidenceState {
    var generation = 0
    var digest: String?
    var initialized = false
  }

  /// Whether two entries can mean the same window. A missing bundle in an old
  /// journal must not duplicate the window it describes; two different bundle
  /// identifiers are kept apart, because the process number may have been reused.
  private static func sameWindow(_ left: JournalEntry, _ right: JournalEntry) -> Bool {
    left.pid == right.pid && left.windowNumber == right.windowNumber && (left.bundleID == right.bundleID || left.bundleID.isEmpty || right.bundleID.isEmpty)
  }

  private static func identity(of directory: Int32) -> DirectoryIdentity? {
    var info = stat()
    guard fstat(directory, &info) == 0 else { return nil }
    return DirectoryIdentity(device: UInt64(bitPattern: Int64(info.st_dev)), inode: info.st_ino)
  }

  /// A digest for comparison, short enough that the file itself is not kept in memory.
  private static func digest(of data: Data?) -> String {
    guard let data else { return "missing" }
    return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
  }

  /// Observes the current recovery bytes and gives their generation.
  ///
  /// Bytes written by this store are part of the same generation. Only bytes
  /// that appeared without such a write advance it, and with it every
  /// measurement made before they appeared becomes invalid.
  private func observeEvidence(
    named name: String, inDirectory directory: Int32, identity: DirectoryIdentity
  ) throws -> (data: Data?, version: JournalMeasurementVersion) {
    let data = try Self.evidenceDataIfPresent(named: name, inDirectory: directory)
    let digest = Self.digest(of: data)
    var state = evidenceStates[identity] ?? EvidenceState()
    if state.initialized, state.digest != digest { state.generation += 1 }
    state.initialized = true
    state.digest = digest
    evidenceStates[identity] = state
    return (data, JournalMeasurementVersion(value: "directory:\(identity.device):\(identity.inode);evidence:\(state.generation)"))
  }

  /// Marks bytes written by this store as observed, without a new generation.
  private func noteEvidenceWritten(_ data: Data?, in identity: DirectoryIdentity) {
    var state = evidenceStates[identity] ?? EvidenceState()
    state.initialized = true
    state.digest = Self.digest(of: data)
    evidenceStates[identity] = state
    if data != nil { noteEvidenceAdopted(data, in: identity) }
  }

  /// Marks exact recovery bytes as understood. The same bytes returning later
  /// are stale evidence, not a new backup to apply over what this run knows.
  /// Retention is bounded: beyond the cap the oldest marks are forgotten —
  /// re-merging what they guarded is benign, because reconciliation never
  /// overwrites a record it already holds.
  private func noteEvidenceAdopted(_ data: Data?, in identity: DirectoryIdentity) {
    guard let data else { return }
    noteDigestAdopted(Self.digest(of: data), in: identity)
  }

  /// Digests evicted from the fast-path bound. They are never forgotten for
  /// the life of the store: an entry the journal consumed stays consumed, and
  /// old bytes returning by way of a backup must never merge it back. Growth
  /// is a digest per distinct evidence item — some hundred bytes each — and
  /// flooding it takes a writer who could fill the state folder itself.
  private var evictedEvidenceDigests: [DirectoryIdentity: Set<String>] = [:]

  /// Bounded insertion shared by every adoption path: beyond the cap the
  /// oldest marks move to the tombstone set, which does not forget.
  private func noteDigestAdopted(_ digest: String, in identity: DirectoryIdentity) {
    var marks = adoptedEvidenceOrder[identity, default: []]
    guard !marks.contains(digest) else { return }
    marks.append(digest)
    if marks.count > 128 {
      let evicted = marks.prefix(marks.count - 128)
      for digest in evicted {
        evictedEvidenceDigests[identity, default: []].insert(digest)
      }
      marks.removeFirst(marks.count - 128)
    }
    adoptedEvidenceOrder[identity] = marks
    adoptedEvidenceDigests[identity] = Set(marks)
  }

  private func evidenceIsAdopted(_ data: Data, in identity: DirectoryIdentity) -> Bool {
    let digest = Self.digest(of: data)
    return adoptedEvidenceDigests[identity]?.contains(digest) == true
      || evictedEvidenceDigests[identity]?.contains(digest) == true
  }

  /// Whether a visible displaced-looking file is still the inode of the write
  /// that staged it. RENAME_SWAP exchanges inode and name, so a missing or stale
  /// mark means the file is displaced evidence instead.
  private static func isUncommittedInflight(named name: String, inDirectory directory: Int32) -> Bool {
    let descriptor = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
    guard descriptor >= 0 else { return false }
    defer { close(descriptor) }
    var information = stat()
    guard fstat(descriptor, &information) == 0, information.st_mode & S_IFMT == S_IFREG else { return false }
    // The reclaim sweep's stamp is its own signature on debris it meant to
    // remove: a stamped file is never evidence, whatever its name — also when
    // a crash kept the sweep from finishing.
    if AtomicFile.reclaimXattrName.withCString({ fgetxattr(descriptor, $0, nil, 0, 0, 0) }) > 0 { return true }
    let expected = Array(name.utf8)
    var buffer = [CChar](repeating: 0, count: expected.count + 1)
    let count = fgetxattr(descriptor, AtomicFile.inflightXattrName, &buffer, buffer.count, 0, 0)
    guard count == expected.count else { return false }
    return buffer.prefix(count).map { UInt8(bitPattern: $0) } == expected
  }

  /// Reads one small extended attribute of a regular file without following links or blocking on a pipe.
  private static func xattrString(named name: String, attribute: String, inDirectory directory: Int32) -> String? {
    let descriptor = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    var information = stat()
    guard fstat(descriptor, &information) == 0, information.st_mode & S_IFMT == S_IFREG else { return nil }
    var buffer = [CChar](repeating: 0, count: 4096)
    let count = attribute.withCString { fgetxattr(descriptor, $0, &buffer, buffer.count, 0, 0) }
    guard count > 0, count < buffer.count else { return nil }
    buffer[count] = 0
    return String(cString: buffer)
  }

  /// The public journal's predecessor mark and contents read through one open
  /// descriptor. What the mark excludes is then exactly what these bytes
  /// supersede — never the mark of one file with the bytes of another that
  /// took its name meanwhile. A replacement of the entry during the read
  /// restarts it; a file in flux through every try is a changed measurement.
  ///
  /// - Returns: The mark and the bytes, or `nil` when no file is there.
  /// - Throws: `JournalError.changedWhileMeasuring` when the entry never settles.
  private static func publicJournalSnapshot(
    named name: String, inDirectory directory: Int32
  ) throws -> (predecessor: String?, data: Data)? {
    for _ in 0..<4 {
      let descriptor = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
      guard descriptor >= 0 else {
        if errno == ENOENT { return nil }
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      var information = stat()
      guard fstat(descriptor, &information) == 0 else {
        close(descriptor)
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
      }
      guard information.st_mode & S_IFMT == S_IFREG else {
        close(descriptor)
        throw POSIXError(.EINVAL)
      }
      guard information.st_uid == getuid(), (information.st_mode & 0o022) == 0,
        !accessListMayLetOthersWrite(descriptor: descriptor)
      else {
        close(descriptor)
        throw POSIXError(.EPERM)
      }
      var xattrBuffer = [CChar](repeating: 0, count: 4096)
      let xattrCount = AtomicFile.predecessorXattrName.withCString { fgetxattr(descriptor, $0, &xattrBuffer, xattrBuffer.count, 0, 0) }
      let predecessor: String?
      if xattrCount > 0, xattrCount < xattrBuffer.count {
        xattrBuffer[xattrCount] = 0
        predecessor = String(cString: xattrBuffer)
      } else {
        predecessor = nil
      }
      var data = Data()
      var buffer = [UInt8](repeating: 0, count: 16_384)
      var readError: POSIXError?
      // A disconnected volume can make FileHandle raise an Objective-C exception that Swift cannot catch.
      reading: while true {
        let count = Darwin.read(descriptor, &buffer, buffer.count)
        if count > 0 {
          data.append(contentsOf: buffer.prefix(count))
          if data.count > AtomicFile.maximumRecoverableStateFileBytes {
            readError = POSIXError(.EFBIG)
            break reading
          }
        } else if count == 0 {
          break reading
        } else if errno != EINTR {
          readError = POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
          break reading
        }
      }
      let inodeAtOpen = information.st_ino
      close(descriptor)
      if let readError { throw readError }
      // The descriptor answers for one inode whatever the name did meanwhile —
      // but a scan that ran before this open judged another version. Only a
      // name still answering for the same inode means scan and read saw one file.
      var after = stat()
      guard fstatat(directory, name, &after, 0) == 0, after.st_ino == inodeAtOpen else { continue }
      return (predecessor, data)
    }
    throw JournalError.changedWhileMeasuring
  }

  /// Streams visible journals displaced by an interrupted write, one at a time.
  ///
  /// The scan never leaves the pinned directory: `.` is opened through that
  /// descriptor so the scan has an independent offset. Nothing is retained
  /// beyond the closure, so memory does not grow with the number of copies.
  /// A copy that does not decode is left in place and skipped rather than
  /// blocking every other record; input/output failures are still an error,
  /// because an incomplete recovery must not look complete.
  private static func scanDisplacedEvidence(
    inDirectory directory: Int32, publicName: String, undecodable: ((String) -> Void)? = nil,
    usedSupersededDigest: inout String?, body: (DisplacedEvidence) throws -> Void
  ) throws {
    let copy = openat(directory, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard copy >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
    guard let stream = fdopendir(copy) else {
      let code = POSIXErrorCode(rawValue: errno) ?? .EIO
      close(copy)
      throw POSIXError(code)
    }
    defer { closedir(stream) }
    let supersededDigest = xattrString(named: publicName, attribute: AtomicFile.predecessorXattrName, inDirectory: directory)
    usedSupersededDigest = supersededDigest
    // Enumeration order is arbitrary, but precedence is not: a copy displaced
    // later is newer evidence, so where two copies name one window the newer
    // original frame must win. Names are collected with their change times —
    // memory stays bounded by the count of files, not their content — and the
    // scan visits the newest first.
    var candidates: [(name: String, modified: timespec)] = []
    while true {
      // `readdir` uses the same nil answer for the end and for an error.
      errno = 0
      guard let entry = readdir(stream) else {
        if errno != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        break
      }
      var bytes = entry.pointee.d_name
      let name = withUnsafeBytes(of: &bytes) { raw -> String in
        String(cString: raw.baseAddress!.assumingMemoryBound(to: CChar.self))
      }
      // Damage a start set aside answers the scan as well: a start that moved a
      // damaged journal aside and then failed before it could say so would
      // otherwise never be told of again — the journal that follows the move is
      // clean, and the file is not evidence of a replacement but of what was
      // lost. It cannot be decoded, so it joins the names the user is told
      // rather than the merge; if a newer build can read it after all, what it
      // holds is recovery evidence like any other copy's.
      guard name.hasPrefix("journal.displaced-") || name.hasPrefix("journal.unreadable-"), name.hasSuffix(".json") else { continue }
      var attributes = stat()
      let modified = fstatat(directory, name, &attributes, 0) == 0 ? attributes.st_mtimespec : timespec(tv_sec: 0, tv_nsec: 0)
      candidates.append((name, modified))
    }
    candidates.sort { lhs, rhs in
      lhs.modified.tv_sec != rhs.modified.tv_sec ? lhs.modified.tv_sec > rhs.modified.tv_sec : lhs.modified.tv_nsec > rhs.modified.tv_nsec
    }
    for candidate in candidates {
      let name = candidate.name
      // A matching inode mark is a fully staged write that crashed before its
      // commit. Only the post-swap inode at that name is recovery evidence.
      guard !isUncommittedInflight(named: name, inDirectory: directory) else { continue }
      // A copy that cannot be read — over even the recovery ceiling, or denied
      // to this process — is uncertainty about that copy alone, not about the
      // scan. It is preserved, named for the partial-restore report, and the
      // records every readable copy still holds are recovered.
      guard let data = try? evidenceDataIfPresent(named: name, inDirectory: directory) else {
        undecodable?(name)
        continue
      }
      // One damaged side file must not block the records every other file
      // still holds. It is left untouched on disk, never retired, and the
      // windows only it names surface as missing through the ordinary
      // incomplete-restore report.
      guard let journal = try? decode(data, path: name) else {
        undecodable?(name)
        continue
      }
      // A newer build's side file is not readable recovery for this one, but
      // it is no reason to deny every other copy: it is preserved, named for
      // the report, and the records this version understands are recovered.
      guard journal.schema <= Journal.currentSchema else {
        undecodable?(name)
        continue
      }
      try body(DisplacedEvidence(name: name, journal: journal, digest: digest(of: data), superseded: digest(of: data) == supersededDigest))
    }
  }

  /// Reads recovery evidence, including a valid oversized file left by an affected writer.
  private static func evidenceDataIfPresent(named name: String, inDirectory directory: Int32) throws -> Data? {
    do {
      return try AtomicFile.dataIfPresent(named: name, inDirectory: directory)
    } catch let error as POSIXError where error.code == .EFBIG {
      return try AtomicFile.recoveryDataIfPresent(named: name, inDirectory: directory)
    }
  }

  private static func decode(_ data: Data, path: String) throws -> Journal {
    if data.isEmpty { throw JournalError.unreadable(path: path) }
    let decoder = JSONDecoder()
    decoder.dateDecodingStrategy = .iso8601
    decoder.nonConformingFloatDecodingStrategy = numbersThatAreNone.decoding
    do {
      return try decoder.decode(Journal.self, from: data)
    } catch {
      throw JournalError.unreadable(path: path)
    }
  }

  /// Reconciles the running engine's journal with one found in an adopted
  /// replacement folder. The running journal is newer and wins every conflict;
  /// entries and levels only the replacement knows are recovery evidence and
  /// are kept rather than overwritten.
  /// Whether the replacement disagrees with what is already merged about any
  /// window's original frame — the merge keeps the first copy, so a silent
  /// disagreement is a recovered frame nobody vouched for.
  /// A copy of the journal with every entry removed whose window the already
  /// merged records describe with a different original frame. The contested
  /// entries are the dispute; everything else the copy holds is owed to
  /// recovery exactly as if no conflict had ever happened.
  private static func withoutContestedEntries(_ journal: Journal, against merged: Journal) -> Journal {
    var pruned = journal
    pruned.entries = journal.entries.filter { entry in
      !merged.entries.contains { held in sameWindow(held, entry) && held.realFrame != entry.realFrame }
    }
    return pruned
  }

  private static func conflictsOverFrames(current: Journal, replacement: Journal) -> Bool {
    replacement.entries.contains { incoming in
      current.entries.contains { held in sameWindow(held, incoming) && held.realFrame != incoming.realFrame }
    }
  }

  /// Whether every window a captured copy names is already on record with the
  /// same original frame. An identity match without that agreement is not
  /// coverage: the copy can be the only witness of a different frame, and
  /// deleting it loses exactly what recovery exists for.
  private static func recoveryDataCovered(_ captured: Journal, by settled: Journal) -> Bool {
    captured.entries.allSatisfy { entry in
      settled.entries.contains { held in sameWindow(held, entry) && held.realFrame == entry.realFrame }
    }
  }

  private static func reconciling(current: Journal, replacement: Journal) -> Journal {
    var merged = current
    for entry in replacement.entries {
      // Entries already known to the running engine are newer than a restored backup.
      guard !merged.entries.contains(where: { sameWindow($0, entry) }) else { continue }
      merged.entries.append(entry)
    }
    var levels = Set(current.levels.map(\.key))
    for level in replacement.levels where levels.insert(level.key).inserted {
      merged.levels.append(level)
    }
    return merged
  }

  /// - Parameters:
  ///   - url: The journal file, normally ``PathLayout/journalURL``.
  ///   - pinnedDirectory: The directory whose agent lock this process holds, when it holds one.
  public init(url: URL, pinnedDirectory: PinnedStateDirectory? = nil) {
    self.url = url
    self.pinnedDirectory = pinnedDirectory
    self.write = AtomicFile.write
    ownershipValidation = nil
    beforePinnedExclusiveCreate = nil
    beforePinnedConflictResolution = nil
    beforeRetiringDisplacedEvidence = nil
    beforePinnedQuarantineRename = nil
  }

  /// A store whose pinned writes use test-defined ownership and race checks.
  init(
    url: URL, pinnedDirectory: PinnedStateDirectory, ownershipValidation: @escaping (Int32) -> Bool,
    beforePinnedExclusiveCreate: (() -> Void)? = nil,
    beforePinnedConflictResolution: (() -> Void)? = nil,
    beforeRetiringDisplacedEvidence: (() -> Void)? = nil,
    beforePinnedQuarantineRename: (() -> Void)? = nil
  ) {
    self.url = url
    self.pinnedDirectory = pinnedDirectory
    self.write = AtomicFile.write
    self.ownershipValidation = ownershipValidation
    self.beforePinnedExclusiveCreate = beforePinnedExclusiveCreate
    self.beforePinnedConflictResolution = beforePinnedConflictResolution
    self.beforeRetiringDisplacedEvidence = beforeRetiringDisplacedEvidence
    self.beforePinnedQuarantineRename = beforePinnedQuarantineRename
  }

  /// A store whose writes go through `write`, for a test of a disk that is full.
  init(url: URL, write: @escaping (Data, URL) throws -> Void) {
    self.url = url
    pinnedDirectory = nil
    self.write = write
    ownershipValidation = nil
    beforePinnedExclusiveCreate = nil
    beforePinnedConflictResolution = nil
    beforeRetiringDisplacedEvidence = nil
    beforePinnedQuarantineRename = nil
  }

  /// Recovery side files that could not be decoded in the latest read.
  ///
  /// They stay on disk untouched, so nothing is lost; what they alone held
  /// is missing from the recovered journal, which is why callers that bring
  /// windows back must not report the recovery as certainly complete.
  public private(set) var unreadableDisplacedEvidenceNames: [String] = []

  /// Recovery side files whose records conflicted with another copy's.
  ///
  /// Two valid copies that disagree on one window's original frame cannot both
  /// be right, and file times cannot prove which one is — backups preserve and
  /// duplicate them. The newer copy still wins the merge, but the disagreement
  /// is reported here instead of passing silently, so a restore can tell the
  /// user the recovered frame was contested.
  public private(set) var conflictedDisplacedEvidenceNames: [String] = []

  public func load() throws -> Journal {
    lastReadEvidence = nil
    unreadableDisplacedEvidenceNames = []
    conflictedDisplacedEvidenceNames = []
    do {
      let data: Data
      var readIdentity: DirectoryIdentity?
      var displacedDigests: [String] = []
      var displacedMerged = Journal()
      do {
        if let pinnedDirectory {
          var seenIdentity: DirectoryIdentity?
          guard
            let pinned = try pinnedDirectory.withUsableFileDescriptor({ directory in
              seenIdentity = Self.identity(of: directory)
              var scanSupersededDigest: String?
              try Self.scanDisplacedEvidence(
                inDirectory: directory, publicName: url.lastPathComponent,
                undecodable: { self.unreadableDisplacedEvidenceNames.append($0) },
                usedSupersededDigest: &scanSupersededDigest,
                body: { displaced in
                  displacedDigests.append(displaced.digest)
                  guard !displaced.superseded else { return }
                  if Self.conflictsOverFrames(current: displacedMerged, replacement: displaced.journal),
                    !self.conflictedDisplacedEvidenceNames.contains(displaced.name)
                  {
                    self.conflictedDisplacedEvidenceNames.append(displaced.name)
                    // The copy keeps its name and every undisputed entry joins the
                    // merge — a conflict over one window must not strand the only
                    // record of another. Only the contested entries are held out:
                    // the file stays where it is, and reading never writes.
                    displacedMerged = Self.reconciling(
                      current: displacedMerged, replacement: Self.withoutContestedEntries(displaced.journal, against: displacedMerged))
                  } else {
                    displacedMerged = Self.reconciling(current: displacedMerged, replacement: displaced.journal)
                  }
                }
              )
              do {
                guard let snapshot = try Self.publicJournalSnapshot(named: url.lastPathComponent, inDirectory: directory)
                else { return Data?.none }
                guard snapshot.predecessor == scanSupersededDigest
                else { throw JournalError.changedWhileMeasuring }
                return Data?.some(snapshot.data)
              } catch let error as POSIXError where error.code == .EFBIG {
                // Versions before the writer ceiling could leave a valid journal
                // just beyond the normal input ceiling. Recovery reads it with a
                // larger hard bound; damage beyond that is still refused.
                do {
                  return try AtomicFile.recoveryDataIfPresent(named: url.lastPathComponent, inDirectory: directory)
                } catch {
                  // Even a file beyond recovery's hard bound can be moved aside,
                  // but only when the exact inode seen here is the one renamed.
                  // A replacement can have taken the name since the read opened:
                  // then the read is retried — a valid replacement is used, and
                  // only an inode whose own read fails again, unchanged before
                  // and after, is recorded as unreadable. Anything in flux is
                  // left for the next read to judge afresh.
                  if let recoveryError = error as? POSIXError, recoveryError.code == .EFBIG,
                    let directoryIdentity = seenIdentity,
                    let before = try? AtomicFile.regularFileIdentityIfPresent(named: url.lastPathComponent, inDirectory: directory)
                  {
                    if let replacement = try? AtomicFile.recoveryDataIfPresent(named: url.lastPathComponent, inDirectory: directory) {
                      return replacement
                    }
                    if let after = try? AtomicFile.regularFileIdentityIfPresent(named: url.lastPathComponent, inDirectory: directory),
                      before == after
                    {
                      unreadableEvidence = UnreadableEvidence(identity: directoryIdentity, oversizedFile: after)
                    }
                  }
                  throw error
                }
              }
            })
          else {
            if let seenIdentity { lastReadEvidence = (seenIdentity, [Self.digest(of: nil)] + displacedDigests) }
            if let seenIdentity, unreadableEvidence?.identity == seenIdentity { unreadableEvidence = nil }
            // No public file does not erase visible evidence displaced before a crash.
            return displacedMerged
          }
          data = pinned
          readIdentity = seenIdentity
        } else {
          // Offline status and restore have no locked directory, but they still
          // must not mistake an interrupted swap for an empty journal. Scan and
          // read relative to one directory instance with the same bounded,
          // nonblocking regular-file checks as pinned recovery.
          let directory = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
          guard directory >= 0 else {
            if errno == ENOENT { return Journal() }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
          }
          defer { close(directory) }
          var scanSupersededDigest: String?
          try Self.scanDisplacedEvidence(
            inDirectory: directory, publicName: url.lastPathComponent,
            undecodable: { self.unreadableDisplacedEvidenceNames.append($0) },
            usedSupersededDigest: &scanSupersededDigest,
            body: { displaced in
              displacedDigests.append(displaced.digest)
              guard !displaced.superseded else { return }
              if Self.conflictsOverFrames(current: displacedMerged, replacement: displaced.journal),
                !self.conflictedDisplacedEvidenceNames.contains(displaced.name)
              {
                self.conflictedDisplacedEvidenceNames.append(displaced.name)
                displacedMerged = Self.reconciling(
                  current: displacedMerged, replacement: Self.withoutContestedEntries(displaced.journal, against: displacedMerged))
              } else {
                displacedMerged = Self.reconciling(current: displacedMerged, replacement: displaced.journal)
              }
            }
          )
          guard let snapshot = try Self.publicJournalSnapshot(named: url.lastPathComponent, inDirectory: directory) else {
            return displacedMerged
          }
          guard snapshot.predecessor == scanSupersededDigest
          else { throw JournalError.changedWhileMeasuring }
          data = snapshot.data
        }
      } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
        // No file: nothing was ever moved. Only this is "nothing is away".
        // A file that is there and cannot be reached (a folder that may not
        // be entered, a file without the right to read it) is not.
        return Journal()
      }
      var journal: Journal
      do {
        journal = try Self.decode(data, path: url.path)
        // A newer build's journal is not this build's to write back: decoding
        // the fields this version knows and later saving over the file would
        // strip the ones it does not. It is unreadable here, exactly as the
        // scan and the first write already treat it, so the file is preserved
        // and nothing is silently lost (the decision of issue #25).
        guard journal.schema <= Journal.currentSchema else { throw JournalError.unreadable(path: url.path) }
      } catch {
        if let readIdentity { unreadableEvidence = UnreadableEvidence(identity: readIdentity, data: data) }
        throw error
      }
      journal = Self.reconciling(current: journal, replacement: displacedMerged)
      // Bytes are not evidence that this directory was understood until they
      // decode, and not adopted until the caller puts their records into use.
      if let readIdentity { lastReadEvidence = (readIdentity, [Self.digest(of: data)] + displacedDigests) }
      if let readIdentity, unreadableEvidence?.identity == readIdentity { unreadableEvidence = nil }
      return journal
    } catch {
      if case JournalError.unreadable(let path) = error, path != url.path { throw error }
      throw JournalError.unreadable(path: url.path)
    }
  }

  public func noteLastReadAsAdopted() {
    if let lastReadEvidence {
      knownPinnedIdentities.insert(lastReadEvidence.identity)
      // Missing bytes are not evidence; exact file bytes are.
      for digest in lastReadEvidence.digests where digest != Self.digest(of: nil) {
        noteDigestAdopted(digest, in: lastReadEvidence.identity)
      }
    }
    lastReadEvidence = nil
  }

  public func quarantine() -> String? {
    if let pinnedDirectory {
      let stamp = Int(Date().timeIntervalSince1970)
      let name = "journal.unreadable-\(stamp)-\(UUID().uuidString.prefix(8)).json"
      let moved =
        (try? pinnedDirectory.withUsableFileDescriptor { directory in
          guard let identity = Self.identity(of: directory) else { return false }
          let capturedContent: UnreadableEvidence.Content
          if let evidence = unreadableEvidence {
            // Only the exact file that failed decoding may be moved aside.
            guard evidence.identity == identity else { return false }
            switch evidence.content {
            case .bytes(let data):
              guard let currentData = try AtomicFile.recoveryDataIfPresent(named: url.lastPathComponent, inDirectory: directory),
                data == currentData
              else { return false }
            case .oversizedFile(let file):
              guard let currentFile = try AtomicFile.regularFileIdentityIfPresent(named: url.lastPathComponent, inDirectory: directory),
                file == currentFile
              else { return false }
            }
            capturedContent = evidence.content
          } else {
            // A direct quarantine still protects evidence: never move a readable journal.
            guard let currentData = try AtomicFile.recoveryDataIfPresent(named: url.lastPathComponent, inDirectory: directory),
              (try? Self.decode(currentData, path: url.path)) == nil
            else { return false }
            capturedContent = .bytes(currentData)
          }
          beforePinnedQuarantineRename?()
          guard renameat(directory, url.lastPathComponent, directory, name) == 0 else { return false }

          // The path race cannot be closed by validation alone: a replacement can
          // win after validation and before the rename. Judge the exact occupant
          // that was captured at the quarantine name before calling it damage.
          let capturedIsTheUnreadableFile: Bool
          switch capturedContent {
          case .bytes(let data):
            capturedIsTheUnreadableFile =
              (try? AtomicFile.recoveryDataIfPresent(named: name, inDirectory: directory)) == data
          case .oversizedFile(let file):
            capturedIsTheUnreadableFile =
              (try? AtomicFile.regularFileIdentityIfPresent(named: name, inDirectory: directory)) == file
          }
          guard capturedIsTheUnreadableFile else {
            // A valid replacement captured by the rename is recovery evidence,
            // never unreadable damage. Keep it where startup recovery can find it.
            // Whatever its schema: a decodable replacement is evidence. A newer
            // one is not readable recovery for this build, but under the visible
            // name it is found, preserved and reported rather than invisible.
            if let replacementData = try? Self.evidenceDataIfPresent(named: name, inDirectory: directory),
              (try? Self.decode(replacementData, path: name)) != nil
            {
              let evidenceName = "journal.displaced-\(UUID().uuidString).json"
              if renameat(directory, name, directory, evidenceName) == 0 { fsync(directory) }
            }
            return false
          }
          guard pinnedDirectory.namesPublicDirectory(directory) else {
            // A replacement owns the public path now; put the evidence back rather
            // than claim a quarantine path nobody can reach. Never overwrite a
            // journal that arrived meanwhile: an exclusive restore loses to it and
            // the damage stays preserved under the quarantine name either way.
            if renameatx_np(directory, name, directory, url.lastPathComponent, UInt32(RENAME_EXCL)) == 0 { fsync(directory) }
            return false
          }
          unreadableEvidence = nil
          return true
        }) ?? false
      guard moved else { return nil }
      return url.deletingLastPathComponent().appendingPathComponent(name).path
    }
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    // Never delete evidence. The name is unique, so two damaged journals in
    // the same second do not take each other's place.
    let stamp = Int(Date().timeIntervalSince1970)
    let name = "journal.unreadable-\(stamp)-\(UUID().uuidString.prefix(8)).json"
    let kept = url.deletingLastPathComponent().appendingPathComponent(name)
    do {
      try FileManager.default.moveItem(at: url, to: kept)
      return kept.path
    } catch {
      return nil
    }
  }

  public func measurementVersion() throws -> JournalMeasurementVersion {
    if let pinnedDirectory {
      return try pinnedDirectory.withUsableFileDescriptor { directory in
        guard let identity = Self.identity(of: directory) else { throw POSIXError(.EIO) }
        return try observeEvidence(named: url.lastPathComponent, inDirectory: directory, identity: identity).version
      }
    }
    let data: Data?
    do {
      data = try Data(contentsOf: url)
    } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
      data = nil
    }
    return JournalMeasurementVersion(value: "file:\(Self.digest(of: data))")
  }

  public func reconciled(with current: Journal) throws -> Journal {
    guard let pinnedDirectory else { return current }
    return try pinnedDirectory.withUsableFileDescriptor { directory in
      guard let identity = Self.identity(of: directory) else { throw POSIXError(.EIO) }
      let observed = try observeEvidence(named: url.lastPathComponent, inDirectory: directory, identity: identity)
      guard let replacementData = observed.data else {
        // No evidence yet is not evidence that none will arrive before the write.
        return current
      }
      // The same directory can receive a different journal while its inode is
      // already known. Only exact bytes already adopted are understood.
      guard !evidenceIsAdopted(replacementData, in: identity) else { return current }
      let replacement = try Self.decode(replacementData, path: url.path)
      guard replacement.schema <= Journal.currentSchema else { throw JournalError.unreadable(path: url.path) }
      knownPinnedIdentities.insert(identity)
      noteEvidenceAdopted(replacementData, in: identity)
      return Self.reconciling(current: current, replacement: replacement)
    }
  }

  @discardableResult public func save(_ journal: Journal) throws -> Journal {
    try save(journal, expectedVersion: nil)
  }

  @discardableResult public func save(_ journal: Journal, matching version: JournalMeasurementVersion) throws -> Journal {
    try save(journal, expectedVersion: version)
  }

  @discardableResult private func save(_ journal: Journal, expectedVersion: JournalMeasurementVersion?) throws -> Journal {
    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    encoder.nonConformingFloatEncodingStrategy = Self.numbersThatAreNone.encoding
    let data = try encoder.encode(journal)
    // A journal too large to read back must never authorize window moves.
    guard data.count <= AtomicFile.maximumStateFileBytes else { throw POSIXError(.EFBIG) }
    var replacementEvidenceProtected = false
    var writtenJournal = journal
    do {
      if let pinnedDirectory {
        var writtenIdentity: DirectoryIdentity?
        try pinnedDirectory.withUsableFileDescriptor { directory in
          guard let identity = Self.identity(of: directory) else { throw POSIXError(.EIO) }
          let observed = try observeEvidence(named: url.lastPathComponent, inDirectory: directory, identity: identity)
          if let expectedVersion, observed.version != expectedVersion { throw JournalError.changedWhileMeasuring }
          var journalToWrite = journal
          // A directory this store has never read or written can be a restored
          // backup. Its journal is evidence too: read and reconcile it before
          // the first write. A return to a known folder is not such a backup:
          // what this run knows is newer than what was left there.
          var replacementDataToAdopt: Data?
          if let replacementData = observed.data, !evidenceIsAdopted(replacementData, in: identity) {
            replacementEvidenceProtected = true
            let replacement = try Self.decode(replacementData, path: url.path)
            guard replacement.schema <= Journal.currentSchema else { throw JournalError.unreadable(path: url.path) }
            journalToWrite = Self.reconciling(current: journal, replacement: replacement)
            replacementDataToAdopt = replacementData
          }
          var dataToWrite = data
          if journalToWrite != journal {
            dataToWrite = try encoder.encode(journalToWrite)
          }
          guard dataToWrite.count <= AtomicFile.maximumStateFileBytes else { throw POSIXError(.EFBIG) }

          // Evidence that cannot be reconciled is never unlinked. The swap
          // temporary already has a visible recovery name, so keeping it is enough.
          func preserveDisplacedEvidence(_: String) {
            fsync(directory)
          }

          // Evidence incorporated into a durable write must not be replayed by
          // a later launch. Adoption covers evidence already spent by a restore;
          // representation covers evidence merged into this write itself.
          func retireDisplacedEvidence() throws {
            var scannedNames: [String] = []
            var retirementScanDigest: String?
            try FileJournalStore.scanDisplacedEvidence(
              inDirectory: directory, publicName: url.lastPathComponent,
              usedSupersededDigest: &retirementScanDigest
            ) { scanned in
              scannedNames.append(scanned.name)
            }
            beforeRetiringDisplacedEvidence?()
            for scannedName in scannedNames {
              // A copy whose frame disagreed with another copy's is the only
              // witness of the losing version. It stays visible until the
              // conflict it is named in has been answered, never retired.
              if conflictedDisplacedEvidenceNames.contains(scannedName) { continue }
              // A load that saw any conflict retires nothing: the winning copy
              // is the witness against which the losing frame stays contested.
              // Retiring it would leave the loser uncontested in a later launch.
              if !conflictedDisplacedEvidenceNames.isEmpty { continue }
              // Capture by rename before judging: the bytes read after this move are
              // exactly the bytes a successful unlink removes. A replacement that
              // arrives meanwhile is merely captured and left visible if it is new.
              let capturedName = "journal.displaced-retire-\(UUID().uuidString).json"
              guard renameat(directory, scannedName, directory, capturedName) == 0 else {
                if errno != ENOENT { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                continue
              }
              guard let capturedData = try? Self.evidenceDataIfPresent(named: capturedName, inDirectory: directory),
                let capturedJournal = try? Self.decode(capturedData, path: capturedName)
              else { continue }
              // A journal of a newer schema holds recovery fields this version
              // cannot see. It is never redundant evidence here, so never deleted.
              guard capturedJournal.schema <= Journal.currentSchema else { continue }
              let capturedDigest = Self.digest(of: capturedData)
              let represented =
                Self.reconciling(current: journalToWrite, replacement: capturedJournal) == journalToWrite
                && Self.recoveryDataCovered(capturedJournal, by: journalToWrite)
              let adopted = adoptedEvidenceDigests[identity]?.contains(capturedDigest) == true
              let superseded =
                Self.xattrString(
                  named: url.lastPathComponent, attribute: AtomicFile.predecessorXattrName, inDirectory: directory
                ) == capturedDigest
              guard represented || adopted || superseded else { continue }
              // Capture before deletion: the name stayed visible to a backup
              // or sync throughout the read, and only the very bytes judged
              // redundant may be unlinked. The capture is recovery-visible, so
              // even a crash here cannot hide what it holds; content that does
              // not match goes back and is never deleted by this hand.
              // A writer holding the inode open keeps it writable through the
              // rename; the stat bracket below is what retiring safely means.
              // Size or mtime moving at any point proves the bytes are no
              // longer the ones judged redundant, and the copy is retained —
              // destruction is never the answer to doubt.
              var statBefore = stat()
              guard fstatat(directory, capturedName, &statBefore, 0) == 0 else { continue }
              let captureName = "journal.displaced-retire-\(UUID().uuidString).json"
              guard renameat(directory, capturedName, directory, captureName) == 0 else { continue }
              let capturedAgain = (try? AtomicFile.recoveryDataIfPresent(named: captureName, inDirectory: directory)).map { Self.digest(of: $0) }
              var statAfter = stat()
              let statHeld =
                fstatat(directory, captureName, &statAfter, 0) == 0
                && statAfter.st_size == statBefore.st_size
                && statAfter.st_mtimespec.tv_sec == statBefore.st_mtimespec.tv_sec
                && statAfter.st_mtimespec.tv_nsec == statBefore.st_mtimespec.tv_nsec
                && statAfter.st_ino == statBefore.st_ino
              if capturedAgain == capturedDigest, statHeld {
                // Even here the copy is never unlinked: a writer holding the
                // inode open cannot be excluded in the last instant, and POSIX
                // offers no unlink-by-descriptor. The bytes move to the retired
                // namespace instead — out of the evidence scan's names, on disk
                // for as long as the folder lives. Doubt never destroys.
                let retiredName = "journal.retired-\(capturedDigest).json"
                if renameatx_np(directory, captureName, directory, retiredName, UInt32(RENAME_EXCL)) == 0 {
                  // The move is not the end of vigilance: a writer through the
                  // open inode can land after every check above. Read the copy
                  // where it now lies; bytes that are no longer the judged ones
                  // go back to a visible evidence name, never hidden from the scan.
                  let finalDigest = (try? AtomicFile.recoveryDataIfPresent(named: retiredName, inDirectory: directory)).map { Self.digest(of: $0) }
                  if finalDigest != capturedDigest {
                    _ = renameat(directory, retiredName, directory, "journal.displaced-\(UUID().uuidString).json")
                  }
                } else {
                  // The digest's copy is already retired — or the name is otherwise
                  // taken: either way these exact bytes are preserved, so this
                  // capture joins them under a name no scan reads.
                  let spareName = "journal.retired-\(capturedDigest)-\(UUID().uuidString).json"
                  if renameat(directory, captureName, directory, spareName) == 0 {
                    let finalDigest = (try? AtomicFile.recoveryDataIfPresent(named: spareName, inDirectory: directory)).map { Self.digest(of: $0) }
                    if finalDigest != capturedDigest {
                      _ = renameat(directory, spareName, directory, "journal.displaced-\(UUID().uuidString).json")
                    }
                  }
                }
              } else {
                _ = renameatx_np(directory, captureName, directory, capturedName, UInt32(RENAME_EXCL))
              }
            }
            if fsync(directory) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
          }

          // Writes move only forward. Rolling back over a newer public journal can
          // capture that journal in the temporary name and then delete it; instead,
          // every unexpected readable journal is merged and written again. A third
          // writer that races the merge is merged by the same rule.
          func writeMergedEvidence(expectedEvidence: Data?, attemptsRemaining: Int) throws -> Bool {
            guard attemptsRemaining > 0 else { throw JournalError.changedWhileMeasuring }
            let writtenData = dataToWrite
            let writtenJournalSnapshot = journalToWrite
            var evidenceChanged = false
            var resolutionError: (any Error)?
            let swapEvidenceName = "journal.displaced-\(UUID().uuidString).json"
            try AtomicFile.writeCapturingDisplaced(
              writtenData, named: url.lastPathComponent, inDirectory: directory,
              ownershipIsCurrent: ownershipValidation ?? pinnedDirectory.namesSafePublicDirectory,
              temporaryName: swapEvidenceName,
              predecessorDigest: expectedEvidence.map { Self.digest(of: $0) },
              recoveryVisibleCaptures: true,
              beforeExclusiveCreate: beforePinnedExclusiveCreate
            ) { displacedName in
              guard let captured = try? Self.evidenceDataIfPresent(named: displacedName, inDirectory: directory) else {
                evidenceChanged = true
                preserveDisplacedEvidence(displacedName)
                resolutionError = JournalError.changedWhileMeasuring
                return true
              }
              // Exactly what this write expected to displace is already accounted for.
              if let expectedEvidence, captured == expectedEvidence { return false }
              evidenceChanged = true
              guard let unexpected = try? Self.decode(captured, path: url.path),
                unexpected.schema <= Journal.currentSchema
              else {
                preserveDisplacedEvidence(displacedName)
                resolutionError = JournalError.changedWhileMeasuring
                return true
              }
              let merged = Self.reconciling(current: writtenJournalSnapshot, replacement: unexpected)
              // Records already represented by this write are redundant evidence;
              // conflicting windows belong to the newer running journal by design.
              guard merged != writtenJournalSnapshot else { return false }
              // The captured evidence has had a stable visible recovery name
              // since the swap itself; even a crash exactly here cannot strand it.
              let evidenceName = displacedName
              beforePinnedConflictResolution?()
              do {
                let mergedData = try encoder.encode(merged)
                guard mergedData.count <= AtomicFile.maximumStateFileBytes else { throw POSIXError(.EFBIG) }
                journalToWrite = merged
                dataToWrite = mergedData
                // The public path should still hold this write. If it does not,
                // that newer evidence is merged by the recursive write rather than displaced backward.
                _ = try writeMergedEvidence(expectedEvidence: writtenData, attemptsRemaining: attemptsRemaining - 1)
                // The merged write is durable now. The visible copy is left
                // for the scan rather than unlinked here: a backup that puts
                // its own file at this name during the merge must never have
                // that replacement removed by this hand. What is redundant is
                // retired by content; what is newer is merged from there.
                return true
              } catch {
                preserveDisplacedEvidence(evidenceName)
                resolutionError = error
                return true
              }
            }
            if let resolutionError { throw resolutionError }
            return evidenceChanged
          }

          do {
            let evidenceChanged = try writeMergedEvidence(expectedEvidence: observed.data, attemptsRemaining: 8)
            if evidenceChanged { throw JournalError.changedWhileMeasuring }
            writtenJournal = journalToWrite
            writtenIdentity = identity
            noteEvidenceWritten(dataToWrite, in: identity)
            noteEvidenceAdopted(replacementDataToAdopt, in: identity)
            try retireDisplacedEvidence()
          } catch {
            // A commit that found newer evidence has already put that evidence back.
            // The empty-journal removal shortcut must never delete it now.
            if case JournalError.changedWhileMeasuring = error { throw error }
            // An exclusive create that lost its race means evidence arrived at
            // the exact commit point. It is never an ordinary write failure that
            // may fall through to the empty-journal removal shortcut.
            if let posix = error as? POSIXError, posix.code == .EEXIST { throw JournalError.changedWhileMeasuring }
            // A failed pinned write cannot prove which file now occupies the
            // public name. Empty journals remain meaningful as no file in the
            // unpinned path, but here deleting by name can erase evidence that
            // arrived after inspection; the original write failure is safer.
            throw error
          }
        }
        if let writtenIdentity { knownPinnedIdentities.insert(writtenIdentity) }
      } else {
        if let expectedVersion, try measurementVersion() != expectedVersion { throw JournalError.changedWhileMeasuring }
        try write(data, url)
      }
    } catch {
      // A version refusal is proof that newer evidence exists. The empty-journal
      // removal shortcut would delete precisely what the refusal protected.
      if case JournalError.changedWhileMeasuring = error { throw error }
      // A replacement's journal is recovery evidence even when it cannot be
      // understood: the empty-journal removal shortcut must never erase it.
      if replacementEvidenceProtected { throw error }
      // Pinned writes already decided inside the directory whose write failed.
      // Rebinding here could make an empty write erase a replacement's journal.
      guard pinnedDirectory == nil else { throw error }
      // A journal without an entry and without a level is also what no file
      // at all says (``load()``). On a disk that is full a new file cannot be
      // written, and the old one can still be removed: that needs no space,
      // and leaves the record true. The usual case is the last write of a
      // quit or a restore, after every window is back. A journal that names
      // anything is never removed: the failure is the caller's to deal with.
      guard journal.entries.isEmpty, journal.levels.isEmpty else { throw error }
      // `unlink`: it takes one file away and refuses a folder that sits at
      // the path, where a removal that goes into folders would empty it.
      let removal: (result: Int32, code: Int32) = (unlink(url.path), errno)
      guard removal.result != 0 else { return writtenJournal }
      // It did not take the file away. Only "there is no such file", in a
      // folder that is there to be looked into, says the same as a removal.
      // Every other answer (no way into the folder, a volume that is gone, a
      // folder where the file belongs) says nothing about the old record,
      // which may still stand: the write's failure is the answer.
      var folder = stat()
      guard removal.code == ENOENT, stat(url.deletingLastPathComponent().path, &folder) == 0 else { throw error }
    }
    return writtenJournal
  }

  public var folderIsReachable: Bool {
    var folder = stat()
    if let pinnedDirectory {
      guard let directory = pinnedDirectory.duplicateUsableFileDescriptor() else { return false }
      defer { close(directory) }
      return fstat(directory, &folder) == 0 && (folder.st_mode & S_IFMT) == S_IFDIR
    }
    // `stat`, which follows a link: a state folder may be reached through one.
    return stat(url.deletingLastPathComponent().path, &folder) == 0 && (folder.st_mode & S_IFMT) == S_IFDIR
  }

  /// How a number that JSON has no way to write (infinite, or "not a
  /// number") is written and read.
  ///
  /// The engine lets no such frame in (``ZoomEngine``'s `setFrame`). Should
  /// one get into an entry all the same, the encoder's default is to refuse
  /// the whole journal: every later write would fail, for every window, and
  /// with it every zoom. Written as a word, one entry is odd and the record
  /// of all the others stays true.
  private static let numbersThatAreNone = (
    encoding: JSONEncoder.NonConformingFloatEncodingStrategy.convertToString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan"),
    decoding: JSONDecoder.NonConformingFloatDecodingStrategy.convertFromString(positiveInfinity: "inf", negativeInfinity: "-inf", nan: "nan")
  )
}
