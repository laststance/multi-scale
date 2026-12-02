import CoreGraphics
import Foundation
import Testing

@testable import MultiScaleCore

// Properties of the automatic retries: a remembered zoom that was refused for a passing reason is tried again, and the
// tries end within the half minute the tool gives them, with the periodic check ending as well.

private let homebrewFrame = CGRect(x: 220, y: 225, width: 900, height: 632)

/// A reason that stands in the way of a zoom, and the two moves that put it there and take it away.
private enum Obstacle: CaseIterable {
  case eventTapOff
  case noLivePicture
  case noStills
  case appSilent

  var words: String {
    switch self {
    case .eventTapOff: "event tap off"
    case .noLivePicture: "no live picture"
    case .noStills: "no stills"
    case .appSilent: "app silent"
    }
  }

  /// Puts the obstacle in the world, or takes it away. The silent app is every copy of Homebrew.
  func set(_ on: Bool, in world: World) {
    switch self {
    case .eventTapOff: world.pointer.running = !on
    case .noLivePicture: world.presentation.presentError = on ? PresentationError.captureFailed("no live picture") : nil
    case .noStills: world.presentation.coverError = on ? PresentationError.captureFailed("no still") : nil
    case .appSilent: world.windows.silentPIDs = on ? [100, 101] : []
    }
  }
}

@Suite("Properties of the automatic retries")
struct RetryProperties {
  @Test("A remembered zoom that is refused when the tool starts comes at a later check once its reason has passed, within the half minute")
  func aRememberedZoomComesOnceItsReasonHasPassed() {
    // Arrange: Homebrew with 125% remembered, and each seed's own set of reasons for the tool's first try to be refused
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      var random = SequenceRandom(seed: seed, property: "a remembered zoom that comes")
      let world = World()
      world.launch(homebrew, window: 11, frame: homebrewFrame)
      world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
      let reasons = Obstacle.allCases.filter { _ in random.coin() }
      for reason in reasons { reason.set(true, in: world) }
      let engine = world.makeEngine()
      var events = reasons.map(\.words) + ["the tool starts"]

      // Act: each reason goes away at a check of its own, all of them within 24 seconds, and 28 seconds pass
      _ = engine.reapplyRemembered()
      let endsAtCheck = reasons.map { _ in random.between(1, 12) }
      for check in 1...14 {
        world.clock.advance(2)
        for (reason, end) in zip(reasons, endsAtCheck) where end == check {
          reason.set(false, in: world)
          events.append("\(reason.words) ends")
        }
        _ = engine.handle(.tick)
        events.append("check at \(2 * check) s")
      }

      // Assert: Homebrew is at 125%
      found.played()
      let applied = engine.snapshot.apps.map(\.appliedPercent)
      if applied != [125] { found.add(seed: seed, what: "Homebrew is at \(applied) after 28 seconds, not at [125]", events: events) }
      if found.isFull { break }
    }
    found.expectNone(
      invariant: "A remembered zoom that was refused for a passing reason is applied at a later check once the reason has passed.",
      filter: "RetryProperties/aRememberedZoomComesOnceItsReasonHasPassed"
    )
  }

  @Test("A retry that cannot succeed ends within the half minute, the periodic check stops with it, and a late change brings no zoom")
  func aRetryEndsWithinItsHalfMinute() {
    // Arrange: Homebrew owes its remembered 125%, and nothing that stands in the way goes away until every retry is over
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      var random = SequenceRandom(seed: seed, property: "a retry that ends")
      let world = World()
      world.launch(homebrew, window: 11, frame: homebrewFrame)
      world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
      var reasons = Obstacle.allCases.filter { _ in random.coin() }
      if reasons.isEmpty { reasons = [random.pick(Obstacle.allCases)] }
      for reason in reasons { reason.set(true, in: world) }
      let engine = world.makeEngine()
      var events = reasons.map(\.words) + ["the tool starts"]
      // A copy of Homebrew starts at one of the first checks, and is waited for like any launched app.
      let copyStartsAtCheck = random.between(0, 8)
      let copy = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")

      // Act: the tool tries, 54 seconds pass at every obstacle's mercy, and then the obstacles end
      _ = engine.reapplyRemembered()
      for check in 0..<27 {
        if check == copyStartsAtCheck {
          world.launch(copy, window: 12, title: "Second", frame: CGRect(x: 300, y: 225, width: 800, height: 600))
          _ = engine.handle(.appLaunched(copy))
          events.append("a copy of Homebrew starts at \(2 * check) s")
        }
        world.clock.advance(2)
        _ = engine.handle(.tick)
      }
      events.append("check every 2 s until 54 s")
      let stillChecking = engine.snapshot.needsPeriodicCheck
      let zoomedWhileRefused = engine.snapshot.apps.map(\.appliedPercent)
      for reason in reasons { reason.set(false, in: world) }
      events.append("every obstacle ends")
      for _ in 0..<2 {
        world.clock.advance(2)
        _ = engine.handle(.tick)
      }
      events.append("two more checks")

      // Assert: nobody retries any more, nothing is zoomed, and the periodic check has stopped
      found.played()
      let applied = engine.snapshot.apps.map(\.appliedPercent)
      if stillChecking || !zoomedWhileRefused.isEmpty {
        found.add(
          seed: seed, what: "after 54 s of refusals the tool still asks for the periodic check (\(stillChecking)) or has zoomed \(zoomedWhileRefused)",
          events: events)
      } else if !applied.isEmpty || engine.snapshot.needsPeriodicCheck {
        found.add(seed: seed, what: "a retry that had ended zoomed \(applied) when the obstacles ended, or the periodic check went on", events: events)
      }
      if found.isFull { break }
    }
    found.expectNone(
      invariant: "Every automatic retry ends within its deadline, and the periodic check stops when nothing is owed.",
      filter: "RetryProperties/aRetryEndsWithinItsHalfMinute"
    )
  }
}
