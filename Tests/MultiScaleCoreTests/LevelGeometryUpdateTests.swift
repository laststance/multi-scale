import CoreGraphics
import Testing

@testable import MultiScaleCore

@Suite("A virtual display moved by macOS")
struct LevelGeometryUpdateTests {
  @Test("The level geometry and zoomed frames move together, without moving windows again")
  func geometryAndZoomedFramesMoveTogether() {
    // Arrange: Homebrew is zoomed on the first fake virtual display.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 900, height: 632))
    let engine = world.makeEngine()
    #expect(World.outcome(engine.apply(.frontmost, .percent(125)))?.appliedPercent == 125)
    let levelBefore = engine.currentJournal.levels[0]
    let zoomedBefore = engine.currentJournal.entries[0].zoomedFrame!
    let movesBefore = world.windows.moves.count
    let movedBounds = CGRect(
      x: levelBefore.geometry.virtualBounds.minX + 400, y: levelBefore.geometry.virtualBounds.minY + 300,
      width: levelBefore.geometry.virtualBounds.width, height: levelBefore.geometry.virtualBounds.height)
    let movedUsable = CGRect(
      x: levelBefore.geometry.virtualUsable.minX + 400, y: levelBefore.geometry.virtualUsable.minY + 300,
      width: levelBefore.geometry.virtualUsable.width, height: levelBefore.geometry.virtualUsable.height)

    // Act: macOS keeps the display's size but puts it 400 points right and 300 points down.
    engine.updateLevelGeometry([
      LevelGeometryMeasurement(
        key: levelBefore.key, virtualDisplayID: levelBefore.virtualDisplayID, virtualBounds: movedBounds, virtualUsable: movedUsable)
    ])

    // Assert: the live snapshot, level record and window record use the new coordinate system.
    #expect(engine.currentJournal.levels[0].geometry.virtualBounds == movedBounds)
    #expect(engine.currentJournal.levels[0].geometry.virtualUsable == movedUsable)
    #expect(
      engine.currentJournal.entries[0].zoomedFrame
        == CGRect(x: zoomedBefore.minX + 400, y: zoomedBefore.minY + 300, width: zoomedBefore.width, height: zoomedBefore.height))
    #expect(engine.snapshot.levels.first?.geometry.virtualBounds == movedBounds)
    #expect(world.windows.moves.count == movesBefore)
  }

  @Test("A measurement for another display number does not rewrite the level")
  func measurementForAnotherDisplayIsIgnored() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 900, height: 632))
    let engine = world.makeEngine()
    #expect(World.outcome(engine.apply(.frontmost, .percent(125)))?.appliedPercent == 125)
    let levelBefore = engine.currentJournal.levels[0]
    let zoomedBefore = engine.currentJournal.entries[0].zoomedFrame

    // Act: a reused virtual-display number sends a measurement this level does not own.
    engine.updateLevelGeometry([
      LevelGeometryMeasurement(
        key: levelBefore.key, virtualDisplayID: levelBefore.virtualDisplayID + 1,
        virtualBounds: levelBefore.geometry.virtualBounds.offsetBy(dx: 400, dy: 300),
        virtualUsable: levelBefore.geometry.virtualUsable.offsetBy(dx: 400, dy: 300))
    ])

    // Assert
    #expect(engine.currentJournal.levels[0].geometry == levelBefore.geometry)
    #expect(engine.currentJournal.entries[0].zoomedFrame == zoomedBefore)
  }
}
