import CoreGraphics
import Foundation
import Testing

@testable import MultiScaleCore

// Properties of what the user does by hand (a reset, "Restore all windows", a zoom) and of how the tool ends (a quit).
// They share one random walk: an app, sometimes with a second copy, on a Mac whose permissions, volume and picture come
// and go. Each test watches that walk for one invariant of docs/invariants.md.

private let homebrewFrame = CGRect(x: 220, y: 225, width: 900, height: 632)
private let copyFrame = CGRect(x: 300, y: 225, width: 800, height: 600)

/// The windows the journal names, as one line each, so that two journals can be compared and shown.
private func windowsAway(in journal: Journal) -> [String] {
  journal.entries.map { "\($0.windowNumber)/\($0.pid)/\($0.state.rawValue)/\($0.percent)/\(Int($0.realFrame.width))" }.sorted()
}

/// What an event can have changed behind the user's back: the steps the processes are zoomed to, by process number, and
/// the step that is remembered for Homebrew.
private struct ZoomsBefore {
  let steps: [Int32: Int]
  let remembered: Int

  init(_ engine: ZoomEngine) {
    steps = Dictionary(uniqueKeysWithValues: engine.snapshot.apps.map { ($0.app.pid, $0.requestedStep) })
    remembered = engine.currentSettings.step(for: "sh.brew.app")
  }

  /// The first process that an event the user did not cause zoomed to another percentage than the one that was remembered
  /// before the event, in words; `nil` when there is none.
  ///
  /// Whatever the tool zooms by itself (a retry, a launch's wait, the zooms after a change of displays) it zooms to the
  /// percentage remembered at that moment. An older one, such as the one that was refused at the start, is a retry that
  /// undid what the user did with another copy since. (A zoom also remembers its percentage, so the one remembered after
  /// the event would pass for right.)
  func staleZoom(in engine: ZoomEngine) -> String? {
    for app in engine.snapshot.apps.sorted(by: { $0.app.pid < $1.app.pid }) where steps[app.app.pid] != app.requestedStep && app.requestedStep != remembered {
      return "process \(app.app.pid) was zoomed to \(app.requestedStep)% by the tool itself while \(remembered)% was remembered"
    }
    return nil
  }
}

/// One app and, sometimes, a copy of it, over a world that fails in every way the engine has a word for.
///
/// Processes 100 (Homebrew) and 101 (its copy, when it runs) are the ones the user zooms and resets. The walk plays
/// one random event at a time and keeps a list of them in words, which is what a failure shows.
private final class HandWalk {
  let world: World
  let engine: ZoomEngine
  private var random: SequenceRandom
  private(set) var events: [String] = []
  /// The processes the user reset by hand, or asked every window back for, and that nothing may zoom since.
  private var heldAtTheBase: Set<Int32> = []
  /// What was wrong the first time the tool undid what the user did by hand, in words.
  private(set) var broken: String?

  init(seed: UInt64) {
    var random = SequenceRandom(seed: seed, property: "walk of the user's hand")
    let world = World()
    world.launch(homebrew, window: 11, frame: homebrewFrame)
    var events: [String] = []
    if random.coin() {
      world.launch(AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew"), window: 12, title: "Second", frame: copyFrame)
      events.append("a copy of Homebrew runs as process 101")
    }
    if random.coin() {
      world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
      events.append("125% is remembered for Homebrew")
    }
    let engine = world.makeEngine()
    // Not all of it at once: the tool starts with or without obstacles.
    if random.coin() {
      world.pointer.running = false
      events.append("event tap off")
    }
    if random.coin() {
      world.presentation.presentError = PresentationError.captureFailed("no picture")
      events.append("no live picture")
    }
    if random.coin() {
      world.windows.silentPIDs = [100]
      events.append("Homebrew silent")
    }
    _ = engine.reapplyRemembered()
    events.append("the tool starts")
    self.world = world
    self.engine = engine
    self.random = random
    self.events = events
  }

  /// Plays one random event, then looks for what the tool did behind the user's back.
  func playOneEvent() {
    let before = ZoomsBefore(engine)
    var byTheUser = false
    switch random.below(16) {
    case 0:
      events.append("volume gone")
      world.journal.folderGone = true
    case 1:
      events.append("volume back")
      world.journal.folderGone = false
    case 2:
      let pid = process()
      let step = random.pick([110, 125, 150])
      events.append("zoom \(pid) to \(step)%")
      byTheUser = true
      // A zoom by hand ends the hold, whether it works or not: it is the user's newest word.
      held(pid, release: true)
      _ = engine.apply(.pid(pid), .percent(step))
    case 3:
      let pid = process()
      events.append("reset \(pid)")
      byTheUser = true
      if case .success = engine.apply(.pid(pid), .reset) { held(pid, release: false) }
    case 4, 5, 6:
      events.append("check")
      world.clock.advance(2)
      _ = engine.handle(.tick)
    case 7:
      world.pointer.running.toggle()
      events.append("event tap \(world.pointer.running ? "on" : "off")")
    case 8:
      world.presentation.presentError = world.presentation.presentError == nil ? PresentationError.captureFailed("no picture") : nil
      events.append("live picture \(world.presentation.presentError == nil ? "works" : "fails")")
    case 9:
      world.windows.silentPIDs = world.windows.silentPIDs.isEmpty ? [100] : []
      events.append("Homebrew \(world.windows.silentPIDs.isEmpty ? "answers" : "silent")")
    case 10:
      events.append("restore all")
      byTheUser = true
      _ = engine.restoreAll(reason: .userRequest)
      // Every window was asked back: nothing may zoom an app again behind that, until something starts the zooms again.
      heldAtTheBase = [100, 101]
    case 11:
      events.append("displays change and settle")
      heldAtTheBase = []
      _ = engine.handle(.displaysChanging)
      _ = engine.handle(.displaysSettled)
    case 12:
      events.append("session pauses and resumes")
      heldAtTheBase = []
      _ = engine.handle(.sessionWillPause)
      _ = engine.handle(.sessionResumed)
    case 13:
      toggleMinimized(of: random.coin() ? 11 : 12)
    case 14:
      events.append("Homebrew comes to the front")
      _ = engine.handle(.appActivated(pid: 100))
    default:
      events.append("half a minute passes")
      world.clock.advance(31)
      _ = engine.handle(.tick)
    }
    // Assert, for the walks that watch the user's hand: a process the user put at 100% is at 100%, and what the tool
    // zooms by itself is the zoom that is remembered now.
    if let pid = heldAtTheBase.sorted().first(where: { engine.snapshot.zoom(ofPID: $0) != nil }) {
      broken = "process \(pid) is zoomed to \(engine.snapshot.zoom(ofPID: pid)?.appliedPercent ?? 0)% after its reset"
    } else if !byTheUser {
      broken = before.staleZoom(in: engine)
    }
  }

  /// The volume comes back, the obstacles end, and one check passes: the end of a day.
  func endTheDay() {
    world.journal.folderGone = false
    world.presentation.presentError = nil
    world.windows.silentPIDs = []
    world.clock.advance(2)
    _ = engine.handle(.tick)
    events.append("volume back, picture works, Homebrew answers, one check")
  }

  /// Process 100, or 101 when it runs.
  private func process() -> Int32 { random.coin() ? 100 : 101 }

  private func held(_ pid: Int32, release: Bool) {
    if release { heldAtTheBase.remove(pid) } else { heldAtTheBase.insert(pid) }
  }

  /// Minimizes a window, or brings it back, and tells the engine as the system would.
  private func toggleMinimized(of window: UInt32) {
    guard let pid = world.windows.windowsByPID.first(where: { $0.value.contains { $0.id == window } })?.key,
      let info = world.windows.windowsByPID[pid]?.first(where: { $0.id == window })
    else { return }
    events.append("window \(window) \(info.isMinimized ? "comes back" : "is minimized")")
    world.windows.replace(WindowInfo(id: window, pid: pid, title: info.title, frame: info.frame, isMinimized: !info.isMinimized))
    _ = engine.handle(.windowsChanged(pid: pid))
  }
}

@Suite("Properties of what the user does by hand and of how the tool ends")
struct UserActionProperties {
  @Test("An app the user reset, or asked every window back for, stays at 100% against every retry, and no retry applies a zoom that is not the remembered one")
  func aResetByHandHoldsAgainstEveryRetry() {
    // Arrange: a walk for each seed, in a world of its own
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      let walk = HandWalk(seed: seed)

      // Act: twelve random events
      for _ in 0..<12 where walk.broken == nil { walk.playOneEvent() }

      // Assert
      found.played()
      if let broken = walk.broken { found.add(seed: seed, what: broken, events: walk.events) }
      if found.isFull { break }
    }
    found.expectNone(
      invariant: "The user's last action wins over any automatic retry: an app that was reset stays at 100%, "
        + "and what the tool zooms by itself is the zoom remembered at that moment.",
      filter: "UserActionProperties/aResetByHandHoldsAgainstEveryRetry"
    )
  }

  @Test(
    "A copy of an app that the user reset stays at 100% while the other copy is owed its zoom, zoomed, reset or checked, and no retry applies an older zoom")
  func aCopyThatWasResetStaysSo() {
    // Arrange: two copies of Homebrew, each owed its remembered 125% because the event tap was off at the start
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      var random = SequenceRandom(seed: seed, property: "a copy that was reset")
      let world = World()
      let copy = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
      world.launch(homebrew, window: 11, frame: homebrewFrame)
      world.launch(copy, window: 12, title: "Second", frame: copyFrame)
      world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
      let engine = world.makeEngine()
      world.pointer.running = false
      var events = ["125% is remembered for Homebrew, a copy runs as process 101", "event tap off", "the tool starts"]
      _ = engine.reapplyRemembered()
      var reset: Set<Int32> = []
      var broken: String?

      // Act: nine random events close together
      for _ in 0..<9 where broken == nil {
        let before = ZoomsBefore(engine)
        var byTheUser = false
        switch random.below(9) {
        case 0, 1:
          world.pointer.running.toggle()
          events.append("event tap \(world.pointer.running ? "on" : "off")")
        case 2, 3:
          let pid: Int32 = random.coin() ? 100 : 101
          events.append("reset \(pid)")
          byTheUser = true
          _ = engine.apply(.pid(pid), .reset)
          reset.insert(pid)
        case 4, 5:
          let pid: Int32 = random.coin() ? 100 : 101
          let step = random.pick([110, 150])
          events.append("zoom \(pid) to \(step)%")
          byTheUser = true
          reset.remove(pid)
          _ = engine.apply(.pid(pid), .percent(step))
        case 6, 7:
          events.append("check")
          world.clock.advance(2)
          _ = engine.handle(.tick)
        default:
          let window: UInt32 = random.coin() ? 11 : 12
          guard let pid = world.windows.windowsByPID.first(where: { $0.value.contains { $0.id == window } })?.key,
            let info = world.windows.windowsByPID[pid]?.first(where: { $0.id == window })
          else { break }
          events.append("window \(window) \(info.isMinimized ? "comes back" : "is minimized")")
          world.windows.replace(WindowInfo(id: window, pid: pid, title: info.title, frame: info.frame, isMinimized: !info.isMinimized))
        }

        // Assert: after each event, a process the user reset is not zoomed, and what the tool zoomed by itself is the
        // zoom that is remembered now
        if let pid = reset.sorted().first(where: { engine.snapshot.zoom(ofPID: $0) != nil }) {
          broken = "process \(pid) is zoomed to \(engine.snapshot.zoom(ofPID: pid)?.appliedPercent ?? 0)% after its reset"
        } else if !byTheUser {
          broken = before.staleZoom(in: engine)
        }
      }
      found.played()
      if let broken { found.add(seed: seed, what: broken, events: events) }
      if found.isFull { break }
    }
    found.expectNone(
      invariant: "The user's last action wins over any automatic retry: a copy that was reset stays at 100%, "
        + "and what the tool zooms by itself is the zoom remembered at that moment.",
      filter: "UserActionProperties/aCopyThatWasResetStaysSo"
    )
  }

  @Test("A record that could not be written because the volume was gone is written at the next check once the volume is back")
  func aWriteThatWasOwedIsWrittenOnceTheVolumeIsBack() {
    // Arrange
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      let walk = HandWalk(seed: seed)

      // Act: twelve random events, then the volume comes back and one check passes
      for _ in 0..<12 { walk.playOneEvent() }
      walk.endTheDay()

      // Assert: nothing is owed, and the file says what the engine knows
      found.played()
      let inMemory = windowsAway(in: walk.engine.currentJournal)
      let onTheVolume = windowsAway(in: walk.world.journal.journal)
      if walk.engine.unwrittenRecordFailure() != nil || inMemory != onTheVolume {
        let owed = walk.engine.unwrittenRecordFailure() == nil ? "nothing is owed" : "a write is still owed"
        found.add(seed: seed, what: "\(owed), the engine knows \(inMemory), the file says \(onTheVolume)", events: walk.events)
      }
      if found.isFull { break }
    }
    found.expectNone(
      invariant: "What the tool owes the record is written: once the volume is back, one check later the file says what the engine knows.",
      filter: "UserActionProperties/aWriteThatWasOwedIsWrittenOnceTheVolumeIsBack"
    )
  }

  @Test("A quit that says its record is written has written it, whatever the volume did before")
  func aQuitThatSaysWrittenDidWrite() {
    // Arrange
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      let walk = HandWalk(seed: seed)

      // Act: twelve random events, then a quit with its last write, tried twice as the agent does
      for _ in 0..<12 { walk.playOneEvent() }
      _ = walk.engine.restoreAll(reason: .quit)
      let written = walk.engine.writeJournalNow(tries: 2) {}

      // Assert: a write that is said to be done is on the volume
      found.played()
      let inMemory = windowsAway(in: walk.engine.currentJournal)
      let onTheVolume = windowsAway(in: walk.world.journal.journal)
      if written && inMemory != onTheVolume {
        found.add(seed: seed, what: "the quit says written, the engine knows \(inMemory), the file says \(onTheVolume)", events: walk.events + ["quit"])
      }
      if found.isFull { break }
    }
    found.expectNone(
      invariant: "A quit does not lie: when it says that its record is written, the file says what the engine knows.",
      filter: "UserActionProperties/aQuitThatSaysWrittenDidWrite"
    )
  }
}
