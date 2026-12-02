import CoreGraphics
import Foundation
import Testing

@testable import MultiScaleCore

// Properties of whose a record is. An app that quits while it is zoomed leaves a record of each window: its real size,
// for the next launch of the app. Another process of the same app that ran beside it, a copy, is not that launch.

private let homebrewFrame = CGRect(x: 220, y: 225, width: 900, height: 632)
/// The size the window of Homebrew has on its level at 125%, and that the app saves when it quits.
private let savedFrame = CGRect(x: 220, y: 225, width: 720, height: 505)

@Suite("Properties of whose a record is")
struct OwnerProperties {
  @Test("A record is spent by the app that is launched again, and never by a copy that ran beside the app that quit")
  func aCopyThatRanBesideNeverTakesTheRecord() {
    // Arrange: Homebrew (process 100) and a copy of it (process 150) run, and the first is zoomed to 125%
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      var random = SequenceRandom(seed: seed, property: "a copy that ran beside")
      let world = World()
      let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
      let comesBack = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
      world.launch(homebrew, window: 11, frame: homebrewFrame)
      world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
      let engine = world.makeEngine()
      _ = engine.apply(.pid(100), .percent(125))
      var events = ["Homebrew runs as process 100 with a copy as process 150", "zoom 100 to 125%"]
      var copyWindows: Set<UInt32> = [21]
      var nextWindow: UInt32 = 22
      var comesBackAt: Int?

      // Act: Homebrew quits while it is zoomed and leaves its record; then eight random events, in which its copy may
      // open a window of the very size and title the record waits for, and the app may be launched again
      world.windows.windowsByPID[100] = []
      world.apps.running = [copy]
      world.apps.front = copy
      _ = engine.handle(.appTerminated(pid: 100))
      events.append("process 100 quits")
      for turn in 0..<8 {
        switch random.below(9) {
        case 0, 1:
          events.append("check")
          world.clock.advance(2)
          _ = engine.handle(.tick)
        case 2:
          events.append("half a minute passes")
          world.clock.advance(31)
          _ = engine.handle(.tick)
        case 3, 4:
          // The copy opens a window of the size the app saved, under the title the record carries or another.
          let title = random.coin() ? "Main" : "Other"
          events.append("the copy opens window \(nextWindow) \"\(title)\" of the saved size")
          world.launch(copy, window: nextWindow, title: title, frame: CGRect(x: 400, y: 300, width: savedFrame.width, height: savedFrame.height))
          copyWindows.insert(nextWindow)
          nextWindow += 1
          _ = engine.handle(.windowsChanged(pid: 150))
        case 5:
          events.append("the copy comes to the front")
          _ = engine.handle(.appActivated(pid: 150))
        case 6:
          guard comesBackAt == nil else { break }
          comesBackAt = turn
          events.append("the app is launched again as process 101, with the window size it saved")
          world.launch(comesBack, window: 31, title: "Main", frame: savedFrame)
          _ = engine.handle(.appLaunched(comesBack))
        case 7:
          events.append("displays change and settle")
          _ = engine.handle(.displaysChanging)
          _ = engine.handle(.displaysSettled)
        default:
          events.append("session pauses and resumes")
          _ = engine.handle(.sessionWillPause)
          _ = engine.handle(.sessionResumed)
        }
      }
      for _ in 0..<2 {
        events.append("check")
        world.clock.advance(2)
        _ = engine.handle(.tick)
      }

      // Assert: no window of the copy was given the real size of the record, and the record is spent by the app that came back
      found.played()
      let givenTheRecordsSize = world.windows.moves.first { copyWindows.contains($0.window) && $0.frame.size == homebrewFrame.size }
      let recordIsThere = engine.currentJournal.entries.contains { $0.state == .record && $0.windowNumber == 11 }
      let backWindow = engine.currentJournal.entries.first { $0.windowNumber == 31 }?.realFrame.size ?? world.windows.frame(of: 31)?.size
      if let moved = givenTheRecordsSize {
        found.add(seed: seed, what: "window \(moved.window) of the copy was given the real size of the record: \(moved.frame)", events: events)
      } else if comesBackAt == nil && !recordIsThere {
        found.add(seed: seed, what: "the record is gone and the app has not been launched again", events: events)
      } else if comesBackAt != nil && (recordIsThere || backWindow != homebrewFrame.size) {
        found.add(
          seed: seed,
          what:
            "the app was launched again, and the record is \(recordIsThere ? "still there" : "spent") with the real size of its window at \(backWindow.map { "\(Int($0.width))x\(Int($0.height))" } ?? "gone")",
          events: events)
      }
      if found.isFull { break }
    }
    found.expectNone(
      invariant:
        "Every record has one owner: the app that is launched again spends it, and a copy that ran beside the app that quit neither spends it nor gets a size from it.",
      filter: "OwnerProperties/aCopyThatRanBesideNeverTakesTheRecord")
  }
}
