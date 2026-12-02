import CoreGraphics
import Foundation
import Testing

@testable import MultiScaleCore

// Properties of the pointer bridge's judgment of presses, over random walks of
// movement, presses, releases and the tool's own leavings. They watch the classes
// the review's findings were eradicated by: a drag is never split between two
// displays, and a press on a display of the tool's own never reaches a window
// nobody can see.

private let key125 = LevelKey(realDisplayID: 1, percent: 125)

private let geometry125 = LevelGeometry(
  percent: 125,
  realBounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
  realUsable: CGRect(x: 0, y: 33, width: 1728, height: 1084),
  virtualBounds: CGRect(x: 1728, y: 1117, width: 1382, height: 897),
  virtualUsable: CGRect(x: 1728, y: 1147, width: 1382, height: 867))

/// The fixture window on the level: on screen it covers (220, 226) to (1120, 857).
private let fixtureOnLevel = BridgeLevel(
  key: key125, geometry: geometry125, contentFrames: [CGRect(x: 1904, y: 1301, width: 720, height: 505)])

/// The idle slot of a level long gone, which the fence watches.
private let idleSlot = CGRect(x: 3110, y: 2014, width: 1152, height: 753)

private final class BridgeFactsStub: BridgeFacts {
  var recipientValue: BridgeRecipient = .shown
  func realWindowIsOnTop(at point: CGPoint, of level: LevelKey) -> Bool { false }
  func recipient(at point: CGPoint, on level: LevelKey) -> BridgeRecipient { recipientValue }
}

@Suite("Properties of the bridge's judgment of presses")
struct BridgePropertyTests {
  /// A point of one of three zones, chosen by the walk: over the picture,
  /// on the real display away from everything, or on the idle slot.
  private static func point(_ zone: Int, _ random: inout SequenceRandom) -> CGPoint {
    switch zone {
    case 0:
      // Somewhere over the fixture's picture.
      return CGPoint(x: 300 + Double(random.below(700)), y: 300 + Double(random.below(400)))
    case 1:
      // The idle slot: a display of the tool's own that carries no level.
      return CGPoint(x: 3110 + Double(random.below(1000)), y: 2014 + Double(random.below(600)))
    default:
      // The real display, away from the picture.
      return CGPoint(x: 1200 + Double(random.below(400)), y: 100 + Double(random.below(200)))
    }
  }

  @Test("A drag is never split between two displays, however the buttons and the leavings fall")
  func aDragIsNeverSplit() {
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      var random = SequenceRandom(seed: seed, property: "a drag is never split")
      var bridge = BridgeLogic()
      let world = BridgeWorld(levels: [fixtureOnLevel], fences: [idleSlot], home: CGPoint(x: 864, y: 558))
      let facts = BridgeFactsStub()
      var events: [String] = []
      var time = 1.0

      for _ in 0..<40 {
        time += 0.02
        let zone = random.below(3)
        let point = Self.point(zone, &random)
        switch random.below(10) {
        case 0, 1, 2, 3, 4:
          // Movement. The invariant: with a button held, the state never changes to inside.
          let wasOutside = bridge.state == .outside
          let heldBefore = !bridge.buttonsDown.isEmpty
          _ = bridge.handle(.moved(location: point, delta: .zero, time: time), world: world, facts: facts)
          events.append("move to \(Int(point.x)),\(Int(point.y))")
          if wasOutside, heldBefore, bridge.state != .outside {
            found.add(seed: seed, what: "the drag entered a level although a button was held", events: events)
          }
        case 5, 6:
          let button = random.below(2)
          _ = bridge.handle(.down(button: button, location: point, time: time), world: world, facts: facts)
          events.append("press button \(button) at \(Int(point.x)),\(Int(point.y))")
        case 7:
          let button = random.below(2)
          _ = bridge.handle(.up(button: button, location: point, time: time), world: world, facts: facts)
          events.append("release button \(button)")
        case 8:
          // The level is asked to be left, and the deadline answered once in a while.
          _ = bridge.leave(key125, world: world)
          events.append("the level is asked to be left")
          if random.coin() {
            _ = bridge.forceLeave(key125, world: world)
            events.append("the drag is force-released")
          }
        default:
          // The tap comes back: the system's buttons are what they are.
          let held: Set<Int> = random.coin() ? [] : Set(bridge.buttonsDown)
          _ = bridge.resync(heldButtons: held, world: world)
          events.append("the tap is switched on again")
        }
        if !found.isEmpty { break }
      }
    }
    found.expectNone(invariant: "a drag is never split between two displays", filter: "aDragIsNeverSplit")
  }

  @Test("A press on a display of the tool's own, outside a session, never reaches anything")
  func aPressOnAnIdleSlotIsAlwaysSwallowed() {
    var found = PropertyViolations()
    for seed in PropertyKnobs.seeds {
      var random = SequenceRandom(seed: seed, property: "a press on an idle slot")
      var bridge = BridgeLogic()
      let world = BridgeWorld(levels: [fixtureOnLevel], fences: [idleSlot], home: CGPoint(x: 864, y: 558))
      let facts = BridgeFactsStub()
      var events: [String] = []
      var time = 1.0

      for _ in 0..<30 {
        time += 0.02
        // A walk of everything but presses, then a press straight on the idle slot.
        switch random.below(6) {
        case 0, 1, 2:
          let point = Self.point(random.below(3), &random)
          _ = bridge.handle(.moved(location: point, delta: .zero, time: time), world: world, facts: facts)
          events.append("move to \(Int(point.x)),\(Int(point.y))")
        case 3:
          let point = Self.point(2, &random)
          _ = bridge.handle(.down(button: 0, location: point, time: time), world: world, facts: facts)
          _ = bridge.handle(.up(button: 0, location: point, time: time + 0.005), world: world, facts: facts)
          events.append("click on the real display")
        case 4:
          _ = bridge.leave(key125, world: world)
          if random.coin() { _ = bridge.forceLeave(key125, world: world) }
          events.append("the level is left")
        default:
          continue
        }
        // The invariant itself: outside a session, with no button held, a press on
        // the idle slot is swallowed — it can never reach a window stuck there.
        if bridge.state == .outside, bridge.buttonsDown.isEmpty {
          let press = CGPoint(x: 3110 + Double(random.below(1000)), y: 2014 + Double(random.below(600)))
          let output = bridge.handle(.down(button: 0, location: press, time: time + 0.01), world: world, facts: facts)
          events.append("press on the idle slot at \(Int(press.x)),\(Int(press.y))")
          if output.swallow != true {
            found.add(seed: seed, what: "the press was not swallowed", events: events)
          }
          // Whether swallowed or not, the press counts as a held button now: release it.
          _ = bridge.handle(.up(button: 0, location: press, time: time + 0.02), world: world, facts: facts)
        }
        if !found.isEmpty { break }
      }
    }
    found.expectNone(invariant: "a press on a display of the tool's own outside a session is swallowed", filter: "aPressOnAnIdleSlotIsAlwaysSwallowed")
  }
}
