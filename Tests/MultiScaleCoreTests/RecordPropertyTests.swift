import CoreGraphics
import Foundation
import Testing

@testable import MultiScaleCore

// Properties of the record on disk (the journal): it is true when the tool owes nothing, it names every window that is
// away, and a window that cannot come back is told. The walk takes the volume away and brings it back at any moment,
// also in the middle of an event, which is where a record is most likely to be wrong.

private let homebrewFrame = CGRect(x: 220, y: 225, width: 900, height: 632)

/// The windows the journal names, as one line each, so that two journals can be compared and shown.
private func windowsAway(in journal: Journal) -> [String] {
  journal.entries.map { "\($0.windowNumber)/\($0.pid)/\($0.state.rawValue)/\($0.percent)/\(Int($0.realFrame.width))" }.sorted()
}

/// Two apps, a copy of one of them that may start, and a volume that comes and goes in the middle of events.
///
/// Processes 100 (Homebrew) and 200 (Notes) run from the start; 101 is a copy of Homebrew that an event may start.
/// The walk plays one random event at a time and keeps a list of them in words, which is what a failure shows.
private final class VolumeWalk {
  let world = World()
  private(set) var engine: ZoomEngine!
  private var random: SequenceRandom
  private(set) var events: [String] = []
  /// How often the volume may still go away or come back inside an event: a volume that flickers all day is a
  /// different case, and a sequence that flips it ten times says little about the tool.
  private var flipsLeft = 4
  private var copyRuns = false
  /// The first window that was on a virtual display and that the file did not name, in words.
  private(set) var unnamedWindow: String?

  init(seed: UInt64) {
    random = SequenceRandom(seed: seed, property: "walk over a volume that comes and goes")
    world.launch(homebrew, window: 11, frame: homebrewFrame)
    world.launch(notes, window: 21, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    if random.coin() { world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 } }
    // Each of these is a moment inside an event at which the volume may go away or come back.
    world.windows.beforeMove = { [unowned self] in self.moment("move") }
    world.windows.beforeListing = { [unowned self] in self.moment("listing") }
    world.presentation.beforeCover = { [unowned self] in self.moment("cover") }
    world.journal.beforeLoad = { [unowned self] in self.moment("read of the file") }
    world.journal.afterLoad = { [unowned self] in self.moment("end of the read") }
    engine = world.makeEngine()
  }

  /// Plays one random event.
  func playOneEvent() {
    switch random.below(19) {
    case 0:
      world.journal.folderGone.toggle()
      events.append(world.journal.folderGone ? "volume gone" : "volume back")
    case 1:
      let step = random.pick([110, 125, 150])
      events.append("zoom Homebrew to \(step)%")
      _ = engine.apply(.pid(100), .percent(step))
    case 2:
      let step = random.pick([110, 125, 150])
      events.append("zoom Notes to \(step)%")
      _ = engine.apply(.pid(200), .percent(step))
    case 3:
      events.append("reset Homebrew")
      _ = engine.apply(.pid(100), .reset)
    case 4:
      events.append("reset Notes")
      _ = engine.apply(.pid(200), .reset)
    case 5:
      events.append("check")
      world.clock.advance(2)
      _ = engine.handle(.tick)
    case 6:
      events.append("half a minute passes")
      world.clock.advance(31)
      _ = engine.handle(.tick)
    case 7:
      events.append("restore all")
      _ = engine.restoreAll(reason: .userRequest)
    case 8:
      events.append("displays change")
      _ = engine.handle(.displaysChanging)
    case 9:
      events.append("displays settle")
      _ = engine.handle(.displaysSettled)
    case 10:
      events.append("session pauses")
      _ = engine.handle(.sessionWillPause)
    case 11:
      events.append("session resumes")
      _ = engine.handle(.sessionResumed)
    case 12:
      world.pointer.running.toggle()
      events.append("event tap \(world.pointer.running ? "on" : "off")")
    case 13:
      world.presentation.presentError = world.presentation.presentError == nil ? PresentationError.captureFailed("no picture") : nil
      events.append("live picture \(world.presentation.presentError == nil ? "works" : "fails")")
    case 14:
      world.presentation.coverError = world.presentation.coverError == nil ? PresentationError.captureFailed("no still") : nil
      events.append("stills \(world.presentation.coverError == nil ? "work" : "fail")")
    case 15:
      world.windows.silentPIDs = world.windows.silentPIDs.isEmpty ? [100] : []
      events.append("Homebrew \(world.windows.silentPIDs.isEmpty ? "answers" : "silent")")
    case 16:
      world.windows.stuckWindows = world.windows.stuckWindows.isEmpty ? [11, 21] : []
      events.append("windows \(world.windows.stuckWindows.isEmpty ? "move again" : "stay where they are")")
    case 17:
      guard !copyRuns else { break }
      copyRuns = true
      let copy = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
      events.append("a copy of Homebrew starts as process 101")
      world.launch(copy, window: 12, title: "Second", frame: CGRect(x: 300, y: 225, width: 800, height: 600))
      _ = engine.handle(.appLaunched(copy))
      _ = engine.handle(.windowsChanged(pid: 101))
    default:
      // A start needs the volume: the agent's lock lies there. The hooks rest while the engine reads the record.
      guard !world.journal.folderGone else { break }
      events.append("the tool starts again")
      let hooks = (world.windows.beforeListing, world.journal.beforeLoad, world.journal.afterLoad)
      (world.windows.beforeListing, world.journal.beforeLoad, world.journal.afterLoad) = (nil, nil, nil)
      engine = world.makeEngine()
      (world.windows.beforeListing, world.journal.beforeLoad, world.journal.afterLoad) = hooks
      // As the agent starts (AgentRuntime.recoverFromEarlierRun): what an earlier run left away is put back first, and
      // nothing new is zoomed while a window is still away.
      if !engine.currentJournal.outstanding.isEmpty { _ = engine.restoreAll(reason: .afterCrash) }
      if engine.startupFailure == nil, engine.currentJournal.outstanding.isEmpty { _ = engine.reapplyRemembered() }
    }
    noteAWindowTheFileDoesNotName()
  }

  /// Where the file and the engine disagree, in words; `nil` when they agree, or when the tool says that it owes the
  /// write (or cannot read the record), which is the tool being honest and not a fault.
  func disagreement() -> String? {
    guard engine.unwrittenRecordFailure() == nil, engine.unreadableRecordFailure() == nil else { return nil }
    let inMemory = windowsAway(in: engine.currentJournal)
    let onTheVolume = windowsAway(in: world.journal.journal)
    return inMemory == onTheVolume ? nil : "the engine knows \(inMemory), the file says \(onTheVolume)"
  }

  /// The windows that sit on a virtual display, which is where a window that is away sits.
  func windowsOnVirtualDisplays() -> [WindowInfo] {
    world.windows.windowsByPID.sorted { $0.key < $1.key }.flatMap(\.value).filter { window in
      !testDisplay.bounds.contains(CGPoint(x: window.frame.midX, y: window.frame.midY))
    }
  }

  /// A moment inside an event: the volume may go away or come back, and a window that is away has to be on record.
  private func moment(_ name: String) {
    noteAWindowTheFileDoesNotName()
    guard flipsLeft > 0, random.oneIn(14) else { return }
    flipsLeft -= 1
    world.journal.folderGone.toggle()
    events.append("[\(world.journal.folderGone ? "volume gone" : "volume back") at the \(name)]")
  }

  /// Notes the first window that is on a virtual display and that the file on the volume does not name.
  ///
  /// The file is `world.journal.journal`: what was written last, which stays what it was while the volume is gone.
  private func noteAWindowTheFileDoesNotName() {
    guard unnamedWindow == nil else { return }
    let named = Set(world.journal.journal.entries.filter { $0.state != .record }.map { "\($0.pid)/\($0.windowNumber)" })
    for window in windowsOnVirtualDisplays() where !named.contains("\(window.pid)/\(window.id)") {
      unnamedWindow = "window \(window.id) of process \(window.pid) is on a virtual display and the file does not name it"
      return
    }
  }
}

@Suite("Properties of the record on disk")
struct RecordProperties {
  @Test("The record on disk names every window that is away unless the tool says it owes the write, whatever the volume does")
  func theRecordOnDiskIsTrueWhenNothingIsOwed() {
    // Arrange: a walk for each seed, in a world of its own
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      let walk = VolumeWalk(seed: seed)

      // Act: fourteen random events, stopping at the first one after which the file and the engine disagree
      var broken = walk.disagreement()
      var after = "the tool starts"
      for _ in 0..<14 where broken == nil {
        walk.playOneEvent()
        after = walk.events.last ?? after
        broken = walk.disagreement()
      }

      // Assert: they agree after every event, unless the tool says that it owes the write
      found.played()
      if let broken { found.add(seed: seed, what: "after '\(after)': \(broken)", events: walk.events) }
      if found.isFull { break }
    }
    found.expectNone(
      invariant: "The record on disk never names fewer windows away than the engine knows: when the tool owes no write, the file says what the engine knows.",
      filter: "RecordProperties/theRecordOnDiskIsTrueWhenNothingIsOwed"
    )
  }

  @Test("A window on a virtual display is always on record: the file names it before it moves and for as long as it is away")
  func aWindowOnAVirtualDisplayIsAlwaysOnRecord() {
    // Arrange
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      let walk = VolumeWalk(seed: seed)

      // Act: fourteen random events; the walk looks at the file at every move and after every event
      for _ in 0..<14 where walk.unnamedWindow == nil { walk.playOneEvent() }

      // Assert
      found.played()
      if let broken = walk.unnamedWindow { found.add(seed: seed, what: broken, events: walk.events) }
      if found.isFull { break }
    }
    found.expectNone(
      invariant: "A window on a virtual display always has a record: the file on the volume names it.",
      filter: "RecordProperties/aWindowOnAVirtualDisplayIsAlwaysOnRecord"
    )
  }

  @Test("A window that cannot be put back is named by the restore and stays on record, and comes back at the next try once it can")
  func aWindowThatCannotComeBackIsToldAndComesBackLater() {
    // Arrange
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      let walk = VolumeWalk(seed: seed)
      var broken: String?

      // Act: fourteen random events, then the user asks for every window back with the obstacles still there
      for _ in 0..<14 { walk.playOneEvent() }
      let report = walk.engine.restoreAll(reason: .userRequest)
      let stillAway = walk.windowsOnVirtualDisplays()
      let owed = Set(walk.engine.currentJournal.entries.filter { $0.state == .unresolved }.map { "\($0.pid)/\($0.windowNumber)" })

      // Assert: each window that is still away is named in the notice and on record, and the snapshot says so
      if !stillAway.isEmpty && (report.isComplete || report.missing.count < stillAway.count || !walk.engine.snapshot.hasUnresolvedWindows) {
        broken = "\(stillAway.count) window(s) stay away and the restore names \(report.missing.count)"
      } else if let lost = stillAway.first(where: { !owed.contains("\($0.pid)/\($0.id)") }) {
        broken = "window \(lost.id) of process \(lost.pid) stays away and is not on record as owed"
      }

      // Act: the obstacles end, the user presses "Try again"
      if broken == nil {
        walk.world.windows.silentPIDs = []
        walk.world.windows.stuckWindows = []
        walk.world.presentation.coverError = nil
        walk.world.journal.folderGone = false
        let again = walk.engine.retryUnresolved()
        // Assert: every window is back, and the notice says so
        if let away = walk.windowsOnVirtualDisplays().first {
          broken = "window \(away.id) of process \(away.pid) is still away after 'Try again' with no obstacle left"
        } else if !again.isComplete {
          broken = "'Try again' names \(again.missing.count) window(s) although none is away"
        }
      }
      found.played()
      if let broken { found.add(seed: seed, what: broken, events: walk.events + ["restore all", "obstacles end", "Try again"]) }
      if found.isFull { break }
    }
    found.expectNone(
      invariant:
        "A window on a virtual display always has a way back, with a notice: a restore names the windows it could not put back, and \"Try again\" puts them back once nothing is in the way.",
      filter: "RecordProperties/aWindowThatCannotComeBackIsToldAndComesBackLater"
    )
  }
}
