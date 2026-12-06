import CoreGraphics
import Testing

@testable import MultiScaleCore

private let key125 = LevelKey(realDisplayID: 1, percent: 125)
private let key150 = LevelKey(realDisplayID: 1, percent: 150)

/// The 125% level of the test display, as in the geometry tests.
private let geometry125 = LevelGeometry(
  percent: 125,
  realBounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
  realUsable: CGRect(x: 0, y: 33, width: 1728, height: 1084),
  virtualBounds: CGRect(x: 1728, y: 1117, width: 1382, height: 897),
  virtualUsable: CGRect(x: 1728, y: 1147, width: 1382, height: 867))

/// A second level further out, at 150%.
private let geometry150 = LevelGeometry(
  percent: 150,
  realBounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
  realUsable: CGRect(x: 0, y: 33, width: 1728, height: 1084),
  virtualBounds: CGRect(x: 3110, y: 2014, width: 1152, height: 753),
  virtualUsable: CGRect(x: 3110, y: 2044, width: 1152, height: 723))

/// The fixture window on the 125% level: on screen it covers (220, 226) to (1120, 857).
private let fixtureOnLevel = BridgeLevel(
  key: key125, geometry: geometry125, contentFrames: [CGRect(x: 1904, y: 1301, width: 720, height: 505)])

/// A maximized window on the 125% level.
private let maximizedOnLevel = BridgeLevel(
  key: key125, geometry: geometry125, contentFrames: [CGRect(x: 1728, y: 1147, width: 1382, height: 867)])

/// A point in the middle of the fixture's picture.
private let overPicture = CGPoint(x: 670, y: 541)

final class FakeFacts: BridgeFacts {
  var realWindowOnTop = false
  var recipientValue: BridgeRecipient = .shown
  var questions = 0

  func realWindowIsOnTop(at point: CGPoint, of level: LevelKey) -> Bool {
    questions += 1
    return realWindowOnTop
  }

  func recipient(at point: CGPoint, on level: LevelKey) -> BridgeRecipient {
    recipientValue
  }
}

private func close(_ a: CGPoint?, _ b: CGPoint, within tolerance: CGFloat = 0.01) -> Bool {
  guard let a else { return false }
  return abs(a.x - b.x) <= tolerance && abs(a.y - b.y) <= tolerance
}

@Suite("Pointer bridge")
struct BridgeLogicTests {
  @Test("Hovering over a zoomed window's picture moves the pointer to the matching point on the virtual display")
  func hoverEntersThePicture() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()

    // Act
    let output = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)

    // Assert
    #expect(close(output.warp, CGPoint(x: 2263.845, y: 1553.306)))
    #expect(close(output.location, CGPoint(x: 2263.845, y: 1553.306)))
    #expect(output.cursor == .shown(level: key125, at: overPicture))
    #expect(bridge.state == .inside(key125))
  }

  @Test("Movement away from every zoomed window asks the window server nothing")
  func movementElsewhereCostsNothing() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()

    // Act
    let output = bridge.handle(.moved(location: CGPoint(x: 50, y: 50), delta: .zero, time: 1), world: world, facts: facts)

    // Assert
    #expect(output == BridgeOutput())
    #expect(facts.questions == 0)
    #expect(bridge.state == .outside)
  }

  @Test("A real window on top of the picture keeps the pointer on the real display")
  func aRealWindowOnTopBlocksEntry() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    facts.realWindowOnTop = true

    // Act
    let output = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)

    // Assert
    #expect(output == BridgeOutput())
    #expect(bridge.state == .outside)
  }

  @Test("The window server is asked at most once per 8 ms of movement")
  func questionsAreThrottled() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    facts.realWindowOnTop = true

    // Act
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1.000), world: world, facts: facts)
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1.004), world: world, facts: facts)
    let afterFourMilliseconds = facts.questions
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1.010), world: world, facts: facts)

    // Assert
    #expect(afterFourMilliseconds == 1)
    #expect(facts.questions == 2)
  }

  @Test("A click on the picture is delivered at the matching point on the virtual display")
  func aClickEntersAndIsRewritten() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()

    // Act
    let output = bridge.handle(.down(button: 0, location: overPicture, time: 1), world: world, facts: facts)

    // Assert
    #expect(close(output.location, CGPoint(x: 2263.845, y: 1553.306)))
    #expect(output.swallow == false)
    #expect(bridge.state == .inside(key125))
  }

  @Test("While a button is held, the pointer does not cross into the picture")
  func aDragIsNotSplitBetweenDisplays() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.down(button: 0, location: CGPoint(x: 50, y: 50), time: 1), world: world, facts: facts)

    // Act
    let output = bridge.handle(.moved(location: overPicture, delta: CGVector(dx: 620, dy: 491), time: 2), world: world, facts: facts)

    // Assert
    #expect(output == BridgeOutput())
    #expect(bridge.state == .outside)
  }

  @Test("Inside the picture the cursor keeps its speed: 10 points of movement are 10 points on screen")
  func speedIsCompensated() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel], speedCompensation: true)
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)
    // The echo of the entry warp reports the jump; it moves nothing.
    _ = bridge.handle(
      .moved(location: CGPoint(x: 2263.845, y: 1553.306), delta: CGVector(dx: 1593.845, dy: 1012.306), time: 1.01), world: world,
      facts: facts)

    // Act
    let output = bridge.handle(
      .moved(location: CGPoint(x: 2273.845, y: 1553.306), delta: CGVector(dx: 10, dy: 0), time: 2), world: world, facts: facts)

    // Assert: the event is rewritten 8 points on the level (10 points on
    // screen), and ordinary movement no longer warps the pointer at all.
    #expect(output.warp == nil)
    #expect(close(output.location, CGPoint(x: 2271.843, y: 1553.306)))
    if case .shown(let level, let at)? = output.cursor {
      #expect(level == key125)
      #expect(close(at, CGPoint(x: 680, y: 541)))
    } else {
      Issue.record("expected the cursor to be drawn")
    }
  }

  @Test("Moving inside the picture does not warp the pointer until it has drifted far from the cursor")
  func ordinaryMovementDoesNotWarp() {
    // Arrange: warping on every movement is what froze the cursor on macOS 27.
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel], speedCompensation: true)
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)
    _ = bridge.handle(
      .moved(location: CGPoint(x: 2263.845, y: 1553.306), delta: CGVector(dx: 1593.845, dy: 1012.306), time: 1.01), world: world,
      facts: facts)

    // Act: 10 points left per event. Compensation moves the cursor only 8 of
    // them, so the pointer drifts 2 points ahead per event; a warp moves it
    // back onto the cursor, as the system would.
    var warps = 0
    var cursorX = 2263.845
    for step in 1...40 {
      cursorX -= 10
      let output = bridge.handle(
        .moved(location: CGPoint(x: cursorX, y: 1553.306), delta: CGVector(dx: -10, dy: 0), time: 2 + Double(step) * 0.01),
        world: world, facts: facts)
      if let warp = output.warp {
        warps += 1
        cursorX = warp.x
      }
    }

    // Assert: the first events warp nothing; once the drift passes 64 points
    // the pointer is pulled back, once rather than on every event.
    #expect(warps == 1)
    #expect(bridge.state == .inside(key125))
  }

  @Test("The jump that macOS reports after the pointer was moved onto a level does not throw the pointer back out")
  func theBridgesOwnJumpIsIgnored() {
    // Arrange: entering moves the pointer from (670, 541) to (2263.845, 1553.306).
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel], speedCompensation: true)
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)

    // Act: macOS reports that jump as one movement, then the user moves 10 points right.
    let echo = bridge.handle(
      .moved(location: CGPoint(x: 2263.845, y: 1553.306), delta: CGVector(dx: 1593.845, dy: 1012.306), time: 1.01), world: world,
      facts: facts)
    let next = bridge.handle(
      .moved(location: CGPoint(x: 2273.845, y: 1553.306), delta: CGVector(dx: 10, dy: 0), time: 1.02), world: world, facts: facts)

    // Assert: the report moves nothing, and the 10 points are 8 on the level,
    // rewritten into the event without any warp.
    #expect(echo.warp == nil)
    #expect(close(echo.location, CGPoint(x: 2263.845, y: 1553.306)))
    #expect(bridge.state == .inside(key125))
    #expect(next.warp == nil)
    #expect(close(next.location, CGPoint(x: 2271.843, y: 1553.306)))
  }

  @Test("A pointer that another program moved far away on the real display ends the session without being pulled back")
  func aPointerMovedByAnotherProgramIsLeftAlone() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel], speedCompensation: true)
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)

    // Act: an absolute move to the real display, 800 points from the picture.
    let output = bridge.handle(.moved(location: CGPoint(x: 1500, y: 400), delta: .zero, time: 2), world: world, facts: facts)

    // Assert
    #expect(output.warp == nil)
    #expect(output.cursor == .hidden)
    #expect(bridge.state == .outside)
  }

  @Test("A pointer that another program moved to a second real display ends the session without being pulled back")
  func aPointerMovedToAnotherRealDisplayIsLeftAlone() {
    // Arrange: the level belongs to the display at the origin, 1728 points wide. A second real display is to its right.
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel], speedCompensation: true)
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)

    // Act: an absolute move onto the second display, which is none of the tool's.
    let output = bridge.handle(.moved(location: CGPoint(x: 2500, y: 400), delta: .zero, time: 2), world: world, facts: facts)

    // Assert
    #expect(output.warp == nil)
    #expect(output.cursor == .hidden)
    #expect(bridge.state == .outside)
  }

  @Test("A movement that was under way when the pointer entered still counts as the user's")
  func aMovementUnderWayAtEntryIsKept() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel], speedCompensation: true)
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)

    // Act: an event made before the jump, still located on the real display, 5 points on.
    let output = bridge.handle(.moved(location: CGPoint(x: 675, y: 541), delta: CGVector(dx: 5, dy: 0), time: 1.001), world: world, facts: facts)

    // Assert: the pointer is 4 points further on the level, which is 5 points on screen.
    #expect(bridge.state == .inside(key125))
    #expect(close(output.warp, CGPoint(x: 2267.844, y: 1553.306)))
  }

  @Test("The pointer does not enter a place where another tool's see-through overlay is all the level has")
  func anOverlayAloneDoesNotOwnThePoint() {
    // Arrange: a full-display overlay counts as content, but the window server gives clicks there to nothing shown.
    var bridge = BridgeLogic()
    let overlay = BridgeLevel(
      key: key125, geometry: geometry125, contentFrames: [CGRect(x: 1728, y: 1147, width: 1382, height: 867)],
      zoomedFrames: [CGRect(x: 1904, y: 1301, width: 720, height: 505)])
    let world = BridgeWorld(levels: [overlay])
    let facts = FakeFacts()
    facts.recipientValue = .hidden

    // Act: hover and click at (1500, 400), which is outside the zoomed window's picture.
    let hover = bridge.handle(.moved(location: CGPoint(x: 1500, y: 400), delta: .zero, time: 1), world: world, facts: facts)
    let click = bridge.handle(.down(button: 0, location: CGPoint(x: 1500, y: 400), time: 2), world: world, facts: facts)

    // Assert: the pointer stays on the real display and the click is delivered there.
    #expect(hover == BridgeOutput())
    #expect(click == BridgeOutput())
    #expect(bridge.state == .outside)
  }

  @Test("A level in front that shows only another tool's panel does not keep the pointer from the zoomed window behind it")
  func aPanelOnTheFrontLevelDoesNotShadowTheLevelBehind() {
    // Arrange: the 150% level is in front and shows a panel of another tool
    // where, on screen, the 125% level shows the zoomed window.
    final class PanelFacts: BridgeFacts {
      func realWindowIsOnTop(at point: CGPoint, of level: LevelKey) -> Bool { false }
      func recipient(at point: CGPoint, on level: LevelKey) -> BridgeRecipient { level.percent == 125 ? .shown : .hidden }
    }
    var bridge = BridgeLogic()
    let panelLevel = BridgeLevel(
      key: key150, geometry: geometry150, contentFrames: [CGRect(x: 3110, y: 2044, width: 1152, height: 723)], zoomedFrames: [])
    let world = BridgeWorld(levels: [panelLevel, fixtureOnLevel])

    // Act
    let output = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: PanelFacts())

    // Assert
    #expect(bridge.state == .inside(key125))
    #expect(close(output.warp, CGPoint(x: 2263.845, y: 1553.306)))
  }

  @Test("A click that another program aims at the real display while the pointer is inside goes where it was aimed")
  func aClickAimedAtTheRealDisplayIsNotRedirected() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel], speedCompensation: true)
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)

    // Act: a click at a real point that no picture covers.
    let output = bridge.handle(.down(button: 0, location: CGPoint(x: 1500, y: 400), time: 2), world: world, facts: facts)

    // Assert
    #expect(output.location == nil)
    #expect(output.warp == nil)
    #expect(output.swallow == false)
    #expect(output.cursor == .hidden)
    #expect(bridge.state == .outside)
  }

  @Test("Without speed compensation the pointer stays where the system put it")
  func uncompensatedMovementIsNotWarped() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel], speedCompensation: false)
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)

    // Act
    let output = bridge.handle(
      .moved(location: CGPoint(x: 2273.845, y: 1553.306), delta: CGVector(dx: 10, dy: 0), time: 2), world: world, facts: facts)

    // Assert
    #expect(output.warp == nil)
    #expect(output.location == nil)
    if case .shown(_, let at)? = output.cursor {
      #expect(close(at, CGPoint(x: 682.504, y: 541)))
    } else {
      Issue.record("expected the cursor to be drawn")
    }
  }

  @Test("Moving off the window's picture returns the pointer to the same place on the real display")
  func leavingThePictureExits() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)
    // The echo of the entry warp reports the jump; it moves nothing.
    _ = bridge.handle(
      .moved(location: CGPoint(x: 2263.845, y: 1553.306), delta: CGVector(dx: 1593.845, dy: 1012.306), time: 1.01), world: world,
      facts: facts)

    // Act: 500 points to the left ends at x 170, left of the picture's edge at 220.
    // The system reports the pointer on the level's display, where the bridge keeps it.
    let output = bridge.handle(
      .moved(location: CGPoint(x: 1763.845, y: 1553.306), delta: CGVector(dx: -500, dy: 0), time: 2), world: world, facts: facts)

    // Assert
    #expect(close(output.warp, CGPoint(x: 170, y: 541)))
    #expect(output.cursor == .hidden)
    #expect(bridge.state == .outside)
  }

  @Test("Pressing against the bottom edge hands the pointer back to the real display's bottom edge")
  func pressingAnEdgeExits() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [maximizedOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: CGPoint(x: 800, y: 1000), delta: .zero, time: 1), world: world, facts: facts)
    // The echo of the entry warp reports the jump; it moves nothing.
    _ = bridge.handle(
      .moved(location: CGPoint(x: 2367.8148148148148, y: 1920.421), delta: CGVector(dx: 0, dy: 600), time: 1.01), world: world, facts: facts)

    // Act
    let output = bridge.handle(
      .moved(location: CGPoint(x: 2367.8148148148148, y: 2013), delta: CGVector(dx: 0, dy: 400), time: 2), world: world, facts: facts)

    // Assert
    #expect(close(output.warp, CGPoint(x: 800, y: 1116), within: 1))
    #expect(bridge.state == .outside)
  }

  @Test("Moving up past the window hands the pointer to the real menu bar")
  func theMenuBarBelongsToTheRealDisplay() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [maximizedOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: CGPoint(x: 800, y: 40), delta: .zero, time: 1), world: world, facts: facts)
    // The echo of the entry warp reports the jump; it moves nothing.
    _ = bridge.handle(
      .moved(location: CGPoint(x: 2367.8148148148148, y: 1152.598708487085), delta: CGVector(dx: 0, dy: -200), time: 1.01), world: world,
      facts: facts)

    // Act
    let output = bridge.handle(
      .moved(location: CGPoint(x: 2367.8148148148148, y: 1132.598708487085), delta: CGVector(dx: 0, dy: -20), time: 2), world: world,
      facts: facts)

    // Assert
    #expect(bridge.state == .outside)
    #expect((output.warp?.y ?? 100) < 33)
    #expect(close(CGPoint(x: output.warp?.x ?? 0, y: 0), CGPoint(x: 800, y: 0)))
  }

  @Test("A real window that came on top while the pointer was inside gets the next click")
  func aClickGoesToTheWindowThatIsVisiblyOnTop() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)
    facts.realWindowOnTop = true

    // Act
    let output = bridge.handle(.down(button: 0, location: CGPoint(x: 2263.845, y: 1553.306), time: 2), world: world, facts: facts)

    // Assert
    #expect(close(output.warp, overPicture))
    #expect(close(output.location, overPicture))
    #expect(output.swallow == false)
    #expect(bridge.state == .outside)
  }

  @Test("With two zoomed levels, a click goes to the one whose picture is in front")
  func theFrontLevelGetsTheClick() {
    // Arrange: the pointer is inside the 125% level; then the 150% level comes to the front there.
    var bridge = BridgeLogic()
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: BridgeWorld(levels: [fixtureOnLevel]), facts: facts)
    let front = BridgeLevel(key: key150, geometry: geometry150, contentFrames: [CGRect(x: 3110, y: 2044, width: 1152, height: 723)])
    let world = BridgeWorld(levels: [front, fixtureOnLevel])

    // Act
    let output = bridge.handle(.down(button: 0, location: CGPoint(x: 2263.845, y: 1553.306), time: 2), world: world, facts: facts)

    // Assert: (670, 541) on screen is (3556.667, 2382.823) on the 150% display.
    #expect(bridge.state == .inside(key150))
    #expect(close(output.location, CGPoint(x: 3556.667, y: 2382.823)))
  }

  @Test("A click that the window server would give to a window the picture hides is swallowed, with its release")
  func aClickOnAHiddenWindowIsSwallowed() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    facts.recipientValue = .hidden

    // Act
    let press = bridge.handle(.down(button: 0, location: overPicture, time: 1), world: world, facts: facts)
    let release = bridge.handle(.up(button: 0, location: overPicture, time: 1.1), world: world, facts: facts)

    // Assert
    #expect(press.swallow == true)
    #expect(release.swallow == true)
  }

  @Test("A click on a window that is covered by a still during a transition is swallowed")
  func aClickOnACoveredWindowIsSwallowed() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [], covered: [CGRect(x: 220, y: 225, width: 900, height: 632)])
    let facts = FakeFacts()

    // Act
    let press = bridge.handle(.down(button: 0, location: overPicture, time: 1), world: world, facts: facts)

    // Assert
    #expect(press.swallow == true)
    #expect(bridge.state == .outside)
  }

  @Test("A pointer that slips onto a virtual display outside a session is sent back to where it was")
  func theFenceSendsThePointerBack() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: CGPoint(x: 1700, y: 1100), delta: .zero, time: 1), world: world, facts: facts)

    // Act
    let output = bridge.handle(.moved(location: CGPoint(x: 1740, y: 1125), delta: CGVector(dx: 40, dy: 25), time: 2), world: world, facts: facts)

    // Assert
    #expect(output.warp == CGPoint(x: 1700, y: 1100))
    #expect(bridge.state == .outside)
  }

  @Test("When the level under the pointer leaves the world, the pointer comes back to where its cursor was")
  func aLostLevelBringsThePointerBack() {
    // Arrange: the pointer is inside the picture, and the level's picture is then taken down.
    var bridge = BridgeLogic()
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: BridgeWorld(levels: [fixtureOnLevel]), facts: facts)

    // Act
    let output = bridge.handle(
      .moved(location: CGPoint(x: 2270, y: 1560), delta: CGVector(dx: 6, dy: 7), time: 2), world: BridgeWorld(levels: []), facts: facts)

    // Assert
    #expect(close(output.warp, CGPoint(x: 670, y: 541)))
    #expect(output.cursor == .hidden)
    #expect(bridge.state == .outside)
  }

  @Test("A click while the level under the pointer has left the world goes to the real display, at the cursor's place")
  func aClickOnALostLevelGoesToTheRealDisplay() {
    // Arrange
    var bridge = BridgeLogic()
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: BridgeWorld(levels: [fixtureOnLevel]), facts: facts)

    // Act
    let output = bridge.handle(.down(button: 0, location: CGPoint(x: 2263.845, y: 1553.306), time: 2), world: BridgeWorld(levels: []), facts: facts)

    // Assert
    #expect(close(output.warp, CGPoint(x: 670, y: 541)))
    // The pointer goes back, and the click itself is sent there too: it must not stay aimed at the lost display.
    #expect(close(output.location, CGPoint(x: 670, y: 541)))
    #expect(output.swallow == false)
    #expect(bridge.state == .outside)
  }

  @Test("A pointer on one of the tool's displays that holds no level is sent to the real display")
  func anIdleDisplayIsFencedToo() {
    // Arrange: the display of a level that was reset stays for two minutes.
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [], fences: [CGRect(x: 1728, y: 1117, width: 1382, height: 897)], home: CGPoint(x: 864, y: 575))

    // Act
    let output = bridge.handle(.moved(location: CGPoint(x: 1740, y: 1125), delta: CGVector(dx: 12, dy: 8), time: 1), world: world, facts: FakeFacts())

    // Assert
    #expect(output.warp == CGPoint(x: 864, y: 575))
    #expect(bridge.state == .outside)
  }

  @Test("A place on one of the tool's displays is never kept as the way back, so the fence cannot pin the pointer there")
  func theWayBackIsAlwaysOnARealDisplay() {
    // Arrange: a real place, then a place on the tool's display while its level is out of the world.
    var bridge = BridgeLogic()
    let facts = FakeFacts()
    let withoutLevel = BridgeWorld(levels: [], fences: [CGRect(x: 1728, y: 1117, width: 1382, height: 897)], home: CGPoint(x: 864, y: 575))
    _ = bridge.handle(.moved(location: CGPoint(x: 1700, y: 1100), delta: .zero, time: 1), world: withoutLevel, facts: facts)
    _ = bridge.handle(.moved(location: CGPoint(x: 1740, y: 1125), delta: CGVector(dx: 40, dy: 25), time: 2), world: withoutLevel, facts: facts)

    // Act: the level is back in the world, and the pointer is still reported on its display.
    let output = bridge.handle(
      .moved(location: CGPoint(x: 1741, y: 1126), delta: CGVector(dx: 1, dy: 1), time: 3),
      world: BridgeWorld(levels: [fixtureOnLevel], fences: [CGRect(x: 1728, y: 1117, width: 1382, height: 897)]), facts: facts)

    // Assert
    #expect(output.warp == CGPoint(x: 1700, y: 1100))
  }

  @Test("A button whose release was missed while the tap was off no longer keeps the pointer out of the picture")
  func aMissedReleaseIsCorrected() {
    // Arrange: a press on the real display, and its release never arrives.
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.down(button: 0, location: CGPoint(x: 100, y: 100), time: 1), world: world, facts: facts)

    // Act: the tap is switched on again and reads that no button is held.
    _ = bridge.resync(heldButtons: [], world: world)
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 2), world: world, facts: facts)

    // Assert
    #expect(bridge.buttonsDown == [])
    #expect(bridge.state == .inside(key125))
  }

  @Test("A level that waited for a release that was missed is left when the held buttons are read again")
  func aPendingLeaveHappensAfterAMissedRelease() {
    // Arrange: a drag inside the picture, and the level must go away meanwhile.
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)
    _ = bridge.handle(.down(button: 0, location: CGPoint(x: 2263.845, y: 1553.306), time: 2), world: world, facts: facts)
    _ = bridge.leave(key125, world: world)

    // Act
    let output = bridge.resync(heldButtons: [], world: world)

    // Assert
    #expect(close(output?.warp, CGPoint(x: 670, y: 541)))
    #expect(bridge.state == .outside)
  }

  @Test("A level that must go away during a drag is left when the button is released")
  func leavingWaitsForTheRelease() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.down(button: 0, location: overPicture, time: 1), world: world, facts: facts)

    // Act
    let whileHeld = bridge.leave(key125, world: world)
    let release = bridge.handle(.up(button: 0, location: overPicture, time: 2), world: world, facts: facts)

    // Assert
    #expect(whileHeld == nil)
    #expect(close(release.warp, overPicture))
    #expect(release.swallow == false)
    #expect(bridge.state == .outside)
  }

  @Test("With no button held, a level that must go away is left at once")
  func leavingIsImmediateWithoutAButton() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)

    // Act
    let output = bridge.leave(key125, world: world)

    // Assert
    #expect(close(output?.warp, overPicture))
    #expect(output?.cursor == .hidden)
    #expect(bridge.state == .outside)
  }

  @Test("After five seconds a held drag is ended by the tool: it names the buttons to release")
  func aStuckDragIsReleasedByTheTool() {
    // Arrange
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.down(button: 0, location: overPicture, time: 1), world: world, facts: facts)
    _ = bridge.leave(key125, world: world)

    // Act
    let forced = bridge.forceLeave(key125, world: world)

    // Assert: the tap is told to release the button, but the user may still hold it —
    // physically it counts as held, and swallowed, until a real release comes.
    #expect(forced?.release == [0])
    #expect(close(forced?.at, CGPoint(x: 2263.845, y: 1553.306)))
    #expect(bridge.state == .outside)
    #expect(bridge.buttonsDown == [0])
  }

  @Test("A forced leave that comes after the level was left releases nothing: a button pressed elsewhere since is not the level's")
  func aForcedLeaveOfALevelThatWasLeftDoesNothing() {
    // Arrange: a drag on the level ends, the level is left, and a new press on the real display follows,
    // all before the five-second limit is acted on.
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.down(button: 0, location: overPicture, time: 1), world: world, facts: facts)
    _ = bridge.leave(key125, world: world)
    _ = bridge.handle(.up(button: 0, location: CGPoint(x: 2263.845, y: 1553.306), time: 2), world: world, facts: facts)
    _ = bridge.handle(.down(button: 0, location: CGPoint(x: 1500, y: 400), time: 3), world: BridgeWorld(levels: []), facts: facts)

    // Act
    let forced = bridge.forceLeave(key125, world: BridgeWorld(levels: []))

    // Assert: the new press stays held, and no release is sent for it.
    #expect(forced == nil)
    #expect(bridge.buttonsDown == [0])
  }

  @Test("What a click can land on at a level is what its capture shows: a window the capture leaves out is no content")
  func theCapturesListDecidesWhatIsContent() {
    // Arrange: on the 125% level's display are the fixture window of the zoomed app, a palette of another app,
    // and another tool's overlay of the whole display, which the capture leaves out.
    let fixture = CGRect(x: 1904, y: 1301, width: 720, height: 505)
    let palette = CGRect(x: 2700, y: 1301, width: 200, height: 300)
    let windows = [
      BridgeLevel.Listed(number: 11, frame: fixture, owner: 100),
      BridgeLevel.Listed(number: 71, frame: palette, owner: 300),
      BridgeLevel.Listed(number: 90, frame: CGRect(x: 1728, y: 1147, width: 1382, height: 867), owner: 400),
    ]

    // Act: the capture's list also names a window that is on another display at this moment.
    let made = BridgeLevel.make(key: key125, geometry: geometry125, windows: windows, leftOut: [90, 5], zoomed: [100])

    // Assert: that window stays left out for a click too. It can come onto this display before the windows are listed again.
    #expect(made.level.contentFrames == [fixture, palette])
    #expect(made.level.zoomedFrames == [fixture])
    #expect(made.hidden == [90, 5])
  }

  @Test("A window that the capture was not yet told to leave out is in the picture, and takes clicks like any content")
  func aWindowTheCaptureStillShowsIsContent() {
    // Arrange: another tool's overlay of the whole display has just appeared on the level's display. The rule
    // leaves such a window out, and the capture does not have the new list yet: its picture still shows the overlay.
    let fixture = CGRect(x: 1904, y: 1301, width: 720, height: 505)
    let overlay = CGRect(x: 1728, y: 1147, width: 1382, height: 867)
    let windows = [
      BridgeLevel.Listed(number: 90, frame: overlay, owner: 400),
      BridgeLevel.Listed(number: 11, frame: fixture, owner: 100),
    ]

    // Act
    let made = BridgeLevel.make(key: key125, geometry: geometry125, windows: windows, leftOut: [], zoomed: [100])

    // Assert: what is seen is what a click can land on.
    #expect(made.level.contentFrames == [overlay, fixture])
    #expect(made.hidden == [])
  }

  @Test("A button still held after a forced release cannot drag into another level")
  func aHeldButtonAfterAForcedReleaseCannotEnterAnotherLevel() {
    // Arrange: a drag on the 125% level is force-released at the deadline. The user still
    // holds the button: no release event has come. The 150% level waits across the screen.
    var bridge = BridgeLogic()
    let world125 = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.down(button: 0, location: overPicture, time: 1), world: world125, facts: facts)
    _ = bridge.leave(key125, world: world125)
    let forced = bridge.forceLeave(key125, world: world125)
    #expect(forced?.release == [0])
    let level150 = BridgeLevel(
      key: key150, geometry: geometry150, contentFrames: [CGRect(x: 3110, y: 2044, width: 1152, height: 723)])
    let world150 = BridgeWorld(levels: [level150])

    // Act: still holding, the user drags across the 150% picture.
    let output = bridge.handle(.moved(location: overPicture, delta: .zero, time: 2), world: world150, facts: facts)

    // Assert: no entry — a drag is never split between two displays.
    #expect(output.warp == nil)
    #expect(bridge.state == .outside)

    // Act: the real release comes; it is swallowed, since its press belonged to the dead level.
    let release = bridge.handle(.up(button: 0, location: overPicture, time: 3), world: world150, facts: facts)

    // Assert
    #expect(release.swallow == true)

    // Act: with every button up the same movement enters normally.
    let after = bridge.handle(.moved(location: overPicture, delta: .zero, time: 4), world: world150, facts: facts)

    // Assert
    #expect(bridge.state == .inside(key150))
    #expect(after.warp != nil)
  }

  @Test("A first click on an idle display slot is swallowed and the pointer is sent back")
  func aClickOnAnIdleSlotIsSwallowed() {
    // Arrange: no level anywhere, but the slot of a level gone two minutes ago still hangs
    // off the real display. Another program has warped the pointer onto it, so no move
    // event ever came. The last real place is known from earlier movement.
    var bridge = BridgeLogic()
    let slot = CGRect(x: 1728, y: 1117, width: 1382, height: 897)
    let world = BridgeWorld(levels: [], fences: [slot], home: CGPoint(x: 864, y: 558))
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: CGPoint(x: 400, y: 300), delta: .zero, time: 1), world: world, facts: facts)

    // Act: a press lands on the idle slot with no movement before it.
    let output = bridge.handle(.down(button: 0, location: CGPoint(x: 2000, y: 1400), time: 2), world: world, facts: facts)

    // Assert: the press never reaches a window nobody can see, and the pointer goes back.
    #expect(output.swallow == true)
    #expect(close(output.warp, CGPoint(x: 400, y: 300)))
  }

  @Test("A second press over a window the picture leaves out is swallowed although the first button is held")
  func aSecondPressOverAHiddenWindowIsJudged() {
    // Arrange: the picture shows the zoomed window's content, but the press is aimed at a
    // place the capture leaves out — a window of the zoomed app the picture does not carry.
    // The first press is swallowed and its button stays held.
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    facts.recipientValue = .hidden
    let first = bridge.handle(.down(button: 0, location: overPicture, time: 1), world: world, facts: facts)
    #expect(first.swallow == true)

    // Act: a second press at the same place, while the first button is held.
    let second = bridge.handle(.down(button: 1, location: overPicture, time: 2), world: world, facts: facts)

    // Assert: it is judged again — it must not reach the window nobody can see.
    #expect(second.swallow == true)
  }

  @Test("A press on a second real display during a session is judged there, not on the level")
  func aPressOnAnotherRealDisplayEndsTheSession() {
    // Arrange: a session is open on the 125% level. The second real display is far to the
    // right, past every display of the tool's own.
    var bridge = BridgeLogic()
    let world = BridgeWorld(levels: [fixtureOnLevel])
    let facts = FakeFacts()
    _ = bridge.handle(.moved(location: overPicture, delta: .zero, time: 1), world: world, facts: facts)
    #expect(bridge.state == .inside(key125))

    // Act: a press arrives from the second display, with no movement before it.
    let output = bridge.handle(.down(button: 0, location: CGPoint(x: 5000, y: 400), time: 2), world: world, facts: facts)

    // Assert: the session is over and the click belongs to the real display it was made on —
    // it is not forwarded into the zoomed window at the pointer's old place.
    #expect(bridge.state == .outside)
    #expect(output.cursor == .hidden)
    #expect(output.warp == nil)
  }
}
