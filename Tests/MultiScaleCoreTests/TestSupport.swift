import CoreGraphics
import Foundation

@testable import MultiScaleCore

// Fakes for the engine's ports. They keep the state a real Mac would keep
// (where each window is, which displays exist) so that tests can assert on
// what the user would see, not on which calls were made.

/// The test display: the owner's 16-inch built-in display at its default mode.
let testDisplay = RealDisplay(
  id: 1, uuid: "DISPLAY-1", bounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
  usable: CGRect(x: 0, y: 33, width: 1728, height: 1084), refreshRate: 120, isMain: true)

let homebrew = AppIdentity(pid: 100, bundleID: "sh.brew.app", name: "Homebrew")
let notes = AppIdentity(pid: 200, bundleID: "com.example.notes", name: "Notes")

final class FakeApps: AppPort {
  var front: AppIdentity?
  var running: [AppIdentity] = []

  func frontmostApp() -> AppIdentity? { front }
  func runningApps() -> [AppIdentity] { running }
}

final class FakeWindows: WindowPort {
  /// The windows each app reports on the current desktop.
  var windowsByPID: [Int32: [WindowInfo]] = [:]
  /// Sizes below which a window refuses to shrink.
  var minimumSizes: [WindowID: CGSize] = [:]
  /// Sizes above which a window refuses to grow.
  var maximumSizes: [WindowID: CGSize] = [:]
  /// Apps that do not answer Accessibility at all.
  var silentPIDs: Set<Int32> = []
  /// Windows that accept a move but stay where they are.
  var stuckWindows: Set<WindowID> = []
  /// Windows that take their next move and then stop answering, once: the
  /// move happened, but the caller gets "no answer".
  /// Shared with the pointer fake, to prove what happened first.
  var order: OrderLog?
  var movesThenFails: Set<WindowID> = []
  /// Windows the window server still has although Accessibility does not list them.
  var elsewhere: Set<WindowID> = []
  /// Windows that are listed, but whose Accessibility element is no longer
  /// valid: a move says "the window is gone" although it is there.
  var staleWindows: Set<WindowID> = []
  /// Every frame that was set, in order.
  var moves: [(window: WindowID, frame: CGRect)] = []
  var broughtForward: [Int32] = []
  /// Windows that Accessibility lists only once their app was brought
  /// forward: they were on another desktop.
  var listedOnceInFront: [Int32: [WindowInfo]] = [:]
  var leftFullScreen: [WindowID] = []
  /// Runs before each move. Lets a test look at the journal at that moment.
  var beforeMove: (() -> Void)?
  /// Runs after each move that the window took, before the caller gets its
  /// answer. Lets a test close the window, or silence its app, once it has
  /// moved and before the step looks at what it did.
  var afterMove: (() -> Void)?
  /// Runs after each move that the window refused (``stuckWindows``,
  /// ``refuseOnce``), before the caller gets its answer, which is the frame the
  /// window kept. Lets a test close the window, or silence its app, as an app
  /// that is quitting does: it refuses a move, and is gone before the step
  /// looks at what the window did.
  var afterRefusedMove: (() -> Void)?
  /// The next move of these windows takes effect, and the window is gone before its answer.
  var takesThenGone: Set<WindowID> = []
  /// Runs before each listing of an app's windows. Lets a test open a
  /// window between two looks of one check.
  var beforeListing: (() -> Void)?
  /// How many of the next listings get no answer; counted down.
  var failNextListings = 0
  /// Frames that are refused the next time they are asked for, once each:
  /// the window stays where it is.
  var refuseOnce: [CGRect] = []
  /// Windows that answer a move with a frame that is not a number, and stay where they are.
  var answersNonsense: Set<WindowID> = []
  /// Accessibility was taken away: as on a real Mac, a listing is refused.
  var notPermitted = false

  func windows(of pid: Int32) throws -> [WindowInfo] {
    beforeListing?()
    if notPermitted { throw WindowPortError.notPermitted }
    if silentPIDs.contains(pid) { throw WindowPortError.noAnswer }
    if failNextListings > 0 {
      failNextListings -= 1
      throw WindowPortError.noAnswer
    }
    return windowsByPID[pid] ?? []
  }

  func setFrame(_ frame: CGRect, window: WindowID, pid: Int32) throws -> CGRect {
    if silentPIDs.contains(pid) { throw WindowPortError.noAnswer }
    // As on a real Mac: a window whose number could not be read cannot be moved by it.
    if window == 0 || staleWindows.contains(window) { throw WindowPortError.windowGone }
    beforeMove?()
    guard let index = windowsByPID[pid]?.firstIndex(where: { $0.id == window }) else { throw WindowPortError.windowGone }
    let old = windowsByPID[pid]![index]
    moves.append((window, frame))
    order?.events.append("move")
    if answersNonsense.contains(window) { return CGRect(x: CGFloat.nan, y: old.frame.minY, width: old.frame.width, height: old.frame.height) }
    if stuckWindows.contains(window) {
      afterRefusedMove?()
      return old.frame
    }
    if let refused = refuseOnce.firstIndex(of: frame) {
      refuseOnce.remove(at: refused)
      afterRefusedMove?()
      return old.frame
    }
    var taken = frame
    if let minimum = minimumSizes[window] {
      taken.size.width = max(taken.width, minimum.width)
      taken.size.height = max(taken.height, minimum.height)
    }
    if let maximum = maximumSizes[window] {
      taken.size.width = min(taken.width, maximum.width)
      taken.size.height = min(taken.height, maximum.height)
    }
    windowsByPID[pid]![index] = WindowInfo(
      id: old.id, pid: old.pid, title: old.title, frame: taken, isStandard: old.isStandard, isMinimized: old.isMinimized,
      isFullScreen: old.isFullScreen)
    afterMove?()
    if movesThenFails.remove(window) != nil { throw WindowPortError.noAnswer }
    if takesThenGone.remove(window) != nil {
      windowsByPID[pid]?.removeAll { $0.id == window }
      throw WindowPortError.windowGoneAfterMove
    }
    return taken
  }

  func exists(window: WindowID) -> Bool {
    elsewhere.contains(window) || windowsByPID.values.contains { $0.contains { $0.id == window } }
  }

  func leaveFullScreen(window: WindowID, pid: Int32) throws {
    leftFullScreen.append(window)
    guard let index = windowsByPID[pid]?.firstIndex(where: { $0.id == window }) else { return }
    let old = windowsByPID[pid]![index]
    windowsByPID[pid]![index] = WindowInfo(id: old.id, pid: old.pid, title: old.title, frame: old.frame, isFullScreen: false)
  }

  func bringForward(pid: Int32) {
    broughtForward.append(pid)
    guard let windows = listedOnceInFront.removeValue(forKey: pid) else { return }
    windowsByPID[pid] = windows
    elsewhere.subtract(windows.map(\.id))
  }

  /// The frame a window has right now.
  func frame(of window: WindowID) -> CGRect? {
    windowsByPID.values.flatMap { $0 }.first { $0.id == window }?.frame
  }

  func replace(_ window: WindowInfo) {
    guard let index = windowsByPID[window.pid]?.firstIndex(where: { $0.id == window.id }) else {
      windowsByPID[window.pid, default: []].append(window)
      return
    }
    windowsByPID[window.pid]![index] = window
  }
}

final class FakeDisplays: DisplayPort {
  var displays: [RealDisplay] = [testDisplay]
  /// Percentages for which a virtual display cannot be made.
  var failingPercents: Set<Int> = []
  /// What stands in the way of every new level, and the way out; `nil` for nothing.
  var blocked: (detail: String, fix: String)?
  /// How many virtual displays a real display can carry (four free corners).
  var capacity = 4
  var created: [LevelKey] = []
  var removed: [UInt32] = []
  var evacuated: [LevelKey] = []
  /// Windows a test moves off a level, or leaves on it, when evacuation is asked.
  var evacuationMoved: [LevelKey: Int] = [:]
  var evacuationLeft: [LevelKey: Int] = [:]
  private var nextID: UInt32 = 1000
  private var owned: [UInt32: LevelKey] = [:]

  func realDisplays() -> [RealDisplay] { displays }

  func createLevel(on display: RealDisplay, percent: Int) throws -> (virtualDisplayID: UInt32, geometry: LevelGeometry) {
    if failingPercents.contains(percent) { throw DisplayPortError.unavailable("the test refuses \(percent)%") }
    if let blocked { throw DisplayPortError.blocked(blocked.detail, fix: blocked.fix) }
    nextID += 1
    created.append(LevelKey(realDisplayID: display.id, percent: percent))
    let size = LevelGeometry.virtualUsableSize(forRealUsable: display.usable.size, percent: percent)
    // Each virtual display sits far to the right, with a 30-point menu bar of its own.
    let origin = CGPoint(x: 10_000 * CGFloat(nextID - 1000), y: 2_000)
    let geometry = LevelGeometry(
      percent: percent, realBounds: display.bounds, realUsable: display.usable,
      virtualBounds: CGRect(x: origin.x, y: origin.y, width: size.width, height: size.height + 30),
      virtualUsable: CGRect(x: origin.x, y: origin.y + 30, width: size.width, height: size.height))
    owned[nextID] = LevelKey(realDisplayID: display.id, percent: percent)
    return (nextID, geometry)
  }

  /// Displays whose removal is refused, as a keeper that cannot be reached refuses it.
  var removalRefused: Set<UInt32> = []
  func removeLevel(_ level: LevelRecord) -> Bool {
    guard owned[level.virtualDisplayID] == level.key else { return true }
    if removalRefused.contains(level.virtualDisplayID) { return false }
    removed.append(level.virtualDisplayID)
    return true
  }
  func levelCapacity(on display: RealDisplay) -> Int { capacity }
  func evacuateForeignWindows(from level: LevelRecord) -> (moved: Int, left: Int)? {
    guard owned[level.virtualDisplayID] == level.key else { return (moved: 0, left: 0) }
    evacuated.append(level.key)
    return (moved: evacuationMoved[level.key] ?? 0, left: evacuationLeft[level.key] ?? 0)
  }
}

final class FakePresentation: PresentationPort {
  var coverError: Error?
  /// Runs before each cover. Lets a test change the world between a step's write ahead and its stills.
  var beforeCover: (() -> Void)?
  var presentError: Error?
  var covers: [[CoverRequest]] = []
  var uncovers = 0
  var settles = 0
  var presented: [LevelSnapshot] = []
  var prepared: [LevelSnapshot] = []
  var dismissed: [LevelKey] = []

  func cover(_ windows: [CoverRequest]) throws {
    beforeCover?()
    if let coverError { throw coverError }
    covers.append(windows)
  }
  func uncover() { uncovers += 1 }
  func settle() { settles += 1 }
  func prepare(level: LevelSnapshot) { prepared.append(level) }
  func present(level: LevelSnapshot, revealing: [WindowID]) throws {
    if let presentError { throw presentError }
    presented.append(level)
  }
  func dismiss(level: LevelKey) { dismissed.append(level) }
}

final class FakePointer: PointerPort {
  /// Whether the event tap is on.
  var running = true
  var isRunning: Bool { running }
  var left: [LevelKey] = []
  /// Shared with the window fake, to prove what happened first.
  var order: OrderLog?
  func leave(level: LevelKey) {
    left.append(level)
    order?.events.append("leave")
  }
}

/// A shared sequence of things fakes did, for tests that care what happened first.
final class OrderLog {
  var events: [String] = []
}

final class FakePermissions: PermissionPort {
  var accessibility = true
  var screenRecording = true
  func accessibilityGranted() -> Bool { accessibility }
  func screenRecordingGranted() -> Bool { screenRecording }
}

final class MemoryJournal: JournalStore {
  var journal = Journal()
  var saves = 0
  var failSaves = false
  /// What a save that fails for ``failSaves`` says.
  var saveError: Error = CocoaError(.fileWriteNoPermission)
  /// How many of the next saves fail; counted down. For a disk that is full for a moment.
  var failNextSaves = 0
  /// This many more saves succeed, and the one after them fails, once.
  var savesBeforeOneFailure: Int?
  /// The next save goes through and is told as failed, once. For a disk that took the file and did not confirm it.
  var tellsTheNextSaveAsFailed = false
  var loadError: Error?
  /// Recovery side files a test makes undecodable, surfaced as the pinned store surfaces them.
  var unreadableDisplacedEvidenceNames: [String] = []
  /// Recovery side files a test makes conflicted, surfaced as the pinned store surfaces them.
  var conflictedDisplacedEvidenceNames: [String] = []
  /// Where a damaged journal was moved to, and how often that was asked for.
  var quarantinedTo: String?
  var quarantines = 0
  /// Recovery evidence a replacement folder contributes to the next successful write, once.
  var replacementEvidence: Journal? {
    didSet {
      // Adoption removes the copy this store hands out; the evidence itself did not change.
      if replacementEvidence != nil, replacementEvidence != oldValue { evidenceVersion += 1 }
    }
  }
  /// Changes whenever replacement evidence appears or is adopted, as a file's bytes would.
  private var evidenceVersion = 0
  /// The state folder went away with its volume. A read finds no file there,
  /// as ``FileJournalStore/load()`` does then, and a write fails; what was on
  /// file stays for when the folder is back.
  var folderGone = false

  var folderIsReachable: Bool { !folderGone }

  /// Runs at the beginning of each read. Lets a test take the folder away in the middle of a comparison.
  var beforeLoad: (() -> Void)?
  /// Runs at the end of each read, when what it found is known. Lets a test bring the folder back in the middle of one.
  var afterLoad: (() -> Void)?
  /// Runs at the beginning of each write. Lets a test take the folder away after the writer checked it.
  var beforeSave: (() -> Void)?

  func load() throws -> Journal {
    beforeLoad?()
    defer { afterLoad?() }
    // As the pinned file store does: a folder that cannot be reached is an
    // unread record — an error — never an authoritative empty one.
    if folderGone { throw CocoaError(.fileNoSuchFile) }
    if let loadError { throw loadError }
    // As the file does: a title is kept in memory only, so a journal that is
    // read again has none; and a moment is kept to the second, so it reads
    // back without its fraction.
    var read = journal
    for index in read.entries.indices {
      read.entries[index].title = ""
      read.entries[index].stateSince = Date(timeIntervalSince1970: read.entries[index].stateSince.timeIntervalSince1970.rounded(.down))
    }
    return read
  }
  func quarantine() -> String? {
    quarantines += 1
    // As the file store does: a damaged file that was moved aside is no longer where the journal is read.
    if quarantinedTo != nil {
      journal = Journal()
      loadError = nil
    }
    return quarantinedTo
  }
  func measurementVersion() throws -> JournalMeasurementVersion {
    if folderGone { throw CocoaError(.fileNoSuchFile) }
    return JournalMeasurementVersion(value: "memory:\(evidenceVersion)")
  }

  func reconciled(with current: Journal) throws -> Journal {
    if folderGone { throw CocoaError(.fileNoSuchFile) }
    guard let replacement = replacementEvidence else { return current }
    replacementEvidence = nil
    var merged = current
    for entry in replacement.entries {
      let known = merged.entries.contains { existing in
        existing.pid == entry.pid && existing.windowNumber == entry.windowNumber
          && (existing.bundleID == entry.bundleID || existing.bundleID.isEmpty || entry.bundleID.isEmpty)
      }
      if !known { merged.entries.append(entry) }
    }
    let knownLevels = Set(merged.levels.map(\.key))
    merged.levels.append(contentsOf: replacement.levels.filter { !knownLevels.contains($0.key) })
    return merged
  }

  @discardableResult func save(_ journal: Journal) throws -> Journal {
    try save(journal, expectedVersion: nil)
  }

  @discardableResult func save(_ journal: Journal, matching version: JournalMeasurementVersion) throws -> Journal {
    try save(journal, expectedVersion: version)
  }

  @discardableResult private func save(_ journal: Journal, expectedVersion: JournalMeasurementVersion?) throws -> Journal {
    beforeSave?()
    if let expectedVersion, try measurementVersion() != expectedVersion { throw JournalError.changedWhileMeasuring }
    if folderGone { throw CocoaError(.fileNoSuchFile) }
    if failSaves { throw saveError }
    if failNextSaves > 0 {
      failNextSaves -= 1
      throw CocoaError(.fileWriteOutOfSpace)
    }
    if let left = savesBeforeOneFailure {
      savesBeforeOneFailure = left > 0 ? left - 1 : nil
      if left == 0 { throw CocoaError(.fileWriteOutOfSpace) }
    }
    var written = journal
    if let replacement = replacementEvidence {
      replacementEvidence = nil
      for entry in replacement.entries {
        let known = written.entries.contains { existing in
          existing.pid == entry.pid && existing.windowNumber == entry.windowNumber
            && (existing.bundleID == entry.bundleID || existing.bundleID.isEmpty || entry.bundleID.isEmpty)
        }
        if !known { written.entries.append(entry) }
      }
      let knownLevels = Set(written.levels.map(\.key))
      written.levels.append(contentsOf: replacement.levels.filter { !knownLevels.contains($0.key) })
    }
    self.journal = written
    saves += 1
    if tellsTheNextSaveAsFailed {
      tellsTheNextSaveAsFailed = false
      throw CocoaError(.fileWriteUnknown)
    }
    return written
  }
}

final class MemorySettings: SettingsStore {
  var settings = Settings()
  /// Whether the folder that holds the settings is away with its volume.
  var folderGone = false
  /// How many of the next saves fail; counted down.
  var failNextSaves = 0
  /// Runs before each read. Lets a test take the volume away after the journal's read is already done.
  var beforeLoad: (() -> Void)?
  /// Runs at the end of each read. Lets a test bring the folder back while the start is reading settings.
  var afterLoad: (() -> Void)?
  func load() -> Settings {
    beforeLoad?()
    defer { afterLoad?() }
    return folderGone ? Settings() : settings
  }
  func save(_ settings: Settings) throws {
    if folderGone { throw CocoaError(.fileWriteNoPermission) }
    if failNextSaves > 0 {
      failNextSaves -= 1
      throw CocoaError(.fileWriteOutOfSpace)
    }
    self.settings = settings
  }
}

final class FakeClock: EngineClock {
  var now = Date(timeIntervalSince1970: 1_800_000_000)
  func advance(_ seconds: TimeInterval) { now = now.addingTimeInterval(seconds) }
}

/// A Mac with one display, as the engine sees it.
final class World {
  let apps = FakeApps()
  let windows = FakeWindows()
  let displays = FakeDisplays()
  let presentation = FakePresentation()
  let pointer = FakePointer()
  let permissions = FakePermissions()
  let journal = MemoryJournal()
  let settings = MemorySettings()
  let clock = FakeClock()
  /// What the pointer and window fakes did, in order.
  let order = OrderLog()

  /// A new engine over this world, as after a launch of the tool.
  func makeEngine() -> ZoomEngine {
    pointer.order = order
    windows.order = order
    return ZoomEngine(
      ports: EnginePorts(
        apps: apps, windows: windows, displays: displays, presentation: presentation, pointer: pointer,
        permissions: permissions, journal: journal, settings: settings, clock: clock))
  }

  /// Starts an app with one window and puts it in front.
  @discardableResult
  func launch(_ app: AppIdentity, window: WindowID, title: String = "Main", frame: CGRect) -> WindowInfo {
    if !apps.running.contains(app) { apps.running.append(app) }
    apps.front = app
    let info = WindowInfo(id: window, pid: app.pid, title: title, frame: frame)
    windows.windowsByPID[app.pid, default: []].append(info)
    return info
  }

  /// The failure of a reply, or `nil` when it succeeded.
  static func failure(_ reply: Result<ZoomOutcome, MSFailure>) -> MSFailure? {
    if case .failure(let failure) = reply { return failure }
    return nil
  }

  /// The outcome of a reply, or `nil` when it failed.
  static func outcome(_ reply: Result<ZoomOutcome, MSFailure>) -> ZoomOutcome? {
    if case .success(let outcome) = reply { return outcome }
    return nil
  }
}
