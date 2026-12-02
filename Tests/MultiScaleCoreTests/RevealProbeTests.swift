import Foundation
import Testing

@testable import MultiScaleCore

// Where the reveal check probes a window, as unit tests (issue #18): a
// window whose centre is transparent must still be found by its corners.
@Suite("The reveal probe")
struct RevealProbeTests {
  let usable = CGRect(x: 0, y: 0, width: 1000, height: 800)

  @Test("A window is probed at its centre first and then towards its corners")
  func aWindowIsProbedAtItsCentreFirstAndThenTowardsItsCorners() {
    // Arrange: a 200×100 window at (100, 100).
    let frame = CGRect(x: 100, y: 100, width: 200, height: 100)

    // Act
    let points = RevealProbe.points(for: frame, usable: usable)

    // Assert: centre first, then points inside the window that are not the centre.
    #expect(points.first == CGPoint(x: 200, y: 150))
    #expect(points.count > 1)
    #expect(points.dropFirst().allSatisfy { frame.contains($0) })
  }

  @Test("A probe that would land outside the usable area is clamped into it")
  func aProbeThatWouldLandOutsideTheUsableAreaIsClampedIntoIt() {
    // Arrange: a window whose centre is off the usable area.
    let frame = CGRect(x: 990, y: 100, width: 200, height: 100)

    // Act
    let points = RevealProbe.points(for: frame, usable: usable)

    // Assert: nothing probes beyond the two-point inset of the usable area.
    #expect(points.allSatisfy { $0.x <= 998 && $0.x >= 2 })
  }

  @Test("A window with a transparent centre is still probed where its corners are")
  func aWindowWithATransparentCentreIsStillProbedWhereItsCornersAre() {
    // Arrange: the window of the issue — transparent at the exact centre,
    // solid towards the corners. The probe must offer points there.
    let frame = CGRect(x: 100, y: 100, width: 200, height: 200)

    // Act
    let points = RevealProbe.points(for: frame, usable: usable)

    // Assert: besides the centre there are points a tenth from the corners —
    // exactly where a transparent-centre window still has content.
    #expect(points.contains(CGPoint(x: 120, y: 120)))
    #expect(points.contains(CGPoint(x: 280, y: 280)))
  }
}
