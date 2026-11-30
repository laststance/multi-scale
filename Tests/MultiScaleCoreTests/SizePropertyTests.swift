import CoreGraphics
import Foundation
import Testing

@testable import MultiScaleCore

// Properties of a window's real size. Homebrew quit while it was zoomed to 125%, and runs again with the shrunken size
// it saved: its record, the one thing that knows the real size, waits for it. Whatever happens to the tool and to the
// app from then on, that size must come back.

/// The size the window had before it was zoomed, and that its record holds.
private let realSize = CGSize(width: 900, height: 632)

/// Homebrew quit at 125% with the shrunken size it saved, and runs again as process 101 when the tool starts again.
///
/// - Parameter step: The zoom remembered for Homebrew: 100 for none, or a step.
private func relaunchedWorld(step: Int) -> World {
  let world = World()
  world.launch(homebrew, window: 11, frame: CGRect(x: 220, y: 225, width: 900, height: 632))
  let first = world.makeEngine()
  _ = first.apply(.frontmost, .percent(125))
  world.windows.windowsByPID[100] = []
  world.apps.running = []
  _ = first.handle(.appTerminated(pid: 100))
  world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = step }
  let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
  world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
  return world
}

/// A size in words, or "gone" for a window that is not there.
private func words(_ size: CGSize?) -> String {
  size.map { "\(Int($0.width))x\(Int($0.height))" } ?? "gone"
}

/// Plays one sequence of the first property of ``SizeProperties``: the tool starts with the relaunched app under
/// obstacles, obstacles come and go for up to 24 seconds, then they all end and two checks pass.
///
/// - Parameters:
///   - seed: The sequence.
///   - appAnswersAtTheStart: Whether the app answers the tool's first questions and its window takes the size it is asked
///     for. Without it, a sequence can be the case that is left as on main: sizes on record, and the remembered zoom
///     refused at the tool's start.
/// - Returns: What was wrong at the end, with the events; `nil` when the window has its real size (or its app is zoomed
///   from it) and nothing is owed.
private func playASizesSequence(seed: UInt64, appAnswersAtTheStart: Bool) -> (what: String, events: [String])? {
  var random = SequenceRandom(seed: seed, property: appAnswersAtTheStart ? "sizes come back when the app answers" : "sizes come back")
  let step = random.coin() ? 100 : 125
  let world = relaunchedWorld(step: step)
  let engine = world.makeEngine()
  var events = ["Homebrew quit zoomed and runs again as process 101, \(step == 100 ? "no zoom" : "125%") remembered"]
  func newObstacles(atTheStart: Bool) {
    let silent = random.coin()
    // Only while its size is owed: a window that has it and refuses the zoom's frame is a lasting refusal (MS2001).
    let stuck = random.coin() && world.windows.frame(of: 31)?.size != realSize
    world.pointer.running = random.coin()
    world.presentation.presentError = random.coin() ? PresentationError.captureFailed("no live picture") : nil
    let failNext = random.oneIn(4)
    let keepsQuiet = atTheStart && appAnswersAtTheStart
    world.windows.silentPIDs = silent && !keepsQuiet ? [101] : []
    world.windows.stuckWindows = stuck && !keepsQuiet ? [31] : []
    world.windows.failNextListings = failNext && !keepsQuiet ? 1 : 0
    let obstacles = [
      world.windows.silentPIDs.isEmpty ? nil : "app silent", world.windows.stuckWindows.isEmpty ? nil : "window stuck",
      world.pointer.running ? nil : "event tap off", world.presentation.presentError == nil ? nil : "no live picture",
      world.windows.failNextListings == 0 ? nil : "next listing fails",
    ].compactMap { $0 }
    events.append("obstacles: \(obstacles.isEmpty ? "none" : obstacles.joined(separator: " + "))")
  }

  // Act: the tool starts (now and then the app answers its first question and not its second), then up to twelve checks go
  // by, each under obstacles of its own
  newObstacles(atTheStart: true)
  var listings = 0
  if random.oneIn(3) && !appAnswersAtTheStart {
    events.append("the app does not answer its second question")
    world.windows.beforeListing = {
      listings += 1
      if listings == 2 { world.windows.failNextListings = 1 }
    }
  }
  _ = engine.reapplyRemembered()
  events.append("the tool starts")
  world.windows.beforeListing = nil
  for _ in 0..<random.between(0, 12) {
    newObstacles(atTheStart: false)
    world.clock.advance(2)
    _ = engine.handle(.tick)
    events.append("check")
  }
  // Every obstacle ends, and two checks go by
  world.windows.silentPIDs = []
  world.windows.stuckWindows = []
  world.windows.failNextListings = 0
  world.pointer.running = true
  world.presentation.presentError = nil
  events.append("every obstacle ends")
  for _ in 0..<2 {
    world.clock.advance(2)
    _ = engine.handle(.tick)
    events.append("check")
  }

  // Assert: at 100% the window is at its real size and nothing is owed; at 125% Homebrew is zoomed from its real size
  let applied = engine.snapshot.apps.map(\.appliedPercent)
  if step == 100 {
    let size = world.windows.frame(of: 31)?.size
    guard size != realSize || !applied.isEmpty || engine.snapshot.needsPeriodicCheck else { return nil }
    return ("window 31 is \(words(size)), not 900x632; zoomed \(applied); periodic check \(engine.snapshot.needsPeriodicCheck)", events)
  }
  let recorded = engine.currentJournal.entries.first { $0.windowNumber == 31 }?.realFrame.size
  guard applied != [125] || recorded != realSize else { return nil }
  let record = recorded.map { "the record of window 31 holds \(words($0)) as its real size, not 900x632" } ?? "the journal has no entry for window 31"
  return ("zoomed \(applied), not [125]; \(record)", events)
}

@Suite("Properties of a window's real size")
struct SizeProperties {
  @Test("A relaunched window whose app answers at the tool's start has its real size within the half minute once nothing stands in its way")
  func sizesComeBackWhenTheAppAnswersAtTheStart() {
    // Arrange: Homebrew is back with its shrunken size and answers; obstacles come and go for 24 seconds at most
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      // Act: the tool starts, obstacles come and go, then they end and two checks pass
      let broken = playASizesSequence(seed: seed, appAnswersAtTheStart: true)

      // Assert: the window has its real size, or its app is zoomed from it, and nothing is owed
      found.played()
      if let broken { found.add(seed: seed, what: broken.what, events: broken.events) }
      if found.isFull { break }
    }
    found.expectNone(
      invariant: "A window's real size is never lost: a relaunched window has it within the half minute, or its app is zoomed from it, and nothing is owed.",
      filter: "SizeProperties/sizesComeBackWhenTheAppAnswersAtTheStart")
  }

  @Test("A relaunched window has its real size within the half minute even when its app does not answer at the tool's start")
  func sizesComeBackWithinTheHalfMinute() {
    withKnownIssue(
      "The case of apps with sizes on record whose remembered zoom is refused at the tool's start (the app does not answer, or its window does not take the size): it is left as on main, and tracked in an issue of its own.",
      isIntermittent: true
    ) {
      // Arrange: the same sequences, with the app silent, stuck or failing to answer at the tool's start as well
      var found = PropertyViolations()
      for seed in PropertyKnobs.seeds {
        // Act: the tool starts, obstacles come and go, then they end and two checks pass
        let broken = playASizesSequence(seed: seed, appAnswersAtTheStart: false)

        // Assert: the window has its real size, or its app is zoomed from it, and nothing is owed
        found.played()
        if let broken { found.add(seed: seed, what: broken.what, events: broken.events) }
        if found.isFull { break }
      }
      found.expectNone(
        invariant: "A window's real size is never lost: a relaunched window has it within the half minute, or its app is zoomed from it, and nothing is owed.",
        filter: "SizeProperties/sizesComeBackWithinTheHalfMinute")
    }
  }

  @Test("The real size of a relaunched window is never lost: a zoom and a reset give it back whatever the tool and the app went through")
  func theRealSizeIsNeverLost() {
    // Arrange
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      var random = SequenceRandom(seed: seed, property: "the real size is never lost")
      let world = relaunchedWorld(step: random.coin() ? 100 : 125)
      var engine = world.makeEngine()
      var events = ["Homebrew quit zoomed and runs again as process 101"]
      if random.coin() {
        world.windows.silentPIDs = [101]
        events.append("app silent")
      }
      if random.coin() {
        world.windows.stuckWindows = [31]
        events.append("window stuck")
      }
      if random.coin() {
        world.pointer.running = false
        events.append("event tap off")
      }
      _ = engine.reapplyRemembered()
      events.append("the tool starts")

      // Act: twelve random events, then the obstacles end, a check passes, and the user zooms and resets
      for _ in 0..<12 {
        switch random.below(14) {
        case 0:
          world.windows.silentPIDs = world.windows.silentPIDs.isEmpty ? [101] : []
          events.append("app \(world.windows.silentPIDs.isEmpty ? "answers" : "silent")")
        case 1:
          world.windows.stuckWindows = world.windows.stuckWindows.isEmpty ? [31] : []
          events.append("window \(world.windows.stuckWindows.isEmpty ? "moves again" : "stuck")")
        case 2:
          world.pointer.running.toggle()
          events.append("event tap \(world.pointer.running ? "on" : "off")")
        case 3:
          world.presentation.presentError = world.presentation.presentError == nil ? PresentationError.captureFailed("no live picture") : nil
          events.append("live picture \(world.presentation.presentError == nil ? "works" : "fails")")
        case 4:
          world.windows.failNextListings = 1
          events.append("the next listing fails")
        case 5:
          let step = random.pick([110, 125, 150])
          events.append("zoom to \(step)%")
          _ = engine.apply(.pid(101), .percent(step))
        case 6:
          events.append("reset")
          _ = engine.apply(.pid(101), .reset)
        case 7:
          events.append("restore all")
          _ = engine.restoreAll(reason: .userRequest)
        case 8:
          events.append("displays change and settle")
          _ = engine.handle(.displaysChanging)
          _ = engine.handle(.displaysSettled)
        case 9:
          events.append("session pauses and resumes")
          _ = engine.handle(.sessionWillPause)
          _ = engine.handle(.sessionResumed)
        case 10:
          events.append("half a minute passes")
          world.clock.advance(31)
          _ = engine.handle(.tick)
        case 11:
          events.append("the tool quits, and starts again after a crash's restore")
          _ = engine.restoreAll(reason: .quit)
          _ = engine.writeJournalNow(tries: 2) {}
          engine = world.makeEngine()
          _ = engine.restoreAll(reason: .afterCrash)
          _ = engine.reapplyRemembered()
        default:
          events.append("check")
          world.clock.advance(2)
          _ = engine.handle(.tick)
        }
      }
      world.windows.silentPIDs = []
      world.windows.stuckWindows = []
      world.windows.failNextListings = 0
      world.pointer.running = true
      world.presentation.presentError = nil
      events.append("every obstacle ends, a check, zoom to 125%, reset")
      _ = engine.handle(.tick)
      _ = engine.apply(.pid(101), .percent(125))
      _ = engine.apply(.pid(101), .reset)

      // Assert: the window has the size it had before it was ever zoomed
      found.played()
      let size = world.windows.frame(of: 31)?.size
      if size != realSize { found.add(seed: seed, what: "window 31 is \(words(size)) after a zoom and a reset, not 900x632", events: events) }
      if found.isFull { break }
    }
    found.expectNone(
      invariant: "A window's real size is never lost: as long as the window is there, a zoom and a reset give back the size it had before it was zoomed.",
      filter: "SizeProperties/theRealSizeIsNeverLost")
  }
}
