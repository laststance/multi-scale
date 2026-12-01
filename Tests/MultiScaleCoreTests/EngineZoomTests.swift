import CoreGraphics
import Foundation
import Testing

@testable import MultiScaleCore

/// The fixture window of the gate spikes: 900 by 632 points at (220, 225).
private let fixtureFrame = CGRect(x: 220, y: 225, width: 900, height: 632)

/// A read of the journal that fails for another reason than damage.
private struct NoPermissionToRead: Error, CustomStringConvertible {
  let description = "no permission to read the file"
}

@Suite("Zooming an app")
struct EngineZoomTests {
  @Test("Zooming in moves the frontmost app's window to the 110% level and remembers the step")
  func zoomInMovesTheWindowAndRemembers() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let outcome = World.outcome(reply)
    #expect(outcome?.appliedPercent == 110)
    #expect(outcome?.previousPercent == 100)
    #expect(world.windows.frame(of: 11) == CGRect(x: 10200, y: 2204, width: 818, height: 574))
    #expect(world.settings.settings.step(for: "sh.brew.app") == 110)
    #expect(world.journal.journal.entries.first?.realFrame == fixtureFrame)
    #expect(engine.snapshot.apps.first?.appliedPercent == 110)
  }

  @Test("The journal records a window's real frame before the window moves")
  func journalIsWrittenBeforeTheFirstMove() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    var recordedAtFirstMove: CGRect?
    world.windows.beforeMove = {
      if world.windows.moves.isEmpty { recordedAtFirstMove = world.journal.journal.entries.first?.realFrame }
    }

    // Act
    _ = engine.apply(.frontmost, .zoomIn)

    // Assert
    #expect(recordedAtFirstMove == fixtureFrame)
  }

  @Test("No window moves until its still is on screen")
  func coverComesBeforeTheMove() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    var coversAtFirstMove = -1
    world.windows.beforeMove = {
      if world.windows.moves.isEmpty { coversAtFirstMove = world.presentation.covers.count }
    }

    // Act
    _ = engine.apply(.frontmost, .zoomIn)

    // Assert
    #expect(coversAtFirstMove == 1)
    #expect(world.presentation.covers.first == [CoverRequest(window: 11, onScreenFrame: fixtureFrame)])
  }

  @Test("An app that cannot reach 150% is given the largest zoom that fits, 148%")
  func fittedMaximumIsApplied() {
    // Arrange: a maximized window that refuses to be shorter than 732 points.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 0, y: 33, width: 1728, height: 1084))
    world.windows.minimumSizes[11] = CGSize(width: 500, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let outcome = World.outcome(reply)
    #expect(outcome?.appliedPercent == 148)
    #expect(outcome?.requestedStep == 150)
    #expect(outcome?.isFittedMaximum == true)
    #expect(world.windows.frame(of: 11)?.size == CGSize(width: 1168, height: 732))
    #expect(engine.snapshot.levels.map(\.key.percent) == [148])
  }

  @Test("A fitted zoom that is asked for again while the app's windows are on another desktop keeps its percentage")
  func aFittedZoomSurvivesARepeatFromAnotherDesktop() {
    // Arrange: Homebrew is fitted to 148% for the step 150%.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 0, y: 33, width: 1728, height: 1084))
    world.windows.minimumSizes[11] = CGSize(width: 500, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    let onItsLevel = world.windows.windowsByPID[100]
    // The user is on another desktop, where the app lists no window.
    world.windows.windowsByPID[100] = []
    world.windows.elsewhere = [11]

    // Act: the same step again, then the user comes back and the next check runs.
    let repeated = engine.apply(.frontmost, .percent(150))
    world.windows.windowsByPID[100] = onItsLevel
    world.windows.elsewhere = []
    let movesBefore = world.windows.moves.count
    _ = engine.handle(.tick)

    // Assert: still 148%, and the window is not moved once more.
    #expect(World.outcome(repeated)?.appliedPercent == 148)
    #expect(engine.snapshot.zoom(ofPID: 100)?.appliedPercent == 148)
    #expect(world.windows.moves.count == movesBefore)
  }

  @Test("A window whose way back ends with \"gone\" although it is still there stays on record, and its display stays")
  func aWindowThatOnlySeemsGoneIsStillOwed() {
    // Arrange: a window that will not shrink at all, so the step is refused after the window was moved to its level.
    // On the way back its Accessibility element is stale: the move says "gone", and the window is still listed.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 0, y: 33, width: 1728, height: 1084))
    world.windows.minimumSizes[11] = CGSize(width: 1728, height: 1084)
    let engine = world.makeEngine()
    let movesBefore = world.windows.moves.count
    world.windows.beforeMove = { if world.windows.moves.count == movesBefore { world.windows.staleWindows = [11] } }

    // Act
    let reply = engine.apply(.frontmost, .percent(125))

    // Assert: the window is owed its frame, and the display it may sit on is kept.
    #expect(world.journal.journal.entries.map(\.state) == [.unresolved])
    #expect(world.displays.removed == [])
    #expect(World.failure(reply)?.restore?.missing.count == 1)
  }

  @Test("A window whose first move ends with \"gone\" although it is still there fails the step and stays on record")
  func aWindowThatOnlySeemsGoneAtTheStartIsNotForgotten() {
    // Arrange: the window's Accessibility element is stale: every move says "gone", and the window is still listed.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.windows.staleWindows = [11]
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .percent(125))

    // Assert: not "zoomed, with no window": the step fails, and the window is owed its frame.
    #expect(World.failure(reply) != nil)
    #expect(engine.snapshot.zoom(ofPID: 100) == nil)
    #expect(world.journal.journal.entries.map(\.state) == [.unresolved])
    #expect(world.journal.journal.entries.map(\.realFrame) == [fixtureFrame])
  }

  @Test("After a window refused to shrink once, the next zoom goes straight to the percentage that fits")
  func aRememberedMinimumSkipsTheFailedAttempt() {
    // Arrange: the first try at 150% learns that the window stops at 732 points.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 0, y: 33, width: 1728, height: 1084))
    world.windows.minimumSizes[11] = CGSize(width: 500, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    let levelsMadeBefore = world.displays.created.count

    // Act
    let reply = engine.apply(.frontmost, .percent(150))

    // Assert
    #expect(World.outcome(reply)?.appliedPercent == 148)
    #expect(world.displays.created.dropFirst(levelsMadeBefore).map(\.percent) == [148])
  }

  @Test("A display with three free corners carries two percentages; a third is refused with MS2006 before anything moves")
  func aThirdPercentageIsRefused() {
    // Arrange: the owner's Mac has three free corners, and one stays spare.
    let world = World()
    world.displays.capacity = 3
    let mail = AppIdentity(pid: 300, bundleID: "com.example.mail", name: "Mail")
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.launch(notes, window: 21, frame: CGRect(x: 200, y: 150, width: 800, height: 600))
    world.launch(mail, window: 31, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(110))
    _ = engine.apply(.pid(200), .percent(125))
    let movesBefore = world.windows.moves.count

    // Act
    let reply = engine.apply(.pid(300), .percent(150))

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .tooManyLevels)
    #expect(failure?.what == "zoom Mail (com.example.mail) to 150% refused: this display already carries 2 zoom levels (110% and 125%) and has room for 2")
    #expect(failure?.fix == "reset another zoomed app, or use a percentage that is already in use: `multi-scale zoom com.example.mail 125`")
    #expect(world.windows.moves.count == movesBefore)
  }

  @Test("A bundle id names the app with that id, not an app whose name reads the same")
  func aBundleIDNamesTheAppWithThatID() {
    // Arrange: an app that calls itself "com.example.editor" was started before the app with that bundle id.
    let world = World()
    let impostor = AppIdentity(pid: 300, bundleID: "com.example.prank", name: "com.example.editor")
    let editor = AppIdentity(pid: 301, bundleID: "com.example.editor", name: "Editor")
    world.launch(impostor, window: 31, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.launch(editor, window: 41, frame: CGRect(x: 200, y: 150, width: 800, height: 600))
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.bundleID("com.example.editor"), .percent(125))

    // Assert
    #expect(World.outcome(reply)?.app.pid == 301)
    #expect(world.journal.journal.entries.map(\.windowNumber) == [41])
  }

  @Test("When a fitted percentage is in use, the command the refusal suggests names its step")
  func theSuggestedCommandNamesAStep() {
    // Arrange: three free corners. Homebrew's window fills the screen and cannot get lower than 732 points: it sits
    // at 148% for the step 150%.
    let world = World()
    world.displays.capacity = 3
    let mail = AppIdentity(pid: 300, bundleID: "com.example.mail", name: "Mail")
    world.launch(homebrew, window: 11, frame: CGRect(x: 0, y: 33, width: 1728, height: 1084))
    world.launch(notes, window: 21, frame: CGRect(x: 200, y: 150, width: 800, height: 600))
    world.launch(mail, window: 31, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.windows.minimumSizes[11] = CGSize(width: 1000, height: 732)
    let engine = world.makeEngine()
    let fitted = engine.apply(.pid(100), .percent(150))
    _ = engine.apply(.pid(200), .percent(110))

    // Act: the refusal, and then the command it suggests.
    let reply = engine.apply(.pid(300), .percent(125))
    let asSuggested = engine.apply(.bundleID("com.example.mail"), .percent(110))

    // Assert: 110, the step that is in use. Not 148, which the command refuses, and not 150, which would need a
    // level of its own beside the fitted one.
    #expect(World.outcome(fitted)?.appliedPercent == 148)
    #expect(World.failure(reply)?.code == .tooManyLevels)
    #expect(World.failure(reply)?.fix == "reset another zoomed app, or use a percentage that is already in use: `multi-scale zoom com.example.mail 110`")
    #expect(World.outcome(asSuggested)?.appliedPercent == 110)
  }

  @Test("A zoom that something in the way keeps from starting names the way out, not the report of a broken macOS")
  func aBlockedZoomNamesTheWayOut() {
    // Arrange: displays of an earlier run are still there, with a window on one of them.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.displays.blocked = (
      "displays of an earlier run are still there, with a window on one of them or without an answer about them",
      "run `multi-scale restore`, which brings such a window back and says so when it cannot, then zoom again"
    )
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .percent(125))

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .virtualDisplayUnavailable)
    #expect(failure?.fix == "run `multi-scale restore`, which brings such a window back and says so when it cannot, then zoom again")
    #expect(failure?.leftChanged == "nothing; no window was moved")
    #expect(world.windows.frame(of: 11) == fixtureFrame)
  }

  @Test("With only a fitted percentage in use, the refusal suggests no command that would be refused as well")
  func noCommandForAFittedLevelAlone() {
    // Arrange: two free corners, so one level at a time. Homebrew sits at a fitted 148%.
    let world = World()
    world.displays.capacity = 2
    world.launch(homebrew, window: 11, frame: CGRect(x: 0, y: 33, width: 1728, height: 1084))
    world.launch(notes, window: 21, frame: CGRect(x: 200, y: 150, width: 800, height: 600))
    world.windows.minimumSizes[11] = CGSize(width: 1000, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(150))

    // Act
    let reply = engine.apply(.pid(200), .percent(125))

    // Assert
    #expect(World.failure(reply)?.code == .tooManyLevels)
    #expect(World.failure(reply)?.fix == "reset another zoomed app")
  }

  @Test("With two percentages in use, an app that is alone on its level can still move to another percentage")
  func theSpareCornerServesTransitions() {
    // Arrange
    let world = World()
    world.displays.capacity = 3
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.launch(notes, window: 21, frame: CGRect(x: 200, y: 150, width: 800, height: 600))
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(110))
    _ = engine.apply(.pid(200), .percent(125))

    // Act
    let reply = engine.apply(.pid(200), .percent(150))

    // Assert
    #expect(World.outcome(reply)?.appliedPercent == 150)
    #expect(engine.snapshot.levels.map(\.key.percent) == [110, 150])
  }

  @Test("An app may join a percentage that is already in use even when no further level fits")
  func joiningAnExistingLevelNeedsNoRoom() {
    // Arrange
    let world = World()
    world.displays.capacity = 3
    let mail = AppIdentity(pid: 300, bundleID: "com.example.mail", name: "Mail")
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.launch(notes, window: 21, frame: CGRect(x: 200, y: 150, width: 800, height: 600))
    world.launch(mail, window: 31, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(110))
    _ = engine.apply(.pid(200), .percent(125))

    // Act
    let reply = engine.apply(.pid(300), .percent(125))

    // Assert
    #expect(World.outcome(reply)?.appliedPercent == 125)
    #expect(engine.snapshot.levels.first { $0.key.percent == 125 }?.pids == [200, 300])
  }

  @Test("Zooming in again at the fitted maximum is refused and the window stays at 148%")
  func zoomInAtTheFittedMaximumIsRefused() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 0, y: 33, width: 1728, height: 1084))
    world.windows.minimumSizes[11] = CGSize(width: 500, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    let frameAt148 = world.windows.frame(of: 11)

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .appWillNotShrink)
    #expect(failure?.what == "zoom Homebrew (sh.brew.app) to 150% refused: 148% is already the largest zoom its windows allow")
    // Not "use 125": that would be a step back, and a larger window would not help either.
    #expect(failure?.fix == "nothing to do: 148% is the largest zoom at which the app's windows fit this display")
    #expect(world.windows.frame(of: 11) == frameAt148)
    #expect(engine.snapshot.apps.first?.appliedPercent == 148)
  }

  @Test("Asking for the same percentage twice leaves the same state and moves nothing the second time")
  func aPercentageIsIdempotent() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.bundleID("sh.brew.app"), .percent(125))
    let movesAfterFirst = world.windows.moves.count
    let frameAfterFirst = world.windows.frame(of: 11)

    // Act
    let reply = engine.apply(.bundleID("sh.brew.app"), .percent(125))

    // Assert
    #expect(World.outcome(reply)?.appliedPercent == 125)
    #expect(world.windows.moves.count == movesAfterFirst)
    #expect(world.windows.frame(of: 11) == frameAfterFirst)
  }

  @Test("When one of two windows cannot shrink enough, both stay exactly where they were")
  func aRefusedStepIsAllOrNothing() {
    // Arrange: the second window will not go below 1700 by 1000 points.
    let world = World()
    let small = CGRect(x: 100, y: 100, width: 800, height: 600)
    let large = CGRect(x: 0, y: 33, width: 1700, height: 1000)
    world.launch(homebrew, window: 11, frame: small)
    world.launch(homebrew, window: 12, title: "Second", frame: large)
    world.windows.minimumSizes[12] = CGSize(width: 1700, height: 1000)
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .appWillNotShrink)
    #expect(failure?.what == "zoom Homebrew (sh.brew.app) to 110% refused: the app will not shrink below 1700x1000, and 110% needs 1546x909")
    #expect(failure?.leftChanged == "nothing; the window is back at 1700x1000")
    #expect(world.windows.frame(of: 11) == small)
    #expect(world.windows.frame(of: 12) == large)
    #expect(world.journal.journal.entries.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(engine.snapshot.levels.isEmpty)
  }

  @Test("An app that does not answer is reported as MS2005 and no window moves")
  func aSilentAppIsReported() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.windows.silentPIDs = [100]
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .appDidNotAnswer)
    #expect(failure?.what == "zoom Homebrew (sh.brew.app) to 110% stopped: the app did not answer within 1 second")
    #expect(world.windows.moves.isEmpty)
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("A virtual display that cannot be created is reported as MS3001 and no window moves")
  func aMissingDisplayIsReported() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.displays.failingPercents = [110]
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .virtualDisplayUnavailable)
    #expect(failure?.leftChanged == "nothing; no window was moved")
    #expect(world.windows.moves.isEmpty)
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(world.journal.journal.entries.isEmpty)
    #expect(world.presentation.uncovers == 1)
  }

  @Test("A step that fails after windows moved says which windows it could not put back")
  func aFailedRollbackIsReportedHonestly() {
    // Arrange: the second window is too large for any zoom, and after both
    // windows were placed the first one stops accepting moves.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 0, y: 33, width: 1700, height: 1000))
    world.windows.minimumSizes[12] = CGSize(width: 1700, height: 1000)
    world.windows.beforeMove = {
      if world.windows.moves.count >= 2 { world.windows.stuckWindows = [11] }
    }
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .appWillNotShrink)
    #expect(failure?.leftChanged == "zoom Homebrew (sh.brew.app) failed and 1 of its windows could not be put back (MS5001)")
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
    #expect(world.journal.journal.entries.first?.state == .unresolved)
    #expect(engine.snapshot.hasUnresolvedWindows == true)
  }

  @Test("A step that fails after windows moved names the window that is still away, so no notice can say the windows are back")
  func aFailedRollbackNamesTheWindowThatIsStillAway() {
    // Arrange: the second window is too large for any zoom, and after both
    // windows were placed the first one stops accepting moves.
    let world = World()
    world.launch(homebrew, window: 11, title: "Formulae", frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 0, y: 33, width: 1700, height: 1000))
    world.windows.minimumSizes[12] = CGSize(width: 1700, height: 1000)
    world.windows.beforeMove = {
      if world.windows.moves.count >= 2 { world.windows.stuckWindows = [11] }
    }
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let failure = World.failure(reply)
    #expect(
      failure?.restore
        == RestoreReport(restored: 1, missing: [RestoreReport.Missing(appName: "Homebrew", bundleID: "sh.brew.app", title: "Formulae")]))
  }

  @Test("A refused zoom that put every window back carries no restore report")
  func aCleanRefusalCarriesNoRestoreReport() {
    // Arrange: the only window is too large for any zoom.
    let world = World()
    world.launch(homebrew, window: 12, frame: CGRect(x: 0, y: 33, width: 1700, height: 1000))
    world.windows.minimumSizes[12] = CGSize(width: 1700, height: 1000)
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .appWillNotShrink)
    #expect(failure?.restore == nil)
  }

  @Test("A window that took its new place and then stopped answering is put back, and nothing of the step stays in the journal")
  func aPartlyMovedWindowIsRolledBack() {
    // Arrange: the window moves, and its app stops answering before the engine can read it back.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.windows.movesThenFails = [11]
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    #expect(World.failure(reply)?.code == .appDidNotAnswer)
    #expect(world.windows.frame(of: 11) == CGRect(x: 220, y: 225, width: 900, height: 632))
    #expect(world.journal.journal.entries.isEmpty)
    #expect(engine.snapshot.levels.isEmpty)
  }

  @Test("A level that still holds a window that could not be moved back is not removed")
  func aLevelWithAStuckWindowStays() {
    // Arrange: the second window is too large for any zoom, and after both
    // windows were placed the first one stops accepting moves.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 0, y: 33, width: 1700, height: 1000))
    world.windows.minimumSizes[12] = CGSize(width: 1700, height: 1000)
    world.windows.beforeMove = {
      if world.windows.moves.count >= 2 { world.windows.stuckWindows = [11] }
    }
    let engine = world.makeEngine()

    // Act
    _ = engine.apply(.frontmost, .zoomIn)

    // Assert
    #expect(world.displays.removed.isEmpty)
    #expect(engine.snapshot.levels.map(\.key) == [LevelKey(realDisplayID: 1, percent: 110)])
  }

  @Test("A window that closes while its app is being zoomed does not fail the step for the other windows")
  func aWindowThatClosesMidStepIsLeftOut() {
    // Arrange: the second window cannot get narrower than 500 points, so at
    // 110% it sticks out of its level and is shifted. It closes before that shift.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 1200, y: 100, width: 500, height: 600))
    world.windows.minimumSizes[12] = CGSize(width: 500, height: 100)
    world.windows.beforeMove = {
      if world.windows.moves.count == 2 { world.windows.windowsByPID[100]?.removeAll { $0.id == 12 } }
    }
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    #expect(World.outcome(reply)?.appliedPercent == 110)
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
  }

  @Test("When no still can be shown the zoom is refused and no window moves")
  func aMissingStillStopsTheStep() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.presentation.coverError = PresentationError.captureFailed("no still within 1 second")
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .captureFailed)
    #expect(failure?.leftChanged == "nothing; no window was moved")
    #expect(world.windows.moves.isEmpty)
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("A zoom whose live picture never arrives puts the window back")
  func aMissingLivePictureRestoresTheApp() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.presentation.presentError = PresentationError.captureFailed("no live frame within 1 second")
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .captureFailed)
    #expect(failure?.leftChanged == "nothing; the windows were restored")
    #expect(failure?.restore == RestoreReport(restored: 1, missing: []))
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(world.journal.journal.entries.isEmpty)
    #expect(engine.snapshot.levels.isEmpty)
  }

  @Test("Clicks are held on a window from its cover until its live picture is shown")
  func coveredFramesArePublishedDuringTheStep() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    var coveredWhileMoving: [CGRect] = []
    world.windows.beforeMove = { coveredWhileMoving = engine.snapshot.covered }

    // Act
    _ = engine.apply(.frontmost, .zoomIn)

    // Assert
    #expect(coveredWhileMoving == [fixtureFrame])
    #expect(engine.snapshot.covered.isEmpty)
  }

  @Test("Zooming out at 100% succeeds and changes nothing")
  func zoomOutAtBaseIsANoOp() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomOut)

    // Assert
    #expect(World.outcome(reply)?.appliedPercent == 100)
    #expect(world.windows.moves.isEmpty)
  }

  @Test("Zooming in at 175% is refused because it is the largest step")
  func zoomInAtTheTopIsRefused() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(175))

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .appWillNotShrink)
    #expect(failure?.what == "zoom Homebrew (sh.brew.app) refused: 175% is the largest step")
  }

  @Test("An unknown app name is refused and names the closest running app")
  func anUnknownNameNamesTheClosestApp() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(notes, window: 21, frame: fixtureFrame)
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.name("Homebrw"), .zoomIn)

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .noSuchApp)
    #expect(failure?.what == "no running app matches \"Homebrw\"")
    #expect(failure?.fix == "the closest running app is Homebrew (sh.brew.app); or use `frontmost`")
    #expect(world.windows.moves.isEmpty)
  }

  @Test("The unique beginning of an app's name is enough to name it, in any case")
  func aNamePrefixResolves() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(notes, window: 21, frame: fixtureFrame)
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.name("home"), .percent(110))

    // Assert
    #expect(World.outcome(reply)?.app == homebrew)
  }

  @Test("A percentage that is not a step is refused with the list of steps")
  func aNonStepIsRefused() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .percent(130))

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .notAZoomStep)
    #expect(failure?.what == "130 is not a zoom step")
    #expect(failure?.fix == "use one of 100, 110, 125, 150, 175, or `in`, `out` or `reset`")
  }

  @Test("An app whose only window is in native full screen refuses zoom")
  func fullScreenRefusesZoom() {
    // Arrange
    let world = World()
    world.apps.running = [homebrew]
    world.apps.front = homebrew
    world.windows.windowsByPID[100] = [
      WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), isFullScreen: true)
    ]
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .windowInFullScreen)
    #expect(failure?.fix == "leave full screen, then zoom")
    #expect(world.windows.moves.isEmpty)
  }

  @Test("Without Accessibility the zoom is refused with MS1001 before anything moves")
  func missingAccessibilityIsReported() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.permissions.accessibility = false
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    #expect(World.failure(reply)?.code == .accessibilityNotGranted)
    #expect(world.windows.moves.isEmpty)
  }

  @Test("Without Screen Recording the zoom is refused with MS1002 before anything moves")
  func missingScreenRecordingIsReported() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.permissions.screenRecording = false
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    #expect(World.failure(reply)?.code == .screenRecordingNotGranted)
    #expect(world.windows.moves.isEmpty)
  }

  @Test("The agent is on watch from before the first window of its first zoom moves, and until every window is back")
  func theWatchStartsBeforeTheFirstMove() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    var awayAtTheFirstMove: Bool?
    world.windows.beforeMove = { if awayAtTheFirstMove == nil { awayAtTheFirstMove = engine.snapshot.hasWindowsAway } }

    // Act
    let beforeTheZoom = engine.snapshot.hasWindowsAway
    _ = engine.apply(.frontmost, .percent(125))
    let whileZoomed = engine.snapshot.hasWindowsAway
    _ = engine.apply(.frontmost, .reset)

    // Assert: an agent that hangs in the middle of its first step must be ended and restored after too.
    #expect(beforeTheZoom == false)
    #expect(awayAtTheFirstMove == true)
    #expect(whileZoomed == true)
    #expect(engine.snapshot.hasWindowsAway == false)
  }

  @Test("When the new level cannot be put on record, the zoom stops before any window moves")
  func aLevelThatIsNotOnRecordEndsTheStep() {
    // Arrange: the write of the windows' frames works, the write of the new level does not.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    world.journal.savesBeforeOneFailure = 1

    // Act
    let reply = engine.apply(.frontmost, .percent(125))

    // Assert: a window on a display that no record names could not be brought back after a crash.
    let failure = World.failure(reply)
    #expect(failure?.code == .unexpected)
    #expect(failure?.leftChanged == "nothing; no window was moved")
    #expect(world.windows.moves.isEmpty)
    #expect(engine.snapshot.levels.isEmpty)
    #expect(world.displays.removed == [1001])
  }

  @Test("A window that does not move in from the edge of its level undoes the step: no part of a zoomed window is left without a picture")
  func aWindowThatRefusesTheShiftUndoesTheStep() {
    // Arrange: the second window cannot get narrower than 500 points, so at 110% it sticks out of its level
    // and is shifted. It takes that shift without moving. The two moves back find it willing again.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 1200, y: 100, width: 500, height: 600))
    world.windows.minimumSizes[12] = CGSize(width: 500, height: 100)
    world.windows.beforeMove = {
      if world.windows.moves.count == 2 { world.windows.stuckWindows = [12] }
      if world.windows.moves.count == 3 { world.windows.stuckWindows = [] }
    }
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    #expect(World.failure(reply)?.code == .unexpected)
    #expect(world.windows.frame(of: 11) == CGRect(x: 100, y: 100, width: 800, height: 600))
    #expect(world.windows.frame(of: 12) == CGRect(x: 1200, y: 100, width: 500, height: 600))
    #expect(world.journal.journal.entries.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
  }
}

@Suite("Resetting and restoring")
struct EngineRestoreTests {
  @Test("Reset returns the window to its exact frame, removes the level and forgets the step")
  func resetRestoresTheExactFrame() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))

    // Act
    let reply = engine.apply(.frontmost, .reset)

    // Assert
    #expect(World.outcome(reply)?.appliedPercent == 100)
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(world.displays.removed == [1001])
    #expect(world.pointer.left == [LevelKey(realDisplayID: 1, percent: 125)])
    #expect(world.journal.journal.entries.isEmpty)
    #expect(world.settings.settings.apps["sh.brew.app"] == nil)
    #expect(engine.snapshot.apps.isEmpty)
  }

  @Test("Reset covers the zoomed window with a still before it moves back, then lets the still settle")
  func resetCoversTheWindowBeforeItMovesBack() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    let coversBeforeReset = world.presentation.covers.count
    var coversAtFirstMoveBack: Int?
    world.windows.beforeMove = {
      if coversAtFirstMoveBack == nil { coversAtFirstMoveBack = world.presentation.covers.count - coversBeforeReset }
    }

    // Act
    _ = engine.apply(.frontmost, .reset)

    // Assert
    #expect(coversAtFirstMoveBack == 1)
    // The picture of the 125% window is where the still has to be.
    #expect(world.presentation.covers.last == [CoverRequest(window: 11, onScreenFrame: CGRect(x: 220, y: 226, width: 900, height: 631))])
    #expect(world.presentation.settles == 1)
  }

  @Test("A window the user moved while zoomed resets to where its picture was")
  func aMovedWindowResetsToItsPicture() {
    // Arrange: at 125% the window sits at (10176, 2184) on the virtual display.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 10276, y: 2234, width: 720, height: 505)))

    // Act
    _ = engine.apply(.frontmost, .reset)

    // Assert
    #expect(world.windows.frame(of: 11) == CGRect(x: 345, y: 288, width: 900, height: 631))
  }

  @Test("After a crash, a new instance restores every window from the journal and removes the displays")
  func restoreAfterACrashUsesTheJournal() {
    // Arrange: one instance zooms and then disappears without restoring.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    let restoreOnly = world.makeEngine()

    // Act
    let report = restoreOnly.restoreAll(reason: .afterCrash)

    // Assert
    #expect(report == RestoreReport(restored: 1, missing: []))
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(world.displays.removed == [1001])
    #expect(world.journal.journal.entries.isEmpty)
    #expect(world.journal.journal.levels.isEmpty)
  }

  @Test("A process ID that now belongs to another app is not touched by a restore")
  func aReusedProcessIDIsLeftAlone() {
    // Arrange: Homebrew was zoomed, quit unnoticed, and its ID went to Notes.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    let impostor = AppIdentity(pid: 100, bundleID: "com.example.notes", name: "Notes")
    world.apps.running = [impostor]
    world.windows.windowsByPID[100] = [WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 50, y: 50, width: 400, height: 300))]
    let movesBefore = world.windows.moves.count
    let engine = world.makeEngine()

    // Act
    let report = engine.restoreAll(reason: .afterCrash)

    // Assert
    #expect(report == RestoreReport(restored: 0, missing: []))
    #expect(world.windows.moves.count == movesBefore)
    #expect(world.windows.frame(of: 11) == CGRect(x: 50, y: 50, width: 400, height: 300))
  }

  @Test("A window stranded on another desktop stays in the journal and is reported, then comes back once its app is in front")
  func aStrandedWindowIsReportedAndRetried() {
    // Arrange: the window still exists but Accessibility no longer lists it.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.windows.elsewhere = [11]

    // Act
    let first = engine.restoreAll(reason: .userRequest)
    // Only bringing the app forward makes the window visible again, shrunken:
    // a retry that looked for it first would not find it.
    world.windows.listedOnceInFront[100] = [
      WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    ]
    let second = engine.retryUnresolved()

    // Assert
    #expect(first == RestoreReport(restored: 0, missing: [RestoreReport.Missing(appName: "Homebrew", bundleID: "sh.brew.app", title: "Main")]))
    #expect(world.windows.broughtForward == [100])
    #expect(second == RestoreReport(restored: 1, missing: []))
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(engine.snapshot.hasUnresolvedWindows == false)
  }

  @Test("A window whose display is gone is restored at the same relative place on the display that is left")
  func aMissingDisplayFallsBackToASurvivor() {
    // Arrange: the window was 220 points right and 192 points below the
    // usable corner of a display that no longer exists.
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "Main", realFrame: fixtureFrame,
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632),
      percent: 125, zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505),
      stateSince: Date(timeIntervalSince1970: 0))
    let survivor = RealDisplay(
      id: 2, uuid: "DISPLAY-2", bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
      usable: CGRect(x: 0, y: 25, width: 1440, height: 875))

    // Act
    let goal = RestorePlanner.target(
      for: entry, currentFrame: CGRect(x: 300, y: 300, width: 720, height: 505), geometry: nil, displays: [survivor])

    // Assert
    #expect(goal.frame == CGRect(x: 220, y: 217, width: 900, height: 632))
    #expect(goal.exact == false)
    #expect(RestorePlanner.isRestored(actual: goal.frame, target: goal.frame, exact: false, displays: [survivor]) == true)
  }

  @Test("A window is found by its number first, then by its title, then by its shrunken size")
  func matchingOrder() {
    // Arrange
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "Formulae", realFrame: fixtureFrame,
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: fixtureFrame, percent: 125,
      zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505), stateSince: Date(timeIntervalSince1970: 0))
    let numbered = WindowInfo(id: 11, pid: 100, title: "Renamed", frame: CGRect(x: 0, y: 0, width: 10, height: 10))
    let titled = WindowInfo(id: 0, pid: 100, title: "Formulae", frame: CGRect(x: 0, y: 0, width: 10, height: 10))
    let sized = WindowInfo(id: 0, pid: 100, title: "Other", frame: CGRect(x: 5, y: 5, width: 720, height: 505))
    let unrelated = WindowInfo(id: 0, pid: 100, title: "Other", frame: CGRect(x: 0, y: 0, width: 300, height: 200))

    // Act
    let byNumber = RestorePlanner.match(entry, in: [titled, numbered, sized])
    let byTitle = RestorePlanner.match(entry, in: [unrelated, titled, sized])
    let bySize = RestorePlanner.match(entry, in: [unrelated, sized])
    let none = RestorePlanner.match(entry, in: [unrelated])

    // Assert
    #expect(byNumber == numbered)
    #expect(byTitle == titled)
    #expect(bySize == sized)
    #expect(none == nil)
  }

  // Value: protects=a window restored onto a surviving display is kept whole on its usable area; fails_when=the clamp to the usable
  // area is removed or uses bounds instead of usable; why_new=aMissingDisplayFallsBackToASurvivor only covers a place that fits;
  // seam=none; no_claim=the live move by Accessibility (planner only)
  @Test("A window whose display is gone is pulled fully onto the display that is left, between its menu bar and its Dock")
  func aFallbackPlaceKeepsTheWholeWindowOnTheSurvivor() {
    // Arrange: the display that is left has a 25-point menu bar and an 80-point Dock, so its usable area ends at y 820.
    // One window would hang off its right and bottom edges, the other off its left and top edges.
    let survivor = RealDisplay(
      id: 2, uuid: "DISPLAY-2", bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
      usable: CGRect(x: 0, y: 25, width: 1440, height: 795))
    let offBottomRight = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "Main", realFrame: fixtureFrame,
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 900, y: 500, width: 900, height: 632),
      percent: 125, zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505),
      stateSince: Date(timeIntervalSince1970: 0))
    let offTopLeft = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 12, title: "Second", realFrame: fixtureFrame,
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: -100, y: -60, width: 900, height: 632),
      percent: 125, zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505),
      stateSince: Date(timeIntervalSince1970: 0))
    let onTheLevel = CGRect(x: 300, y: 300, width: 720, height: 505)

    // Act
    let bottomRight = RestorePlanner.target(for: offBottomRight, currentFrame: onTheLevel, geometry: nil, displays: [survivor])
    let topLeft = RestorePlanner.target(for: offTopLeft, currentFrame: onTheLevel, geometry: nil, displays: [survivor])

    // Assert: the usable area decides, not the display's bounds (which would give y 268 and y 0).
    #expect(bottomRight.frame == CGRect(x: 540, y: 188, width: 900, height: 632))
    #expect(bottomRight.exact == false)
    #expect(topLeft.frame == CGRect(x: 0, y: 25, width: 900, height: 632))
    #expect(topLeft.exact == false)
  }

  // Value: protects=a restore never guesses between look-alike windows and never reuses a claimed one; fails_when=the count==1
  // guards or the claimed filter are dropped; why_new=matchingOrder covers only unique candidates; seam=none;
  // no_claim=how the engine reports the unmatched entry (planner only)
  @Test("Two untitled windows of the same size are not guessed between, and a window already given to another entry is skipped")
  func lookAlikeWindowsAreNotGuessed() {
    // Arrange
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "Untitled", realFrame: fixtureFrame,
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: fixtureFrame, percent: 125,
      zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505), stateSince: Date(timeIntervalSince1970: 0))
    let first = WindowInfo(id: 0, pid: 100, title: "Untitled", frame: CGRect(x: 0, y: 0, width: 720, height: 505))
    let second = WindowInfo(id: 0, pid: 100, title: "Untitled", frame: CGRect(x: 40, y: 40, width: 720, height: 505))
    let numbered = WindowInfo(id: 11, pid: 100, title: "Untitled", frame: CGRect(x: 0, y: 0, width: 720, height: 505))

    // Act
    let ambiguous = RestorePlanner.match(entry, in: [first, second])
    let claimedSkipped = RestorePlanner.match(entry, in: [numbered, first], claimed: [11])

    // Assert
    #expect(ambiguous == nil)
    #expect(claimedSkipped == first)
  }

  // Value: protects=a window counts as restored only within one point, and a fallback place only on a real display;
  // fails_when=the tolerance grows or the on-display check is dropped; why_new=only the trivially equal case is tested;
  // seam=none; no_claim=the frame macOS reports after a real move (planner only)
  @Test("A window two points off its place, or left off every display, is not reported as back")
  func restoredMeansWithinOnePoint() {
    // Arrange
    let display = RealDisplay(
      id: 1, uuid: "DISPLAY-1", bounds: CGRect(x: 0, y: 0, width: 1440, height: 900),
      usable: CGRect(x: 0, y: 25, width: 1440, height: 875))

    // Act
    let twoOff = RestorePlanner.isRestored(
      actual: CGRect(x: 222, y: 225, width: 900, height: 632), target: fixtureFrame, exact: true, displays: [display])
    let rounded = RestorePlanner.isRestored(
      actual: CGRect(x: 221, y: 225.5, width: 900.5, height: 632), target: fixtureFrame, exact: true, displays: [display])
    let offEveryDisplay = RestorePlanner.isRestored(
      actual: CGRect(x: 3000, y: 225, width: 900, height: 632), target: fixtureFrame, exact: false, displays: [display])
    // The same question for a frame that is not at its place either, and is on the display: without the look at
    // the displays both would be refused, and the line above would prove nothing about that look.
    let elsewhereOnTheDisplay = RestorePlanner.isRestored(
      actual: CGRect(x: 300, y: 100, width: 900, height: 632), target: fixtureFrame, exact: false, displays: [display])

    // Assert
    #expect(twoOff == false)
    #expect(rounded == true)
    #expect(offEveryDisplay == false)
    #expect(elsewhereOnTheDisplay == true)
  }

  @Test("A zoomed window that can only be found by its title stays on record as owed, because it cannot be moved without its number")
  func aWindowWithoutANumberIsOwedNotForgotten() {
    // Arrange: the window is where the zoom put it, but its number can no longer be read.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = [WindowInfo(id: 0, pid: 100, title: "Main", frame: CGRect(x: 10176, y: 2184, width: 720, height: 505))]
    world.windows.elsewhere = [11]

    // Act
    let report = engine.restoreAll(reason: .userRequest)

    // Assert: it is still away, and the report says so instead of "every window is back".
    #expect(report == RestoreReport(restored: 0, missing: [RestoreReport.Missing(appName: "Homebrew", bundleID: "sh.brew.app", title: "Main")]))
    #expect(world.journal.journal.entries.map(\.state) == [.unresolved])
    #expect(world.displays.removed == [])
  }

  @Test("A window on a display that was moved in the arrangement goes back to the same place on that display")
  func aDisplayThatMovedTakesItsWindowsAlong() {
    // Arrange: the second display stood right of the built-in one when the
    // window was zoomed, and stands left of it now. Its UUID is the same.
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "Main",
      realFrame: CGRect(x: 2000, y: 100, width: 900, height: 632), realDisplayID: 2, realDisplayUUID: "DISPLAY-2",
      relativeFrame: CGRect(x: 272, y: 75, width: 900, height: 632), percent: 125,
      zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505), stateSince: Date(timeIntervalSince1970: 0),
      realDisplayBounds: CGRect(x: 1728, y: 0, width: 1920, height: 1080))
    let moved = RealDisplay(
      id: 2, uuid: "DISPLAY-2", bounds: CGRect(x: -1920, y: 0, width: 1920, height: 1080),
      usable: CGRect(x: -1920, y: 25, width: 1920, height: 1055))

    // Act
    let goal = RestorePlanner.target(
      for: entry, currentFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505), geometry: nil, displays: [testDisplay, moved])

    // Assert: 272 points from the display's left edge, as before; the old frame would be on the built-in display.
    #expect(goal.frame == CGRect(x: -1648, y: 100, width: 900, height: 632))
    #expect(goal.exact == false)
  }

  @Test("A window on a display that is smaller now is pulled onto it, and a display that is as it was gives the exact frame back")
  func aDisplayInAnotherModeKeepsItsWindowsOnScreen() {
    // Arrange: the window sat near the right edge of a display that was 1920 points wide.
    let entry = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "Main",
      realFrame: CGRect(x: 900, y: 100, width: 900, height: 632), realDisplayID: 1, realDisplayUUID: "DISPLAY-1",
      relativeFrame: CGRect(x: 900, y: 75, width: 900, height: 632), percent: 125,
      zoomedFrame: CGRect(x: 10720, y: 2084, width: 720, height: 505), stateSince: Date(timeIntervalSince1970: 0),
      realDisplayBounds: CGRect(x: 0, y: 0, width: 1920, height: 1080))
    let smaller = RealDisplay(
      id: 1, uuid: "DISPLAY-1", bounds: CGRect(x: 0, y: 0, width: 1280, height: 800), usable: CGRect(x: 0, y: 25, width: 1280, height: 775))
    let asItWas = RealDisplay(
      id: 1, uuid: "DISPLAY-1", bounds: CGRect(x: 0, y: 0, width: 1920, height: 1080), usable: CGRect(x: 0, y: 25, width: 1920, height: 1055))
    let zoomed = CGRect(x: 10720, y: 2084, width: 720, height: 505)

    // Act
    let pulled = RestorePlanner.target(for: entry, currentFrame: zoomed, geometry: nil, displays: [smaller])
    let exact = RestorePlanner.target(for: entry, currentFrame: zoomed, geometry: nil, displays: [asItWas])

    // Assert
    #expect(pulled.frame == CGRect(x: 380, y: 100, width: 900, height: 632))
    #expect(pulled.exact == false)
    #expect(exact.frame == CGRect(x: 900, y: 100, width: 900, height: 632))
    #expect(exact.exact == true)
  }

  @Test("After a reset that leaves one window behind, the window that came back is not zoomed again at the next check")
  func aPartialResetIsNotUndoneByTheNextCheck() {
    // Arrange: two windows at 125%; the second one will not move back.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, title: "Settings", frame: CGRect(x: 300, y: 300, width: 600, height: 400))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.stuckWindows = [12]

    // Act
    let reply = engine.apply(.frontmost, .reset)
    _ = engine.handle(.tick)

    // Assert: the app is at 100% again; only the window that is stuck is still owed.
    #expect(World.failure(reply)?.code == .partialRestore)
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.journal.journal.entries.map(\.windowNumber) == [12])
    #expect(world.journal.journal.entries.map(\.state) == [.unresolved])
    #expect(world.settings.settings.apps["sh.brew.app"] == nil)
  }

  @Test("After Restore all, an app that was zoomed while it had no window opens its next window unzoomed")
  func restoreAllAlsoEndsTheZoomOfAnAppWithoutWindows() {
    // Arrange: Homebrew is zoomed to 125% while it has no window.
    let world = World()
    world.apps.running = [homebrew]
    world.apps.front = homebrew
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))

    // Act
    _ = engine.restoreAll(reason: .userRequest)
    world.launch(homebrew, window: 12, frame: fixtureFrame)
    _ = engine.handle(.windowsChanged(pid: 100))

    // Assert
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.frame(of: 12) == fixtureFrame)
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("Clicks are held on a zoomed window's picture while a reset moves the window back")
  func clicksAreHeldDuringAReset() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    var heldAtTheMoveBack: [CGRect]?
    world.windows.beforeMove = { if heldAtTheMoveBack == nil { heldAtTheMoveBack = engine.snapshot.covered } }

    // Act
    _ = engine.apply(.frontmost, .reset)

    // Assert: the still lets a click through to whatever is under it.
    #expect(heldAtTheMoveBack == [CGRect(x: 220, y: 226, width: 900, height: 631)])
    #expect(engine.snapshot.covered == [])
  }

  @Test("After the restore of a quit, a zoom that was still waiting is refused and moves no window")
  func nothingIsZoomedAfterTheQuitRestore() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    _ = engine.restoreAll(reason: .quit)

    // Act: a key press that was queued behind the quit.
    let reply = engine.apply(.frontmost, .percent(125))

    // Assert: the displays go a moment later, with whatever is on them.
    #expect(World.failure(reply)?.code == .agentNotRunning)
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("After the restore of a quit, neither a launched app with a remembered zoom nor displays that settle zoom anything again")
  func eventsAfterTheQuitRestoreChangeNothing() {
    // Arrange: Homebrew's 125% is remembered.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    _ = engine.restoreAll(reason: .quit)

    // Act: what can still wait in the queue behind the quit.
    _ = engine.handle(.appLaunched(homebrew))
    _ = engine.handle(.tick)
    let notices = engine.handle(.displaysSettled)

    // Assert
    #expect(notices == [])
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("A journal that could not be written after a reset is written at the next check, so a later start does not move the window again")
  func aFailedJournalWriteIsRepeated() {
    // Arrange: the disk is full for the one write that follows the reset.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.failNextSaves = 1

    // Act
    _ = engine.apply(.frontmost, .reset)
    let onDiskAfterTheReset = world.journal.journal.entries.map(\.windowNumber)
    let checkIsNeeded = engine.snapshot.needsPeriodicCheck
    let notices = engine.handle(.tick)

    // Assert: the entry that still said "away" is gone from the disk, and nobody had to be told.
    #expect(onDiskAfterTheReset == [11])
    #expect(checkIsNeeded == true)
    #expect(notices == [])
    #expect(world.journal.journal.entries.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("While the journal cannot be written, the user is told once and not at every check")
  func aJournalThatStaysUnwrittenIsReportedOnce() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.failSaves = true
    _ = engine.apply(.frontmost, .reset)

    // Act
    let first = engine.handle(.tick)
    let second = engine.handle(.tick)

    // Assert
    #expect(
      first == [
        .failure(
          MSFailure(
            .unexpected, what: "the record of moved windows could not be written",
            leftChanged: "your windows are where they should be; the record on disk is older, and is written again every two seconds",
            fix: "free some disk space, or run `multi-scale doctor` to check the state folder; until then, quit multi-scale with its own Quit command"))
      ])
    #expect(second == [])
    #expect(world.windows.frame(of: 11) == fixtureFrame)
  }

  @Test("After Restore all windows, a launched app whose first window was still awaited is not zoomed when the window comes")
  func restoreAllEndsTheWaitForALaunchedApp() {
    // Arrange: Homebrew's 125% is remembered, and Homebrew was launched a moment ago and has no window yet.
    let world = World()
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    world.apps.running = [homebrew]
    let engine = world.makeEngine()
    _ = engine.handle(.appLaunched(homebrew))

    // Act
    _ = engine.restoreAll(reason: .userRequest)
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = engine.handle(.tick)

    // Assert: the restore the user asked for is not undone a moment later.
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(engine.snapshot.apps.isEmpty)
  }

  @Test("A window whose Accessibility element went stale during a restore stays on record as owed while the window server still has it")
  func aStaleElementDoesNotCloseTheEntry() {
    // Arrange: the window is listed, but a move says it is gone.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.staleWindows = [11]

    // Act
    let report = engine.restoreAll(reason: .userRequest)

    // Assert
    #expect(report == RestoreReport(restored: 0, missing: [RestoreReport.Missing(appName: "Homebrew", bundleID: "sh.brew.app", title: "Main")]))
    #expect(world.journal.journal.entries.map(\.state) == [.unresolved])
  }

  @Test("A retry that takes every entry also brings back a window whose \"waiting\" mark was never written")
  func aRetryOfEveryEntryDoesNotSkipAnUnmarkedOne() {
    // Arrange: after a crash the entry on disk still says "zoomed", not "waiting".
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    let engine = world.makeEngine()

    // Act
    let onlyMarked = engine.retryUnresolved()
    let every = engine.retryUnresolved(includingActive: true)

    // Assert
    #expect(onlyMarked == RestoreReport(restored: 0, missing: []))
    #expect(every == RestoreReport(restored: 1, missing: []))
    #expect(world.windows.frame(of: 11) == fixtureFrame)
  }

  @Test("A restore does not pass for complete while a damaged record of the windows is still in the way")
  func aRestoreBesideADamagedRecordSaysSo() {
    // Arrange: the journal cannot be read, and moving it aside fails too.
    let world = World()
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()

    // Act: a restore, and then somebody repairs the file.
    let report = engine.restoreAll(reason: .userRequest)
    let whileInTheWay = engine.unreadableRecordFailure()
    world.journal.loadError = nil
    let afterTheRepair = engine.unreadableRecordFailure()

    // Assert: "0 of 0" is not the last word while nobody could read which windows are away.
    #expect(report.total == 0)
    #expect(whileInTheWay?.code == .partialRestore)
    #expect(whileInTheWay?.what == "the record of moved windows at /state/journal.json could not be read")
    #expect(
      whileInTheWay?.fix
        == "move /state/journal.json to another folder and run `multi-scale restore` again; resize a window that kept its zoomed size by hand")
    #expect(afterTheRepair == nil)
  }

  @Test("A damaged journal that could not be moved aside is not written over: no zoom starts until it is out of the way")
  func aDamagedJournalInPlaceIsNotWrittenOver() {
    // Arrange: the journal cannot be read, and moving it aside fails too. It is the only record of windows that are away.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()

    // Act
    let refused = engine.apply(.frontmost, .percent(125))
    let savesWhileInTheWay = world.journal.saves
    let movesWhileInTheWay = world.windows.moves.count
    world.journal.quarantinedTo = "/state/journal.unreadable-1.json"
    let allowed = engine.apply(.frontmost, .percent(125))

    // Assert
    #expect(World.failure(refused)?.code == .unexpected)
    #expect(World.failure(refused)?.leftChanged == "nothing; no window was moved")
    #expect(savesWhileInTheWay == 0)
    #expect(movesWhileInTheWay == 0)
    #expect(World.outcome(allowed)?.appliedPercent == 125)
  }

  // Value: protects=a quit's answer names the damaged record in the way, not a disk error, as the cause of the unwritten record;
  // fails_when=the journalInTheWayOfAWrite cause is dropped; why_new=quit tests cover a full disk only;
  // seam=none; no_claim=the agent's wording of the quit reply (MultiScaleApp; FakeJournalStore stands in for the file)
  @Test("A quit with a damaged record in the way says that this record is why nothing was written")
  func aQuitNamesTheDamagedRecordAsTheCause() {
    // Arrange: the journal cannot be read, and moving it aside fails too.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()
    _ = engine.restoreAll(reason: .quit)

    // Act
    let written = engine.writeJournalNow(tries: 2) {}

    // Assert: nothing is written over the damaged record, and the cause says so.
    #expect(written == false)
    #expect(world.journal.saves == 0)
    #expect(engine.journalWriteFailure == "a record that cannot be read is in its place, and is not written over")
  }

  @Test("A journal that somebody repaired is taken over where it is: its windows are not put out of reach by moving the file aside")
  func aRepairedJournalIsTakenOver() {
    // Arrange: the journal cannot be read at the start, and cannot be moved aside. Then somebody repairs the file:
    // it names one window of another app that is still away. Moving the file aside would work by now.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()
    world.journal.loadError = nil
    world.journal.journal.entries = [
      JournalEntry(
        pid: 200, bundleID: "com.example.notes", appName: "Notes", windowNumber: 77, title: "", realFrame: CGRect(x: 300, y: 200, width: 800, height: 600),
        realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 300, y: 200, width: 800, height: 600), percent: 125,
        zoomedFrame: CGRect(x: 10176, y: 2184, width: 640, height: 480), state: .unresolved, stateSince: Date(timeIntervalSince1970: 0))
    ]
    world.journal.quarantinedTo = "/state/journal.unreadable-1.json"

    // Act
    let reply = engine.apply(.frontmost, .percent(125))

    // Assert: asked to move the file aside once, at the start, and never again; the repaired record is still on record.
    #expect(world.journal.quarantines == 1)
    #expect(World.outcome(reply)?.appliedPercent == 125)
    #expect(world.journal.journal.entries.map(\.windowNumber) == [77, 11])
  }

  @Test("A restore whose journal could not be written says so when it is asked, and writes it once it can")
  func aRestoreKnowsWhetherItsJournalIsWritten() {
    // Arrange: Homebrew at 125%. The disk takes no write while the windows are put back.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.failSaves = true
    let report = engine.restoreAll(reason: .userRequest)

    // Act: asked while the disk still refuses, and after it takes writes again.
    let whileItFails = engine.writeJournalNow()
    let onDiskWhileItFails = world.journal.journal.entries.count
    world.journal.failSaves = false
    let afterwards = engine.writeJournalNow()

    // Assert: the window is back, the file still named it, and then no longer does.
    #expect(report.restored == 1)
    #expect(whileItFails == false)
    #expect(onDiskWhileItFails == 1)
    #expect(afterwards == true)
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("A restore after somebody repaired the damaged journal brings its windows back at once, not at the second try")
  func aRestoreReadsARepairedJournalFirst() {
    // Arrange: Homebrew is at 125% on record. A new instance finds the journal unreadable and cannot move it aside;
    // then somebody repairs the file, which names the window that is still away.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()
    world.journal.loadError = nil

    // Act
    let report = engine.restoreAll(reason: .userRequest)

    // Assert
    #expect(report.restored == 1)
    #expect(report.missing.isEmpty)
    #expect(world.windows.frame(of: 11) == fixtureFrame)
  }

  @Test("A crash in the middle of a second zoom step finds on record where the picture was, not where it was before the user moved it")
  func theRecordFollowsThePictureBeforeASecondStep() {
    // Arrange: Homebrew at 125%. The user drags the picture 100 points right and down on the level's display,
    // and asks for 150% before the next periodic check has seen the move.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 10276, y: 2284, width: 720, height: 505)))
    // Empty at first is "not looked yet": an empty journal at the first move stays an answer of its own.
    var onRecordAtTheFirstMove: [CGRect]?
    world.windows.beforeMove = {
      if onRecordAtTheFirstMove == nil { onRecordAtTheFirstMove = world.journal.journal.entries.map(\.realFrame) }
    }

    // Act
    _ = engine.apply(.frontmost, .percent(150))

    // Assert: 100 points on the level's display are 125 on screen, in whole points.
    #expect(onRecordAtTheFirstMove == [CGRect(x: 345, y: 351, width: 900, height: 631)])
  }

  @Test("A window wider than the display it falls back to counts as restored at the place it was sent to")
  func anOversizedWindowAtItsFallbackPlaceIsRestored() {
    // Arrange: 900 points wide, sent to the corner of a display that is 400 wide. Its centre is off that display.
    let narrow = RealDisplay(
      id: 2, uuid: "DISPLAY-2", bounds: CGRect(x: 0, y: 0, width: 400, height: 900), usable: CGRect(x: 0, y: 25, width: 400, height: 875))
    let sentTo = CGRect(x: 0, y: 25, width: 900, height: 632)

    // Act
    let inPlace = RestorePlanner.isRestored(actual: sentTo, target: sentTo, exact: false, displays: [narrow])
    let offEveryDisplay = RestorePlanner.isRestored(
      actual: CGRect(x: 5000, y: 5000, width: 900, height: 632), target: sentTo, exact: false, displays: [narrow])

    // Assert: before, the entry stayed "owed" for ever, and no retry could clear it.
    #expect(inPlace == true)
    #expect(offEveryDisplay == false)
  }

  @Test("A relaunched window between two records of nearly one size gets its size back and keeps its place")
  func recordsOfNearlyOneSizeAreLookAlikes() {
    // Arrange: two windows called "Main" were 720 and 722 points wide on their level. One window comes back,
    // 721 wide: within a point of both, so nobody can say whose place it should get.
    func record(window: WindowID, zoomedWidth: CGFloat, realX: CGFloat) -> JournalEntry {
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: window, title: "Main",
        realFrame: CGRect(x: realX, y: 225, width: 900, height: 632), realDisplayID: 1, realDisplayUUID: "DISPLAY-1",
        relativeFrame: CGRect(x: realX, y: 192, width: 900, height: 632), percent: 125,
        zoomedFrame: CGRect(x: 10176, y: 2184, width: zoomedWidth, height: 505), state: .record,
        stateSince: Date(timeIntervalSince1970: 0))
    }
    let records = [record(window: 11, zoomedWidth: 720, realX: 220), record(window: 12, zoomedWidth: 722, realX: 640)]
    let back = WindowInfo(id: 31, pid: 101, title: "Main", frame: CGRect(x: 50, y: 60, width: 721, height: 505))

    // Act
    let corrections = RestorePlanner.relaunchCorrections(records: records, windows: [back])

    // Assert
    #expect(corrections.map(\.size) == [CGSize(width: 900, height: 632)])
    #expect(corrections.map(\.origin) == [nil])
  }

  @Test("A retry of every entry also brings back a window whose entry said that it had just disappeared")
  func aRetryOfEveryEntryTakesAClosingOneToo() throws {
    // Arrange: the record on disk says "closing": the window was not listed for a moment when the agent ended.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    let index = try #require(world.journal.journal.entries.firstIndex { $0.windowNumber == 11 })
    world.journal.journal.entries[index].state = .closing
    let engine = world.makeEngine()

    // Act
    let report = engine.retryUnresolved(includingActive: true)

    // Assert
    #expect(report == RestoreReport(restored: 1, missing: []))
    #expect(world.windows.frame(of: 11) == fixtureFrame)
  }

  @Test("A window whose frame is not a number is left alone, and the app's other window is zoomed")
  func aWindowWithoutAFrameIsLeftAlone() {
    // Arrange: Homebrew has two windows, and the second reports a frame that is not a number.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, title: "Odd", frame: CGRect(x: CGFloat.nan, y: 100, width: 400, height: 300))
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .percent(125))

    // Assert: zoomed with the one window that can be placed; the other never moved and is on no record.
    #expect(World.outcome(reply)?.appliedPercent == 125)
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
    #expect(world.windows.moves.allSatisfy { $0.window == 11 })
  }

  @Test("A window that answers a move with a frame that is not a number fails the step, and no such frame goes on record")
  func anAnswerThatIsNotANumberFailsTheStep() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.windows.answersNonsense = [11]
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .percent(125))

    // Assert: MS2005, as for an app that does not answer. What stays on record is the frame from before the step.
    #expect(World.failure(reply)?.code == .appDidNotAnswer)
    #expect(world.journal.journal.entries.map(\.realFrame) == [fixtureFrame])
    #expect(world.journal.journal.entries.compactMap(\.zoomedFrame) == [])
  }

  @Test("A restore does not ask a window for a frame that is not a number: the window stays owed")
  func aRestoreNeverAsksForAFrameThatIsNotANumber() throws {
    // Arrange: the journal of an earlier run names Homebrew's zoomed window with a real frame that is not a number.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    let index = try #require(world.journal.journal.entries.firstIndex { $0.windowNumber == 11 })
    world.journal.journal.entries[index].realFrame = CGRect(x: CGFloat.nan, y: 225, width: 900, height: 632)
    let engine = world.makeEngine()
    let movesBefore = world.windows.moves.count

    // Act
    let report = engine.restoreAll(reason: .afterCrash)

    // Assert: nothing was asked of the window, and it is named as not restored.
    #expect(world.windows.moves.count == movesBefore)
    #expect(report.restored == 0)
    #expect(report.missing.count == 1)
  }

  @Test("A quit whose last write of the record fails writes it again before the agent ends")
  func aQuitTriesItsLastWriteAgain() {
    // Arrange: Homebrew at 125%. The disk refuses the next two writes: the one of the quit's restore, and one more.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.failNextSaves = 2
    _ = engine.restoreAll(reason: .quit)
    let namedOnDiskAfterTheRestore = world.journal.journal.entries.map(\.windowNumber)
    var pauses = 0

    // Act
    let written = engine.writeJournalNow(tries: 5) { pauses += 1 }

    // Assert: after one pause the file no longer names the window that is back.
    #expect(namedOnDiskAfterTheRestore == [11])
    #expect(written == true)
    #expect(pauses == 1)
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("A quit knows when its record could not be written at all, and why")
  func aQuitKnowsThatItsRecordIsNotWritten() {
    // Arrange: as above, with a disk that takes no write at all.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    let causeWhileWritesWork = engine.journalWriteFailure
    world.journal.failSaves = true
    _ = engine.restoreAll(reason: .quit)
    var pauses = 0

    // Act
    let written = engine.writeJournalNow(tries: 5) { pauses += 1 }

    // Assert: five tries with a pause between two of them, the file still names the window, and the
    // system's own words for the failure are kept for the answer.
    #expect(written == false)
    #expect(pauses == 4)
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
    #expect(causeWhileWritesWork == nil)
    #expect(engine.journalWriteFailure?.isEmpty == false)
    // The folder is there: a full disk is not told as a folder that is gone.
    #expect(engine.journalWriteFailure != "its folder is not there")
  }

  @Test("A restore that the running agent is asked for says so when the record of it could not be written")
  func aRestoreSaysThatItsRecordIsOwed() {
    // Arrange: Homebrew at 125%. From now on the disk takes no write.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.failSaves = true

    // Act: every window is put back; then the disk takes writes again, and the next check writes the record.
    let report = engine.restoreAll(reason: .userRequest)
    let owed = engine.unwrittenRecordFailure()
    world.journal.failSaves = false
    _ = engine.handle(.tick)
    let afterTheWrite = engine.unwrittenRecordFailure()

    // Assert: "restored 1 of 1" alone would let the caller take the record for written.
    #expect(report.restored == 1)
    #expect(owed?.code == .unexpected)
    #expect(owed?.leftChanged == "your windows are where they should be; the record on disk is older, and is written again every two seconds")
    #expect(afterTheWrite == nil)
  }

  @Test("A restore that changed nothing has no unwritten record to report, and no notice follows, while the disk takes no write")
  func aRestoreThatChangedNothingOwesNoRecord() {
    // Arrange: Homebrew quit while it was zoomed to 125%, a quarter of a second past the full second, and its
    // record was written. The file keeps that moment to the second. From now on the disk takes no write.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.clock.advance(0.25)
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    world.journal.failSaves = true

    // Act: the running agent is asked to restore. Nothing is away, and the restore's write of the unchanged
    // record fails. Then the periodic check comes.
    let report = engine.restoreAll(reason: .userRequest)
    let owed = engine.unwrittenRecordFailure()
    let toldAtTheNextCheck = engine.handle(.tick)

    // Assert: the file says the same already. "The record could not be written" with exit code 1 would be the
    // answer to a restore that had nothing to do, and the notice about the record would come up for nothing.
    #expect(report.restored == 0)
    #expect(report.missing.isEmpty)
    #expect(owed == nil)
    #expect(toldAtTheNextCheck == [])
    #expect(engine.snapshot.needsPeriodicCheck == false)
    #expect(world.journal.journal.entries.map(\.state) == [.record])
  }

  @Test("A restore that changed nothing still owes its record when the file on the disk cannot be read")
  func aRestoreOwesItsRecordWhileTheFileCannotBeRead() {
    // Arrange: Homebrew was zoomed to 125% and reset, and the record of that was written. Then the file cannot be
    // read, and the disk takes no write.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    _ = engine.apply(.frontmost, .reset)
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.failSaves = true

    // Act
    let report = engine.restoreAll(reason: .userRequest)

    // Assert: nothing is away, and nobody can say what the file holds, so the write stays owed.
    #expect(report.total == 0)
    #expect(engine.unwrittenRecordFailure()?.code == .unexpected)
    #expect(engine.snapshot.needsPeriodicCheck == true)
  }

  // Value: protects=a saved size that a failed write left owed stays owed while the folder then goes away, and is written once the folder is back writable;
  // fails_when=a read of the file that the folder held through does not become the engine's word on the file, and an older word clears what is owed;
  // why_new=the folder tests take the folder away before the first failed write; none reads the file back first and loses the folder after that; seam=none;
  // no_claim=a real volume and its permissions (MemoryJournal stands in: an empty journal for a removed file, failing saves for a folder that takes none)
  @Test("A saved size that a failed write left owed stays owed when the state folder then goes away, and is written once it is back")
  func aSavedSizeOwedBeforeTheFolderGoesIsWrittenOnceTheFolderIsBack() {
    // Arrange: Homebrew quit while zoomed, so the real size of its window is on record. Then the file is removed and the
    // folder takes no write, and the user restores every window: the write fails, and the file, read back, names nothing.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    world.journal.journal = Journal()
    world.journal.failSaves = true
    _ = engine.restoreAll(reason: .userRequest)
    let owedAfterTheRestore = engine.unwrittenRecordFailure() != nil

    // Act: the volume goes away and a check comes; then the volume is back, writable, and the next check comes.
    world.journal.folderGone = true
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let owedWhileTheFolderIsGone = engine.unwrittenRecordFailure() != nil
    world.journal.folderGone = false
    world.journal.failSaves = false
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the record stayed owed while the folder was gone, and the file holds it again once the folder is back.
    #expect(owedAfterTheRestore == true)
    #expect(owedWhileTheFolderIsGone == true)
    #expect(world.journal.journal.entries.map(\.state) == [.record])
  }

  // Value: protects=a quit of an engine that started while its state folder was gone does not say its record is written while the folder is still gone;
  // fails_when=the empty read of a folder that was not there becomes the engine's word on the file, and the quit's failed write passes for a written one;
  // why_new=the quit tests take the folder away after the start; none starts with the folder gone and a record on the volume that names a window; seam=none;
  // no_claim=what the agent and the keeper do with the answer (MultiScaleApp); MemoryJournal stands in for the volume
  @Test("A quit of a tool that started while its state folder was gone does not say that the record is written while the folder is still gone")
  func aQuitAfterAStartWithTheFolderGoneDoesNotTakeAnEmptyReadForTheRecord() {
    // Arrange: the record on the volume names Homebrew's window at 125%, and the volume is away when the tool starts.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.journal.folderGone = true
    let engine = world.makeEngine()

    // Act: the tool quits while the folder is still gone.
    _ = engine.restoreAll(reason: .quit)
    let written = engine.writeJournalNow(tries: 1) {}

    // Assert: nothing says that the file holds what this engine knows: the record on the volume still names the window.
    #expect(written == false)
    #expect(world.journal.journal.entries.count == 1)
  }

  // Value: protects=a quit of a tool that started as its state folder went away, or came back, in the middle of its read of the record does not say the record is written;
  // fails_when=the start takes the read for the word on the file when the folder was there only before the read or only after it; the quit's failed write passes for written;
  // why_new=the start test has the folder gone before and after its read; none loses the folder in the middle of the read, or finds it back right after it; seam=none;
  // no_claim=a real volume and the moment it mounts (MemoryJournal.beforeLoad and afterLoad stand in); what the agent does with the answer (MultiScaleApp)
  @Test("A quit of a tool whose state folder went away or came back during its read at the start does not say that the record is written")
  func aQuitAfterAStartWhoseFolderChangedDuringTheReadDoesNotTakeThatReadForTheRecord() {
    // Arrange: the record on each volume names Homebrew's window at 125%. One tool starts as its volume goes away in the
    // middle of its read of the record. The other starts with its volume gone, which is back right after the read, and
    // goes away again before the tool quits.
    let goesAway = World()
    goesAway.launch(homebrew, window: 11, frame: fixtureFrame)
    let firstOfTheOne = goesAway.makeEngine()
    _ = firstOfTheOne.apply(.frontmost, .percent(125))
    goesAway.journal.beforeLoad = { goesAway.journal.folderGone = true }
    let startedAsItGoesAway = goesAway.makeEngine()
    goesAway.journal.beforeLoad = nil
    let comesBack = World()
    comesBack.launch(homebrew, window: 11, frame: fixtureFrame)
    let firstOfTheOther = comesBack.makeEngine()
    _ = firstOfTheOther.apply(.frontmost, .percent(125))
    comesBack.journal.folderGone = true
    comesBack.journal.afterLoad = { comesBack.journal.folderGone = false }
    let startedAsItComesBack = comesBack.makeEngine()
    comesBack.journal.afterLoad = nil
    comesBack.journal.folderGone = true

    // Act: each tool quits while its folder is gone.
    let written = [startedAsItGoesAway, startedAsItComesBack].map { engine in
      _ = engine.restoreAll(reason: .quit)
      return engine.writeJournalNow(tries: 1) {}
    }

    // Assert: nothing says that the file holds what the tool knows: the record on each volume still names the window.
    #expect(written == [false, false])
    #expect([goesAway, comesBack].map { $0.journal.journal.entries.count } == [1, 1])
  }

  // Value: protects=a saved size on the volume that the tool's start could not read, as its folder went away, is still on record after a restore while the folder was gone and its return;
  // fails_when=the write that the restore left owed goes to the file before the file is read, and the record of the run before is lost;
  // why_new=the start tests with the folder gone end at a quit while it is still gone; none restores then and lets the folder come back; seam=none;
  // no_claim=a real volume and the moment the agent takes its lock (MemoryJournal stands in: an empty journal while the folder is gone)
  @Test("A saved size on a volume that the start could not read stays on record after a restore while its folder was gone and the folder's return")
  func aRecordTheStartCouldNotReadIsNotWrittenOverOnceItsFolderIsBack() {
    // Arrange: Homebrew quit while zoomed, so the real size of its window is on record. The tool starts again as the
    // volume goes away, and the user restores every window while it is gone.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    world.journal.folderGone = true
    let engine = world.makeEngine()
    _ = engine.restoreAll(reason: .userRequest)
    let owedWhileTheFolderIsGone = engine.unwrittenRecordFailure() != nil
    let causeWhileTheFolderIsGone = engine.journalWriteFailure

    // Act: the volume is back, and a check comes.
    world.journal.folderGone = false
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the restore owed its record while the folder was gone, for that reason. Once it is back, the record on the
    // volume is read and kept, in the file and in the tool, and nothing is owed any more.
    #expect(owedWhileTheFolderIsGone == true)
    #expect(causeWhileTheFolderIsGone == "its folder is not there")
    #expect(world.journal.journal.entries.map(\.state) == [.record])
    #expect(engine.currentJournal.entries.map(\.state) == [.record])
    #expect(engine.unwrittenRecordFailure() == nil)
  }

  // Value: protects=a zoom made once the folder is back keeps on record the saved size of the run before that the tool's start could not read;
  // fails_when=the zoom's record is written before the file is read, and the saved size of the run before is lost;
  // why_new=the start tests with the folder gone never zoom; none writes a zoom's record once the folder is back; seam=none;
  // no_claim=a real volume and the moment the agent takes its lock (MemoryJournal stands in: an empty journal while the folder is gone)
  @Test("A zoom once the state folder is back keeps on record the saved size of the run before that the start could not read")
  func aZoomAfterTheFolderIsBackKeepsTheRecordTheStartCouldNotRead() {
    // Arrange: Homebrew quit while zoomed, so the real size of its window is on record. The tool starts again as the
    // volume goes away; the volume is back, and Notes runs.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.journal.folderGone = false
    world.launch(notes, window: 21, frame: CGRect(x: 300, y: 200, width: 800, height: 600))

    // Act
    let zoomed = engine.apply(.frontmost, .percent(125))

    // Assert: Notes is zoomed, and the file names Homebrew's saved size beside Notes' window.
    let onFile = world.journal.journal.entries.sorted { $0.windowNumber < $1.windowNumber }
    #expect(World.outcome(zoomed)?.appliedPercent == 125)
    #expect(onFile.map(\.windowNumber) == [11, 21])
    #expect(onFile.map(\.state) == [.record, .active])
  }

  // Value: protects=a saved size that the tool's start read as its state folder came back is spent at the app's next launch, and not read in again from the file;
  // fails_when=a start whose read found the file is taken for one that read nothing, and the file's older record is taken over again after it was spent;
  // why_new=the start tests with the folder gone read no file; none finds the file as the folder comes back and then spends a record; seam=none;
  // no_claim=a real volume and the moment it mounts (MemoryJournal.beforeLoad stands in)
  @Test("A saved size that the start read as its state folder came back is spent at the app's next launch and not read in again")
  func aRecordTheStartReadAsItsFolderCameBackIsSpentOnce() {
    // Arrange: Homebrew quit while zoomed, so the real size of its window is on record. The tool starts again as the
    // volume comes back: gone when the start asks for the folder, back for the read. Homebrew is launched again with one
    // window of the zoomed size, which its user has put at (350, 200).
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    let zoomedSize = world.windows.frame(of: 11)?.size
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    world.journal.folderGone = true
    world.journal.beforeLoad = { world.journal.folderGone = false }
    let engine = world.makeEngine()
    world.journal.beforeLoad = nil
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 350, y: 200, width: 720, height: 505))

    // Act: the relaunch, the check after it, at which the remembered zoom comes back, and a reset.
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the window had the zoomed size, and got its real size back; the record is spent, in the file as in the tool.
    #expect(zoomedSize == CGSize(width: 720, height: 505))
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 900, height: 632))
    #expect(world.journal.journal.entries.filter { $0.state == .record }.isEmpty)
    #expect(engine.currentJournal.entries.filter { $0.state == .record }.isEmpty)
  }

  // Value: protects=a record on a volume that the start could not read, and that cannot be read for another reason than damage once the folder is back, is written over as the start would, without moving the file aside, and that is told;
  // fails_when=a file that cannot be read for want of permission is taken for a damaged one and moved aside, or nothing is written at all, or nobody hears of it;
  // why_new=the take-over tests read a file that can be read, or a damaged one; none fails the read for another reason; seam=none;
  // no_claim=a real volume and its permissions (MemoryJournal stands in: a read error that is no damage)
  @Test("A record the start could not read, and that cannot be read for want of permission once the folder is back, is written as at the start")
  func aRecordTheStartCouldNotReadThatCannotBeReadForAnotherReasonIsWritten() {
    // Arrange: the tool starts while the state folder is gone. The folder is back, and the file in it cannot be read
    // for want of permission.
    let world = World()
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.journal.folderGone = false
    world.journal.loadError = NoPermissionToRead()

    // Act: a restore, and the first event after it.
    _ = engine.restoreAll(reason: .userRequest)
    let told = engine.handle(.appActivated(pid: 200))

    // Assert: the record is written, nothing is owed, the file was not moved aside, and the failure to read it is told.
    #expect(world.journal.saves == 1)
    #expect(engine.unwrittenRecordFailure() == nil)
    #expect(world.journal.quarantines == 0)
    #expect(told == [.failure(MSFailure(.unexpected, what: "unexpected failure: no permission to read the file"))])
  }

  // Value: protects=a damaged record on a volume that the start could not read, which cannot be moved aside once the folder is back, is not written over and is named as unreadable;
  // fails_when=the damaged file found by the late read is not kept as the record in the way, and the next write goes over it;
  // why_new=the damaged-record tests find the damage at the start; none finds it once the folder of a start that read nothing is back; seam=none;
  // no_claim=a real volume and a damaged file (MemoryJournal stands in: loadError, a move aside that fails)
  @Test("A damaged record that the start could not read and that cannot be moved aside once the folder is back is not written over")
  func aDamagedRecordTheStartCouldNotReadIsNotWrittenOver() {
    // Arrange: the tool starts while the state folder is gone. The folder is back with a damaged record in it, which
    // cannot be moved aside.
    let world = World()
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.journal.folderGone = false
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil

    // Act: a restore, and two checks after it.
    _ = engine.restoreAll(reason: .userRequest)
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: nothing was written over the file, the record is still owed, and a restore's answer names the file.
    #expect(world.journal.saves == 0)
    #expect(engine.unwrittenRecordFailure() != nil)
    #expect(engine.unreadableRecordFailure()?.code == .partialRestore)
  }

  // Value: protects=a record that a failed write left owed while its file could not be read stays owed when the state folder then goes away, and is written once it is back;
  // fails_when=a read of a file that cannot be read leaves the older word on the file, and that word clears what is owed while the folder is gone;
  // why_new=the unreadable-file test keeps the folder; the folder tests read a file that can be read; none loses the folder after a read that failed; seam=none;
  // no_claim=a real volume, a damaged file and permissions (MemoryJournal stands in: loadError, failing saves, an empty journal while the folder is gone)
  @Test("A record owed while its file cannot be read stays owed when the state folder then goes away, and is written once it is back")
  func aRecordOwedOverAnUnreadableFileStaysOwedWhileItsFolderIsGone() {
    // Arrange: Homebrew quit while zoomed, so the real size of its window is on record. Then the file cannot be read and
    // the folder takes no write, and the user restores every window: the write fails, and so does the read after it.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.failSaves = true
    _ = engine.restoreAll(reason: .userRequest)
    let owedAfterTheRestore = engine.unwrittenRecordFailure() != nil

    // Act: the volume goes away and a check comes; then the volume is back, writable, and the next check comes.
    world.journal.folderGone = true
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let owedWhileTheFolderIsGone = engine.unwrittenRecordFailure() != nil
    world.journal.folderGone = false
    world.journal.failSaves = false
    let savesBeforeTheReturn = world.journal.saves
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the record stayed owed while the folder was gone, and was written once it was back.
    #expect(owedAfterTheRestore == true)
    #expect(owedWhileTheFolderIsGone == true)
    #expect(world.journal.saves == savesBeforeTheReturn + 1)
    #expect(world.journal.journal.entries.map(\.state) == [.record])
  }

  // Value: protects=a restore once the state folder is back puts back the window that the record the start could not read names, and writes the record without it;
  // fails_when=the take-over of that record leaves its wait on or its levels out, and the restore's write brings the window back on record, or its display stays;
  // why_new=the take-over tests keep saved sizes of apps that quit; none restores a window that is away, which is what such a record is for; seam=none;
  // no_claim=a real volume and the keeper's displays (MemoryJournal and FakeDisplays stand in)
  @Test("A restore once the state folder is back puts back the window that the record the start could not read names, and writes the record without it")
  func aRestoreOnceTheFolderIsBackPutsBackAWindowTheRecordTheStartCouldNotReadNames() {
    // Arrange: Homebrew is zoomed to 125% and its tool ends without a word, so the record on the volume names the window and
    // its level. A new tool starts as the volume goes away, and the volume is back before the user acts.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.journal.folderGone = false

    // Act: the user asks for every window back.
    let report = engine.restoreAll(reason: .userRequest)

    // Assert: the window is back where it was, and the file names no window and no level.
    #expect(report.restored == 1)
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(world.journal.journal.entries.isEmpty)
    #expect(world.journal.journal.levels.isEmpty)
  }

  // Value: protects=a zoom once the state folder is back moves aside a damaged record the start could not read, and is refused while the record cannot be moved;
  // fails_when=the zoom takes the path of the record in the way before it reads the record, or never moves aside a damaged record that the start did not see;
  // why_new=the damaged-record tests find the damage at the start; none finds it at a zoom, in a record that the start could not read for its gone folder; seam=none;
  // no_claim=a real volume and a damaged file (MemoryJournal stands in: loadError, a move aside that works or fails)
  @Test("A zoom once the state folder is back moves aside a damaged record the start could not read, and is refused while it cannot be moved")
  func aZoomOnceTheFolderIsBackDealsWithADamagedRecordTheStartCouldNotRead() {
    // Arrange: two tools start while their state folder is gone, and Homebrew runs beside each. The folder of each is back
    // with a damaged record in it. The record of the first can be moved aside, the record of the second cannot.
    let movable = World()
    let stuck = World()
    for world in [movable, stuck] {
      world.launch(homebrew, window: 11, frame: fixtureFrame)
      world.journal.folderGone = true
    }
    let first = movable.makeEngine()
    let second = stuck.makeEngine()
    for world in [movable, stuck] {
      world.journal.folderGone = false
      world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    }
    movable.journal.quarantinedTo = "/state/journal.unreadable-1.json"
    stuck.journal.quarantinedTo = nil

    // Act: each tool zooms Homebrew.
    let zoomedAtOnce = first.apply(.frontmost, .percent(125))
    let refused = second.apply(.frontmost, .percent(125))

    // Assert: the first tool moved the file aside once and zoomed, and its record names the window. The second one names the
    // file, moved no window and wrote nothing.
    #expect(World.outcome(zoomedAtOnce)?.appliedPercent == 125)
    #expect(movable.journal.quarantines == 1)
    #expect(movable.journal.journal.entries.map(\.windowNumber) == [11])
    #expect(
      World.failure(refused)?.what == "the damaged record of moved windows at /state/journal.json could not be moved aside, and nothing is written over it")
    #expect(World.failure(refused)?.leftChanged == "nothing; no window was moved")
    #expect(stuck.journal.saves == 0)
    #expect(stuck.windows.moves.isEmpty)
  }

  // Value: protects=a zoom refused while the state folder was gone, and made again once it is back, gives a relaunched window the real size that the record names;
  // fails_when=the refused zoom ends the wait for that record, or the zoom reads it after the window's size is looked at: it is zoomed from its shrunken size;
  // why_new=the take-over tests zoom an app with no record on the volume, once the folder is back; none zooms an app whose own record is unread, or tries twice; seam=none;
  // no_claim=a real volume and the moment it mounts (MemoryJournal.folderGone stands in)
  @Test("A zoom refused while the state folder was gone and made again once it is back gives a relaunched window the real size that the record names")
  func aZoomMadeAgainOnceTheFolderIsBackGivesARelaunchedWindowItsRealSize() {
    // Arrange: Homebrew quit while zoomed, so the real size of its window is on record. The tool starts as the volume goes
    // away, and Homebrew is launched again with one window of the zoomed size, which its user has put at (350, 200).
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    let zoomedSize = world.windows.frame(of: 11)?.size
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    world.journal.folderGone = true
    let engine = world.makeEngine()
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 350, y: 200, width: 720, height: 505))
    let movesBeforeTheZoom = world.windows.moves.count

    // Act: Homebrew is zoomed while the volume is gone, and again once it is back; then it is reset.
    let refused = engine.apply(.frontmost, .percent(125))
    let movesAfterTheRefusal = world.windows.moves.count
    world.journal.folderGone = false
    let zoomed = engine.apply(.frontmost, .percent(125))
    _ = engine.apply(.frontmost, .reset)

    // Assert: the first zoom moved no window. The second one gave the window its real size before it zoomed it, so the
    // reset puts that size back, and the record is spent.
    #expect(zoomedSize == CGSize(width: 720, height: 505))
    #expect(World.failure(refused)?.code == .unexpected)
    #expect(movesAfterTheRefusal == movesBeforeTheZoom)
    #expect(World.outcome(zoomed)?.appliedPercent == 125)
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 900, height: 632))
    #expect(world.journal.journal.entries.filter { $0.state == .record }.isEmpty)
  }

  // Value: protects=a zoom that starts while the record the start could not read is out of reach is refused, and the record on the volume stays as it was, also when its folder comes back meanwhile;
  // fails_when=the zoom goes on, lists the windows while the folder comes back, and its first write goes over the record of the run before;
  // why_new=the gone-folder tests zoom once the folder is back; none starts a zoom while the record is unread and lets the folder come back in the middle; seam=none;
  // no_claim=a real volume and the moment it mounts (FakeWindows.beforeListing stands in)
  @Test("A zoom that starts while the record the start could not read is out of reach is refused, and that record stays as it was")
  func aZoomIsRefusedWhileTheRecordTheStartCouldNotReadIsOutOfReach() {
    // Arrange: Homebrew quit while zoomed, so the real size of its window is on record. The tool starts as the volume goes
    // away, and Notes runs. The volume would be back as a zoom lists Notes' windows.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.launch(notes, window: 21, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.windows.beforeListing = {
      world.windows.beforeListing = nil
      world.journal.folderGone = false
    }
    let movesBefore = world.windows.moves.count
    let savesBefore = world.journal.saves

    // Act
    let refused = engine.apply(.frontmost, .percent(125))

    // Assert: the zoom is refused for the folder that is not there. No window moved, nothing was written, no display was
    // made for it, and the record on the volume names Homebrew's saved size.
    #expect(World.failure(refused)?.code == .unexpected)
    #expect(World.failure(refused)?.what == "unexpected failure: the journal could not be written: its folder is not there")
    #expect(World.failure(refused)?.leftChanged == "nothing; no window was moved")
    #expect(world.windows.moves.count == movesBefore)
    #expect(world.journal.saves == savesBefore)
    #expect(world.displays.created == [LevelKey(realDisplayID: 1, percent: 125)])
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
    #expect(world.journal.journal.entries.map(\.state) == [.record])
  }

  // Value: protects=an app without a window is not zoomed while the record the start could not read is out of reach: a window it opens later is not taken in, and the record stays;
  // fails_when=the zoom of an app without a window counts although no record can be written, and the window that it opens once the folder is back is written over the record;
  // why_new=every gone-folder zoom has a window to move; none zooms an app that shows none and opens one after the folder is back; seam=none;
  // no_claim=a real volume and the moment it mounts (MemoryJournal.folderGone stands in)
  @Test("An app without a window is not zoomed while the record the start could not read is out of reach, and a later window does not cost that record")
  func anAppWithoutAWindowIsNotZoomedWhileTheRecordIsOutOfReach() {
    // Arrange: Homebrew quit while zoomed, so the real size of its window is on record. The tool starts as the volume goes
    // away, and Notes runs and shows no window.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.apps.running = [notes]
    world.apps.front = notes

    // Act: Notes is zoomed. Then the volume is back, and Notes opens a window.
    let refused = engine.apply(.frontmost, .percent(125))
    world.journal.folderGone = false
    world.launch(notes, window: 21, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    _ = engine.handle(.windowsChanged(pid: 200))

    // Assert: the zoom was refused, the window stays where Notes opened it, and the record names Homebrew's saved size.
    #expect(World.failure(refused)?.code == .unexpected)
    #expect(world.windows.frame(of: 21) == CGRect(x: 300, y: 200, width: 800, height: 600))
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
    #expect(world.journal.journal.entries.map(\.state) == [.record])
  }

  // Value: protects=a zoom once the state folder is back gives back first the real frame of a window that the record the start could not read names as zoomed;
  // fails_when=the window that the earlier run left is taken for one that is zoomed, or for one at its real size: the shrunken size it has goes on record as the real one;
  // why_new=the gone-folder zooms meet saved sizes of apps that quit; none zooms an app whose window the run before left away; seam=none;
  // no_claim=a real volume, and where macOS puts a window whose display went (the test puts it on the screen with its shrunken size)
  @Test("A zoom once the state folder is back first gives back the real frame of a window that the record the start could not read names as zoomed")
  func aZoomOnceTheFolderIsBackGivesBackTheFrameOfAWindowTheEarlierRunLeft() {
    // Arrange: Homebrew is zoomed to 125% and its tool ends without a word. The display of the level goes with it, so the
    // window is on the screen with its shrunken size. A new tool starts as the volume goes away, and the volume is back.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    let zoomedSize = world.windows.frame(of: 11)?.size
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 100, y: 100, width: 720, height: 505)))
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.journal.folderGone = false

    // Act: Homebrew is zoomed, and reset.
    let zoomed = engine.apply(.frontmost, .percent(125))
    let realSizeOnRecord = world.journal.journal.entries.map(\.realFrame)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the real frame that the record named was given back before the zoom, so it is what is on record, and what
    // the reset gives back.
    #expect(zoomedSize == CGSize(width: 720, height: 505))
    #expect(World.outcome(zoomed)?.appliedPercent == 125)
    #expect(realSizeOnRecord == [CGRect(x: 220, y: 225, width: 900, height: 632)])
    #expect(world.windows.frame(of: 11) == CGRect(x: 220, y: 225, width: 900, height: 632))
    #expect(world.journal.journal.entries.isEmpty)
  }

  // Value: protects=a level that the record the start could not read names is not used by a zoom once the folder is back: its display went with the earlier run;
  // fails_when=the level is taken over with the record, and the zoom moves the window to where the display of the earlier run was;
  // why_new=no gone-folder test looks at which display a zoom after the late read uses; seam=none;
  // no_claim=the displays a keeper still holds (the agent lets go of them at its start; FakeDisplays stands in)
  @Test("A zoom once the state folder is back makes a display of its own, and does not use the one that the record the start could not read names")
  func aZoomOnceTheFolderIsBackDoesNotUseADisplayOfTheEarlierRun() {
    // Arrange: Homebrew is zoomed to 125% and its tool ends without a word. The display of the level, at x = 10000, goes
    // with it. A new tool starts as the volume goes away, and the volume is back. Notes runs.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 100, y: 100, width: 720, height: 505)))
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.journal.folderGone = false
    world.launch(notes, window: 21, frame: CGRect(x: 300, y: 200, width: 800, height: 600))

    // Act
    let zoomed = engine.apply(.frontmost, .percent(125))

    // Assert: a second display was made, Notes' window is on it, and the file names that display alone.
    #expect(World.outcome(zoomed)?.appliedPercent == 125)
    #expect(world.displays.created == [LevelKey(realDisplayID: 1, percent: 125), LevelKey(realDisplayID: 1, percent: 125)])
    #expect(world.windows.frame(of: 21) == CGRect(x: 20240, y: 2164, width: 640, height: 480))
    #expect(world.journal.journal.levels.map(\.virtualDisplayID) == [1002])
  }

  // Value: protects=the window of an app that the record the start could not read names as zoomed, and that ended and was launched again since, gets its real size at the next zoom;
  // fails_when=the entry of the process that ended is not turned into a saved size, also when another app has that process number by now, and the relaunched window is zoomed from its shrunken size;
  // why_new=the gone-folder tests have the app's end told to the earlier tool; none has the app end while no tool runs or while the record is unread; seam=none;
  // no_claim=a real volume and a real relaunch (the fakes stand in)
  @Test("A zoom once the state folder is back gives its real size to a window of an app that ended and was launched again since the record was written")
  func aZoomOnceTheFolderIsBackGivesItsRealSizeToAWindowOfAnAppThatEndedSince() {
    // Arrange: in two worlds, Homebrew is zoomed to 125% and its tool ends without a word; then Homebrew ends, and in the
    // second world Notes gets its process number. A new tool starts as the volume goes away. Homebrew is launched again
    // with one window of the size it saved, and the volume is back.
    let numberIsFree = World()
    let numberIsTaken = World()
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    let engines = [numberIsFree, numberIsTaken].map { world in
      world.launch(homebrew, window: 11, frame: fixtureFrame)
      _ = world.makeEngine().apply(.frontmost, .percent(125))
      world.windows.windowsByPID[100] = []
      world.apps.running = world === numberIsTaken ? [AppIdentity(pid: 100, bundleID: "com.example.notes", name: "Notes")] : []
      world.journal.folderGone = true
      let engine = world.makeEngine()
      world.launch(relaunched, window: 31, frame: CGRect(x: 350, y: 200, width: 720, height: 505))
      world.journal.folderGone = false
      return engine
    }

    // Act: Homebrew is zoomed, and reset.
    let zoomed = engines.map { $0.apply(.frontmost, .percent(125)) }
    for engine in engines { _ = engine.apply(.frontmost, .reset) }

    // Assert: the window got its real size before it was zoomed, and the record is spent.
    #expect(zoomed.map { World.outcome($0)?.appliedPercent } == [125, 125])
    #expect([numberIsFree, numberIsTaken].map { $0.windows.frame(of: 31)?.size } == [CGSize(width: 900, height: 632), CGSize(width: 900, height: 632)])
    #expect([numberIsFree, numberIsTaken].map { $0.journal.journal.entries.count } == [0, 0])
  }

  // Value: protects=a window in a state that a later version of the tool wrote stays in that state when the record that names it is read late, and a restore puts it back;
  // fails_when=the late read gives every window that is away this version's state, and the later version no longer finds what it wrote;
  // why_new=the later version's state is looked at in a record that the start reads; none reads it late; seam=none;
  // no_claim=what a later version means by its state ("parked" stands in), and a real volume
  @Test("A window in a state of a later version stays in it when the record the start could not read is read late, and a restore puts it back")
  func aStateOfALaterVersionSurvivesTheLateRead() {
    // Arrange: the record on the volume, which a later version wrote, says "parked" for Homebrew's window. The tool starts
    // as the volume goes away, and the volume is back.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 720, height: 505))
    world.journal.journal.entries = [
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: fixtureFrame, realDisplayID: 1,
        realDisplayUUID: "DISPLAY-1", relativeFrame: fixtureFrame, percent: 125, zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505),
        state: EntryState(rawValue: "parked"), stateSince: Date(timeIntervalSince1970: 0))
    ]
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.journal.folderGone = false

    // Act: an event comes, and then the user restores every window.
    _ = engine.handle(.appActivated(pid: 200))
    let afterTheEvent = engine.currentJournal.entries.map(\.state.rawValue)
    let report = engine.restoreAll(reason: .userRequest)

    // Assert
    #expect(afterTheEvent == ["parked"])
    #expect(report == RestoreReport(restored: 1, missing: []))
    #expect(world.windows.frame(of: 11) == CGRect(x: 220, y: 225, width: 900, height: 632))
  }

  // Value: protects=an app that ended before its window had left its real frame leaves nothing on record, and no window counts as away for it, when the record is read late;
  // fails_when=the entry of a process that ended stays although it has no size to give back: a window counts as away until somebody restores;
  // why_new=the ended apps of the late-read tests had been zoomed; none ended between the write ahead of its first move and that move; seam=none;
  // no_claim=a real volume and a tool that ends between a write and a move (the entry is written by hand)
  @Test("An app that ended before its window had left its real frame leaves nothing on record when the record is read late")
  func anEndedAppWhoseWindowNeverMovedLeavesNothingAtTheLateRead() {
    // Arrange: the record on the volume was written ahead of the first move of Homebrew's window, which never came: the
    // tool ended, and so did Homebrew. A new tool starts as the volume goes away, and the volume is back.
    let world = World()
    world.journal.journal.entries = [
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: fixtureFrame, realDisplayID: 1,
        realDisplayUUID: "DISPLAY-1", relativeFrame: fixtureFrame, percent: 100, zoomedFrame: nil, preStep: Placement(percent: 100, frame: fixtureFrame),
        state: .active, stateSince: Date(timeIntervalSince1970: 0))
    ]
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.journal.folderGone = false

    // Act
    _ = engine.handle(.appActivated(pid: 200))

    // Assert
    #expect(engine.currentJournal.entries.isEmpty)
    #expect(engine.snapshot.hasWindowsAway == false)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  // Value: protects=a remembered zoom that finds the state folder back waits for the windows of an app that the record the start could not read names, and gives them their real size;
  // fails_when=the record is read in the middle of the zoom, after the look for saved sizes, and is spent at once because the app shows no window yet;
  // why_new=the gone-folder tests zoom apps that show their windows; none applies the remembered zoom to one that is still opening them; seam=none;
  // no_claim=a real volume, and a login at which the tool and the app start together (the fakes stand in)
  @Test("A remembered zoom that finds the state folder back waits for the windows of an app whose saved size the start could not read")
  func aRememberedZoomOnceTheFolderIsBackWaitsForTheWindowsOfAnAppOnRecord() {
    // Arrange: Homebrew quit while zoomed, so the real size of its window is on record. The tool starts as the volume goes
    // away. Homebrew is running again and shows no window yet, and the volume is back.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    world.journal.folderGone = true
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    let engine = world.makeEngine()
    world.journal.folderGone = false

    // Act: the remembered zooms are applied. Then Homebrew opens its window, with the size it saved, and a check comes.
    _ = engine.reapplyRemembered()
    let onRecordWhileItShowsNoWindow = world.journal.journal.entries.map(\.state)
    world.launch(relaunched, window: 31, frame: CGRect(x: 350, y: 200, width: 720, height: 505))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let zoomedAtTheCheck = engine.snapshot.apps.map(\.appliedPercent)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the record waited, the window got its real size and was zoomed from it, and the reset gives that size back.
    #expect(onRecordWhileItShowsNoWindow == [.record])
    #expect(zoomedAtTheCheck == [125])
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 900, height: 632))
  }

  // Value: protects=a remembered zoom that was refused at the start is not tried again against what the record the start could not read says, once its folder is back;
  // fails_when=the retry reads the record in the middle of its zoom and moves a window back that the user has given another size since;
  // why_new=the retry's own test has a damaged record that is repaired; none has one that was out of reach; seam=none;
  // no_claim=a real volume and the moment it mounts (MemoryJournal.folderGone stands in)
  @Test("A remembered zoom refused at the start is not tried again, once the state folder is back, against a record that names a window the user resized")
  func anOwedZoomIsNotTriedAgainstARecordThatWasOutOfReach() {
    // Arrange: Homebrew is zoomed to 125% and its tool ends without a word; its window is on the screen, and the user has
    // made it larger. A new tool starts as the volume goes away, while the event tap is off.
    let resized = CGRect(x: 220, y: 225, width: 1000, height: 700)
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: resized))
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    let movesBefore = world.windows.moves.count

    // Act: the volume is back, the tap is on again, and the next check comes.
    world.journal.folderGone = false
    world.pointer.running = true
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the window keeps the size the user gave it, nothing is zoomed, and the window counts as away.
    #expect(world.windows.moves.count == movesBefore)
    #expect(world.windows.frame(of: 11) == resized)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(engine.snapshot.hasUnresolvedWindows == true)
  }

  // Value: protects=once the state folder is back, the next event shows that the record the start could not read names a window that is away, without moving it;
  // fails_when=the record is not read until somebody zooms or restores, or it is read and the window passes for zoomed and in place;
  // why_new=the gone-folder tests act by a zoom, a restore or a check that has a write to do; none looks at what an event alone makes known; seam=none;
  // no_claim=the menu bar's state (MultiScaleApp reads the snapshot)
  @Test("At the first event once the state folder is back, a window that the record the start could not read names is known to be away")
  func anEventOnceTheFolderIsBackMakesTheWindowsOnRecordKnown() {
    // Arrange: Homebrew is zoomed to 125% and its tool ends without a word; its window is on the screen with its shrunken
    // size. A new tool starts as the volume goes away, and the volume is back.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 100, y: 100, width: 720, height: 505)))
    world.journal.folderGone = true
    let engine = world.makeEngine()
    let awayWhileTheFolderIsGone = engine.snapshot.hasWindowsAway
    world.journal.folderGone = false

    // Act: the user brings another app to the front; later "Try again" is chosen.
    let notices = engine.handle(.appActivated(pid: 200))
    let awayOnceItIsBack = engine.snapshot.hasUnresolvedWindows
    let frameAfterTheEvent = world.windows.frame(of: 11)
    let report = engine.retryUnresolved()

    // Assert: the window is known to be away and was not moved by the event; the retry puts it back.
    #expect(awayWhileTheFolderIsGone == false)
    #expect(notices.isEmpty)
    #expect(awayOnceItIsBack == true)
    #expect(frameAfterTheEvent == CGRect(x: 100, y: 100, width: 720, height: 505))
    #expect(report == RestoreReport(restored: 1, missing: []))
    #expect(world.windows.frame(of: 11) == CGRect(x: 220, y: 225, width: 900, height: 632))
  }

  // Value: protects="Try again" once the state folder is back puts back a window that the record the start could not read names, also when nothing happened in between;
  // fails_when=the retry looks for windows before the record is read, and answers that nothing is left;
  // why_new=the gone-folder restore test asks for every window; none tries again as the first thing once the folder is back; seam=none;
  // no_claim=the notice and its button (MultiScaleApp)
  @Test("A second try as the first thing once the state folder is back puts back the window that the record the start could not read names")
  func aSecondTryOnceTheFolderIsBackReadsTheRecordFirst() {
    // Arrange: Homebrew is zoomed to 125% and its tool ends without a word. A new tool starts as the volume goes away, and
    // the volume is back.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.journal.folderGone = false

    // Act
    let report = engine.retryUnresolved()

    // Assert
    #expect(report == RestoreReport(restored: 1, missing: []))
    #expect(world.windows.frame(of: 11) == CGRect(x: 220, y: 225, width: 900, height: 632))
  }

  // Value: protects=remembered zooms are not applied beside a window that the record the start could not read names as away, when that record is read as they are about to be applied;
  // fails_when=the record is read there and the remembered zooms go on, so that a window the user may have resized is moved without being asked for;
  // why_new=the agent looks for such windows before it applies the remembered zooms, and finds none while the record is unread; seam=none;
  // no_claim=the agent's own look at its start (MultiScaleApp)
  @Test("Remembered zooms are not applied beside a window that the record names as away when the state folder is back only as they are about to be applied")
  func rememberedZoomsAreNotAppliedBesideAWindowTheLateRecordNames() {
    // Arrange: Homebrew is zoomed to 125% and its tool ends without a word; its window is on the screen, and the user has
    // made it larger. Notes has 125% remembered as well. A new tool starts as the volume goes away, and the volume is back.
    let resized = CGRect(x: 220, y: 225, width: 1000, height: 700)
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: resized))
    world.settings.settings.update("com.example.notes", name: "Notes") { $0.step = 125 }
    world.launch(notes, window: 21, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.journal.folderGone = false
    let movesBefore = world.windows.moves.count

    // Act
    let notices = engine.reapplyRemembered()

    // Assert: nothing is zoomed and nothing moved, and the window is known to be away.
    #expect(notices.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.moves.count == movesBefore)
    #expect(engine.snapshot.hasUnresolvedWindows == true)
  }

  // Value: protects=remembered zooms are not applied beside a window that the record the start could not read names as away, when that record is read as the displays or the session settle;
  // fails_when=the record is read at the beginning of that event, and the remembered zooms that follow in it move a window the user may have resized;
  // why_new=the start's remembered zooms have their own test; none has the folder come back between a change of displays or of the session and its end; seam=none;
  // no_claim=a real change of displays or session, and a disk that mounts with it
  @Test("Remembered zooms are not applied beside a window on record when the state folder is back only as the displays or the session settle")
  func rememberedZoomsAfterAChangeAreNotAppliedBesideAWindowTheLateRecordNames() {
    // Arrange: Homebrew is zoomed to 125% and its tool ends without a word; its window is on the screen, and the user has
    // made it larger. A new tool starts as the volume goes away. The displays begin to change, in a second world the
    // session pauses, and the volume is back.
    let resized = CGRect(x: 220, y: 225, width: 1000, height: 700)
    let changes: [(begins: SystemEvent, ends: SystemEvent)] = [(.displaysChanging, .displaysSettled), (.sessionWillPause, .sessionResumed)]
    let worlds = changes.map { _ in World() }
    let engines = zip(worlds, changes).map { world, change in
      world.launch(homebrew, window: 11, frame: fixtureFrame)
      _ = world.makeEngine().apply(.frontmost, .percent(125))
      world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: resized))
      world.journal.folderGone = true
      let engine = world.makeEngine()
      _ = engine.handle(change.begins)
      world.journal.folderGone = false
      return engine
    }
    let movesBefore = worlds.map { $0.windows.moves.count }

    // Act
    let notices = zip(engines, changes).map { engine, change in engine.handle(change.ends) }

    // Assert: nothing is zoomed and nothing moved, and the window is known to be away.
    #expect(notices == [[], []])
    #expect(engines.map { $0.snapshot.apps.count } == [0, 0])
    #expect(worlds.map { $0.windows.moves.count } == movesBefore)
    #expect(engines.map { $0.snapshot.hasUnresolvedWindows } == [true, true])
  }

  // Value: protects=remembered zooms are not applied when the record turns out to be damaged as they are about to be applied, and the user is told;
  // fails_when=the late read of a damaged record passes for a read of one that names nothing, and the zooms go on as if every window were known to be back;
  // why_new=the damaged record found late is looked at after an event and after a zoom by hand; none finds it as the remembered zooms are applied; seam=none;
  // no_claim=the notice itself (MultiScaleApp), and a real volume
  @Test("Remembered zooms are not applied when the record turns out to be damaged as they are about to be applied, and that is told")
  func rememberedZoomsAreNotAppliedAfterADamagedRecordFoundLate() {
    // Arrange: 125% is remembered for Notes. The tool starts while its state folder is gone, and the folder is back with a
    // damaged record in it, which can be moved aside.
    let world = World()
    world.launch(notes, window: 21, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.settings.settings.update("com.example.notes", name: "Notes") { $0.step = 125 }
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.journal.folderGone = false
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = "/state/journal.unreadable-1.json"

    // Act
    let notices = engine.reapplyRemembered()

    // Assert: the failure names the place the record was kept at, and nothing was zoomed or moved.
    let told = MSFailure(
      .partialRestore, what: "the record of moved windows could not be read; it was kept at /state/journal.unreadable-1.json",
      leftChanged: "windows that were zoomed are brought back onto the screen; one may still have its zoomed size, because the real sizes were in the record",
      fix: "resize a window that is too small by hand; if one is missing, look on your first desktop, and attach the kept file to an issue")
    #expect(notices == [.failure(told)])
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.moves.isEmpty)
  }

  // Value: protects=a damaged record that the start could not read, and that is moved aside once the folder is back, is told of at the next event, with the place it was kept at;
  // fails_when=the late read moves the only record of the windows aside and nobody hears of it, as a start would have told;
  // why_new=the damaged-record tests find the damage at the start, which tells of it, or look at what is written; seam=none;
  // no_claim=the notice itself (MultiScaleApp), and a real volume
  @Test("A damaged record that the start could not read is told of at the first event once the state folder is back, whoever read it")
  func aDamagedRecordFoundLateIsToldOfOnce() {
    // Arrange: two tools start while their state folder is gone. The folder of each is back with a damaged record in it,
    // which can be moved aside. In the first an event comes; in the second the user zooms Notes, and then an event comes.
    let byAnEvent = World()
    let byAZoom = World()
    for world in [byAnEvent, byAZoom] {
      world.launch(notes, window: 21, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
      world.journal.folderGone = true
    }
    let first = byAnEvent.makeEngine()
    let second = byAZoom.makeEngine()
    for world in [byAnEvent, byAZoom] {
      world.journal.folderGone = false
      world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
      world.journal.quarantinedTo = "/state/journal.unreadable-1.json"
    }

    // Act
    let toldByTheEvent = first.handle(.appActivated(pid: 200))
    let toldByTheNextEvent = first.handle(.appActivated(pid: 200))
    let zoomed = second.apply(.frontmost, .percent(125))
    let toldAfterTheZoom = second.handle(.appActivated(pid: 200))

    // Assert: each tool tells once that the record could not be read, and where it was kept.
    let told = MSFailure(
      .partialRestore, what: "the record of moved windows could not be read; it was kept at /state/journal.unreadable-1.json",
      leftChanged: "windows that were zoomed are brought back onto the screen; one may still have its zoomed size, because the real sizes were in the record",
      fix: "resize a window that is too small by hand; if one is missing, look on your first desktop, and attach the kept file to an issue")
    #expect(toldByTheEvent == [.failure(told)])
    #expect(toldByTheNextEvent.isEmpty)
    #expect(World.outcome(zoomed)?.appliedPercent == 125)
    #expect(toldAfterTheZoom == [.failure(told)])
    #expect([byAnEvent, byAZoom].map { $0.journal.quarantines } == [1, 1])
  }

  // Value: protects=a quit whose state folder comes back between the tries of its last write does not say that the record is written, and leaves the record the start could not read as it is;
  // fails_when=the last write takes the record over and writes it back, and the quit says that the file holds what it knows, with the windows it names still away;
  // why_new=the quit tests of a record the start could not read keep the folder gone; none brings it back between two tries; seam=none;
  // no_claim=what the agent and the keeper do with the answer (MultiScaleApp); a real volume (MemoryJournal.folderGone stands in)
  @Test("A quit whose state folder comes back between the tries of its last write does not say that the record is written, and leaves that record as it is")
  func aQuitWhoseFolderComesBackBetweenItsTriesLeavesTheRecordTheStartCouldNotRead() {
    // Arrange: Homebrew is zoomed to 125% and its tool ends without a word, so the record on the volume names the window. A
    // new tool starts as the volume goes away, and quits.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    let onFile = world.journal.journal
    world.journal.folderGone = true
    let engine = world.makeEngine()
    let report = engine.restoreAll(reason: .quit)

    // Act: the volume is back after the first try of the last write.
    let written = engine.writeJournalNow(tries: 3) { world.journal.folderGone = false }
    let displaysGo = engine.displaysGoAtQuit(after: report, recordWritten: written)

    // Assert: the quit does not say "written", keeps the displays, and the record is the one of the run before.
    #expect(written == false)
    #expect(displaysGo == false)
    #expect(world.journal.journal == onFile)
  }

  // Value: protects=a zoom after somebody repaired a damaged record first gives back the real frame of a window that the record names as zoomed;
  // fails_when=the repaired record is taken over with its window as zoomed, and the shrunken size the window has goes on record as the real one;
  // why_new=the repaired-record tests restore, or zoom another app than the one on record; seam=none;
  // no_claim=a real file and its repair (MemoryJournal.loadError stands in), and where macOS puts a window whose display went
  @Test("A zoom after somebody repaired the damaged record first gives back the real frame of a window that the record names as zoomed")
  func aZoomAfterTheRecordWasRepairedGivesBackTheFrameOfAWindowOnRecord() {
    // Arrange: Homebrew is zoomed to 125% and its tool ends without a word; its window is on the screen with its shrunken
    // size. A new tool finds the record unreadable and cannot move it aside; then somebody repairs it.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 100, y: 100, width: 720, height: 505)))
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()
    world.journal.loadError = nil

    // Act: Homebrew is zoomed, and reset.
    let zoomed = engine.apply(.frontmost, .percent(125))
    _ = engine.apply(.frontmost, .reset)

    // Assert
    #expect(World.outcome(zoomed)?.appliedPercent == 125)
    #expect(world.windows.frame(of: 11) == CGRect(x: 220, y: 225, width: 900, height: 632))
    #expect(world.journal.journal.entries.isEmpty)
  }

  // Value: protects=a zoom after somebody repaired a damaged record gives its real size to a window of an app on record that ended and was launched again since;
  // fails_when=the repaired record is taken over with the entry of the process that ended, and the relaunched window is zoomed from the shrunken size it saved;
  // why_new=the repaired-record tests have the app on record still running; seam=none;
  // no_claim=a real file and its repair (MemoryJournal.loadError stands in), and a real relaunch
  @Test("A zoom after somebody repaired the damaged record gives its real size to a window of an app that ended and was launched again since")
  func aZoomAfterTheRecordWasRepairedGivesItsRealSizeToAWindowOfAnAppThatEndedSince() {
    // Arrange: Homebrew is zoomed to 125% and its tool ends without a word; then Homebrew ends. A new tool finds the record
    // unreadable and cannot move it aside. Homebrew is launched again, and somebody repairs the record.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 350, y: 200, width: 720, height: 505))
    world.journal.loadError = nil

    // Act: Homebrew is zoomed, and reset.
    let zoomed = engine.apply(.frontmost, .percent(125))
    _ = engine.apply(.frontmost, .reset)

    // Assert
    #expect(World.outcome(zoomed)?.appliedPercent == 125)
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 900, height: 632))
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("A record that could not be written while its state folder was gone with its volume is written once the folder is back")
  func aRecordStaysOwedWhileItsFolderIsGone() {
    // Arrange: Homebrew at 125%, its window on record. Then the volume that holds the state folder goes away:
    // a read finds no file there, and a write fails. The record on the volume still names the window.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.folderGone = true

    // Act: the user restores every window. Then the volume comes back, and the periodic check comes.
    let report = engine.restoreAll(reason: .userRequest)
    let owedWhileItIsGone = engine.unwrittenRecordFailure() != nil
    let checkedWhileItIsGone = engine.snapshot.needsPeriodicCheck
    world.journal.folderGone = false
    _ = engine.handle(.tick)

    // Assert: "no file" in a folder that is not there says nothing of the record on the volume. The write stays
    // owed, and once the folder is back the file no longer names the window that is back: a later start does not
    // move it again.
    #expect(report.restored == 1)
    #expect(owedWhileItIsGone == true)
    #expect(checkedWhileItIsGone == true)
    #expect(world.journal.journal.entries.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  // Value: protects=a quit with its state folder gone says the record is unwritten, and writes it once the folder is back;
  // fails_when=the quit's write counts as done because a file that is not there reads as the empty record it just wrote;
  // why_new=the folder test restores and waits for a check, and a quit gets no check after its restore; seam=none;
  // no_claim=what the agent and the keeper do with that answer (MultiScaleApp); MemoryJournal stands in for the volume
  @Test("A quit while the state folder is gone with its volume says that the record is not written, and writes it once the folder is back")
  func aQuitKnowsThatItsRecordIsOwedWhileItsFolderIsGone() {
    // Arrange: Homebrew at 125%, its window on record. Then the volume that holds the state folder goes away, and
    // multi-scale quits: the window is put back, and a read finds no file in the folder that is not there.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.folderGone = true
    let report = engine.restoreAll(reason: .quit)
    let namedOnTheVolume = world.journal.journal.entries.map(\.windowNumber)
    var pauses = 0

    // Act: the quit tries its last write three times. Then the volume comes back, and the write is tried again.
    let writtenWhileItIsGone = engine.writeJournalNow(tries: 3) { pauses += 1 }
    let causeWhileItIsGone = engine.journalWriteFailure
    world.journal.folderGone = false
    let writtenOnceItIsBack = engine.writeJournalNow(tries: 3) { pauses += 1 }

    // Assert: "no file" in a folder that is not there says nothing of the record on the volume, which still names
    // the window that is back. The quit says so, after a pause between its tries. Once the folder is back, the
    // file no longer names the window: a later start does not move it again.
    #expect(report.restored == 1)
    #expect(namedOnTheVolume == [11])
    #expect(writtenWhileItIsGone == false)
    #expect(causeWhileItIsGone == "its folder is not there")
    #expect(pauses == 2)
    #expect(writtenOnceItIsBack == true)
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("A quit lets go of its displays while the state folder is gone with its volume, where no helper could finish the record")
  func aQuitLetsGoOfItsDisplaysWhileItsFolderIsGone() {
    // Arrange: Homebrew at 125%, its window on record. Then the volume that holds the state folder goes away, and
    // multi-scale quits: the window is put back, and the record cannot be written.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.folderGone = true
    let report = engine.restoreAll(reason: .quit)
    let written = engine.writeJournalNow(tries: 2) {}

    // Act
    let displaysGo = engine.displaysGoAtQuit(after: report, recordWritten: written)

    // Assert: the helper that tries a record again has its lock and its socket in the folder that is gone. Displays
    // that it kept for a try it cannot make would stay, out of reach, until the user logs out, and no zoom could start.
    #expect(written == false)
    #expect(displaysGo == true)
  }

  @Test("A quit keeps its displays while a damaged record that could not be moved aside is in its place, also when its folder is gone")
  func aQuitKeepsItsDisplaysBesideADamagedRecordWhoseFolderIsGone() {
    // Arrange: the record of moved windows cannot be read and could not be moved aside, so nobody knows which windows
    // it names. Then the volume that holds the state folder goes away, and multi-scale quits.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    let engine = world.makeEngine()
    world.journal.folderGone = true
    let report = engine.restoreAll(reason: .quit)
    let written = engine.writeJournalNow(tries: 2) {}

    // Act
    let displaysGo = engine.displaysGoAtQuit(after: report, recordWritten: written)

    // Assert: "every window on record is back" says nothing beside a record that cannot be read, so the displays stay,
    // as they do while its folder is there.
    #expect(written == false)
    #expect(displaysGo == false)
  }

  @Test("A quit whose record cannot be written keeps its displays while the state folder is there, for the helper that tries again")
  func aQuitKeepsItsDisplaysForTheHelperThatTriesItsRecordAgain() {
    // Arrange: Homebrew at 125%, its window on record. Then the disk takes no write, and multi-scale quits: the
    // window is put back, and the record still names it.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.failSaves = true
    let report = engine.restoreAll(reason: .quit)
    let written = engine.writeJournalNow(tries: 2) {}

    // Act
    let displaysGo = engine.displaysGoAtQuit(after: report, recordWritten: written)

    // Assert: a quit with displays left is the one whose helper runs and tries the record once more.
    #expect(written == false)
    #expect(displaysGo == false)
  }

  @Test("A quit that leaves a window away keeps its displays, also while the state folder is gone with its volume")
  func aQuitThatLeavesAWindowAwayKeepsItsDisplays() {
    // Arrange: Homebrew at 125%. Its app stops answering, the volume that holds the state folder goes away, and
    // multi-scale quits: the window is still on its level's display.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.silentPIDs = [100]
    world.journal.folderGone = true
    let report = engine.restoreAll(reason: .quit)
    let written = engine.writeJournalNow(tries: 2) {}

    // Act
    let displaysGo = engine.displaysGoAtQuit(after: report, recordWritten: written)

    // Assert: a display that goes takes the window on it along.
    #expect(report.restored == 0)
    #expect(report.missing.count == 1)
    #expect(displaysGo == false)
  }

  @Test("A quit keeps its displays when its restore or its record says that a window is still away")
  func aQuitGoesByItsRestoreAndByItsRecord() {
    // Arrange: Homebrew at 125%, its window on record as away. In the other world nothing was ever zoomed.
    let zoomed = World()
    zoomed.launch(homebrew, window: 11, frame: fixtureFrame)
    let engineWithAWindowAway = zoomed.makeEngine()
    _ = engineWithAWindowAway.apply(.frontmost, .percent(125))
    let engineWithNothingAway = World().makeEngine()
    let everyWindowBack = RestoreReport(restored: 1)
    let oneMissing = RestoreReport(missing: [RestoreReport.Missing(appName: "Homebrew", bundleID: "sh.brew.app", title: "")])

    // Act
    let goWhileTheRecordNamesOne = engineWithAWindowAway.displaysGoAtQuit(after: everyWindowBack, recordWritten: true)
    let goWhileTheRestoreNamesOne = engineWithNothingAway.displaysGoAtQuit(after: oneMissing, recordWritten: true)

    // Assert
    #expect(goWhileTheRecordNamesOne == false)
    #expect(goWhileTheRestoreNamesOne == false)
  }

  @Test("A quit with every window back and its record written lets go of its displays")
  func aQuitWithItsRecordWrittenLetsGoOfItsDisplays() {
    // Arrange: Homebrew at 125%, and multi-scale quits.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    let report = engine.restoreAll(reason: .quit)
    let written = engine.writeJournalNow(tries: 2) {}

    // Act
    let displaysGo = engine.displaysGoAtQuit(after: report, recordWritten: written)

    // Assert
    #expect(written == true)
    #expect(displaysGo == true)
  }

  // Value: protects=a quit lets go of its displays while the record of an app that quit while zoomed waits for its next launch;
  // fails_when=the quit counts that record as a window still away, keeps the displays, and the keeper starts a restore for nothing;
  // why_new=the quit tests leave an empty journal or a window away; none leaves a record that waits for an app; seam=none;
  // no_claim=what the agent and the keeper do with the answer (MultiScaleApp); MemoryJournal stands in for the file
  @Test("A quit lets go of its displays while the record of an app that quit while zoomed still waits for the app's next launch")
  func aQuitLetsGoOfItsDisplaysWhileARecordWaitsForAnApp() {
    // Arrange: Homebrew quits while it is zoomed to 125% and leaves its record. Then multi-scale quits.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let report = engine.restoreAll(reason: .quit)
    let written = engine.writeJournalNow(tries: 2) {}

    // Act
    let displaysGo = engine.displaysGoAtQuit(after: report, recordWritten: written)

    // Assert: a record waits for the next launch of its app, and no window is away: nothing holds the displays.
    #expect(engine.currentJournal.entries.map(\.state) == [.record])
    #expect(written == true)
    #expect(displaysGo == true)
  }

  @Test("A damaged record is not written over after its volume went away and came back: a folder that is gone does not pass for a repaired file")
  func aDamagedRecordSurvivesItsVolumesAbsence() {
    // Arrange: the record cannot be read at the start, and cannot be moved aside, so it stays in its place. Then the
    // volume that holds it goes away, and the user asks for every window back.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()
    world.journal.folderGone = true
    _ = engine.restoreAll(reason: .userRequest)
    let answerWhileItIsGone = engine.unreadableRecordFailure()?.code

    // Act: the volume is back with the damaged record on it, and three checks come.
    world.journal.folderGone = false
    for _ in 1...3 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }

    // Assert: the record is the only word on which windows are away. Nothing was written over it, and the restore
    // answered that it could not be read.
    #expect(answerWhileItIsGone == .partialRestore)
    #expect(world.journal.saves == 0)
    #expect(engine.unreadableRecordFailure()?.code == .partialRestore)
  }

  @Test("A damaged record is not written over when its volume comes back while the tool is looking for it")
  func aDamagedRecordSurvivesALookDuringWhichItsVolumeComesBack() {
    // Arrange: the record cannot be read at the start, and cannot be moved aside. The volume is gone, and comes back
    // when the tool has just found no file there, before it asks whether the folder is there.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()
    world.journal.folderGone = true
    world.journal.afterLoad = { world.journal.folderGone = false }

    // Act: every window is asked back.
    _ = engine.restoreAll(reason: .userRequest)
    world.journal.afterLoad = nil

    // Assert: no file was found on the folder above the volume, and that is not a repaired record.
    #expect(world.journal.saves == 0)
    #expect(engine.unreadableRecordFailure()?.code == .partialRestore)
  }

  @Test("A damaged record is not written over when its volume goes away while the tool is reading it again")
  func aDamagedRecordSurvivesAReadDuringWhichItsVolumeGoes() {
    // Arrange: the record cannot be read at the start, and cannot be moved aside. The volume goes away in the moment
    // in which a restore reads it once more.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()
    world.journal.beforeLoad = { world.journal.folderGone = true }
    _ = engine.restoreAll(reason: .userRequest)

    // Act: the volume is back, and a check comes.
    world.journal.beforeLoad = nil
    world.journal.folderGone = false
    _ = engine.handle(.tick)

    // Assert
    #expect(world.journal.saves == 0)
    #expect(engine.unreadableRecordFailure()?.code == .partialRestore)
  }

  @Test("A quit after a damaged record was moved aside or repaired owes nothing while the state folder is gone with its volume")
  func aQuitAfterADamagedRecordIsDealtWithOwesNothingWhileItsFolderIsGone() {
    // Arrange: one record was moved aside at the start, one later, at a restore, and one was repaired in its place
    // and read again. Nothing was zoomed. Then the volume goes away.
    let movedAtTheStart = World()
    movedAtTheStart.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    movedAtTheStart.journal.quarantinedTo = "/state/journal.unreadable-1.json"
    let first = movedAtTheStart.makeEngine()
    let movedLater = World()
    movedLater.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    movedLater.journal.quarantinedTo = nil
    let second = movedLater.makeEngine()
    movedLater.journal.quarantinedTo = "/state/journal.unreadable-2.json"
    movedLater.journal.failSaves = true
    _ = second.restoreAll(reason: .userRequest)
    let repaired = World()
    repaired.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    repaired.journal.quarantinedTo = nil
    let third = repaired.makeEngine()
    repaired.journal.loadError = nil
    let repairedIsStillInTheWay = third.unreadableRecordFailure() != nil
    for world in [movedAtTheStart, movedLater, repaired] { world.journal.folderGone = true }

    // Act
    let written = [first, second, third].map { engine in
      _ = engine.restoreAll(reason: .quit)
      return engine.writeJournalNow(tries: 1) {}
    }

    // Assert: in each case no file there names a window.
    #expect(repairedIsStillInTheWay == false)
    #expect(written == [true, true, true])
  }

  @Test("A quit with nothing moved ends as clean while the state folder is gone with its volume: the record there names no window")
  func aQuitWithNothingMovedOwesNothingWhileItsFolderIsGone() {
    // Arrange: nothing was zoomed since the start, and the record was read then. Then the volume goes away.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    world.journal.folderGone = true

    // Act
    let report = engine.restoreAll(reason: .quit)
    let written = engine.writeJournalNow(tries: 2) {}

    // Assert: what the tool read there last is what it would write, so nothing is owed, and the quit has nothing to
    // say about windows that the record does not name.
    #expect(report.total == 0)
    #expect(written == true)
    #expect(engine.unwrittenRecordFailure() == nil)
  }

  @Test("A quit while the state folder is gone with its volume owes nothing when the record that waits there is as the tool read it at its start")
  func aQuitOwesNothingWhileItsFolderIsGoneAndTheRecordIsAsItWasRead() {
    // Arrange: Homebrew quit while it was zoomed to 125%, and its record is on the volume. The tool starts again and
    // reads it. Then the volume goes away.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let engine = world.makeEngine()
    world.journal.folderGone = true

    // Act
    _ = engine.restoreAll(reason: .quit)
    let written = engine.writeJournalNow(tries: 2) {}

    // Assert: what the tool read there is what it would write, so the quit has nothing to say about the record.
    #expect(engine.currentJournal.entries.map(\.state) == [.record])
    #expect(written == true)
    #expect(engine.unwrittenRecordFailure() == nil)
  }

  @Test("A restore that changes nothing owes no record while the state folder is gone with its volume")
  func aRestoreThatChangedNothingOwesNothingWhileItsFolderIsGone() {
    // Arrange: Homebrew was zoomed to 125% and reset, which the record on the volume says. Then the volume goes away.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    _ = engine.apply(.frontmost, .reset)
    world.journal.folderGone = true

    // Act
    let report = engine.restoreAll(reason: .userRequest)

    // Assert: nothing to write, nothing to tell, and no check that tries again every two seconds.
    #expect(report.total == 0)
    #expect(engine.unwrittenRecordFailure() == nil)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A restore owes the record of a window that was zoomed while the state folder's volume went away")
  func aZoomDuringWhichItsFolderWentAwayLeavesARecordThatARestoreOwes() {
    // Arrange: Homebrew is zoomed to 125%. The volume goes away at the first move, when the record of the window
    // has just been written ahead of it.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    world.windows.beforeMove = { world.journal.folderGone = true }
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.beforeMove = nil

    // Act: the user asks for every window back. Then the volume is back, and the next check comes.
    let report = engine.restoreAll(reason: .userRequest)
    let owed = engine.unwrittenRecordFailure()?.code
    let namedOnTheVolumeBefore = world.journal.journal.entries.map(\.windowNumber)
    world.journal.folderGone = false
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the volume's record names the window that the restore brought back, so the write is owed. It comes with
    // the volume, and then names no window.
    #expect(report.restored == 1)
    #expect(namedOnTheVolumeBefore == [11])
    #expect(owed == .unexpected)
    #expect(world.journal.journal.entries.isEmpty)
    #expect(engine.unwrittenRecordFailure() == nil)
  }

  @Test("A quit after a zoom while the state folder's volume went away does not end as clean: the record there still names the window")
  func aQuitAfterAZoomDuringWhichItsFolderWentAwayIsNotClean() {
    // Arrange: as above, and Homebrew's window is back.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    world.windows.beforeMove = { world.journal.folderGone = true }
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.beforeMove = nil

    // Act
    let report = engine.restoreAll(reason: .quit)
    let written = engine.writeJournalNow(tries: 2) {}

    // Assert: what is on the volume is what was written ahead of the move, and not what the tool knew before it.
    #expect(report.restored == 1)
    #expect(written == false)
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
    #expect(engine.journalWriteFailure == "its folder is not there")
    #expect(engine.displaysGoAtQuit(after: report, recordWritten: written) == true)
  }

  @Test("The record of a window whose zoom fails while the state folder's volume goes away is owed: the record there names the window")
  func aWindowWhoseZoomFailsWhileItsFolderWentAwayLeavesARecordThatIsOwed() {
    // Arrange: Homebrew is at 125%. Notes is to be zoomed to 125% on that level, so the step only writes the window's
    // record ahead. The volume goes away then, and the stills cannot be made.
    struct Refused: Error {}
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.launch(notes, window: 21, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.presentation.coverError = Refused()
    world.presentation.beforeCover = { world.journal.folderGone = true }

    // Act
    _ = engine.apply(.pid(200), .percent(125))
    world.presentation.beforeCover = nil
    let namedOnTheVolume = world.journal.journal.entries.map(\.windowNumber).sorted()
    let namedByTheTool = engine.currentJournal.entries.map(\.windowNumber)

    // Assert: the record on the volume names the window of Notes too. What the tool knows does not, so a write is owed.
    #expect(namedOnTheVolume == [11, 21])
    #expect(namedByTheTool == [11])
    #expect(engine.unwrittenRecordFailure()?.code == .unexpected)
  }

  @Test("The record of a window that does not follow its app onto the level while the state folder's volume goes away is owed")
  func aWindowThatDoesNotFollowWhileItsFolderWentAwayLeavesARecordThatIsOwed() {
    // Arrange: Homebrew is at 125%, and opens a second window. The volume goes away when the window is about to be
    // moved to the level, when its record has just been written ahead. The window stays where it is.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    world.windows.beforeMove = {
      world.journal.folderGone = true
      world.windows.stuckWindows = [12]
    }

    // Act
    _ = engine.handle(.windowsChanged(pid: 100))
    world.windows.beforeMove = nil
    let namedOnTheVolume = world.journal.journal.entries.map(\.windowNumber).sorted()
    let namedByTheTool = engine.currentJournal.entries.map(\.windowNumber)

    // Assert: the record on the volume names the window too. What the tool knows does not, so a write is owed.
    #expect(namedOnTheVolume == [11, 12])
    #expect(namedByTheTool == [11])
    #expect(engine.unwrittenRecordFailure()?.code == .unexpected)
  }

  @Test("A write that the disk took and told as failed is not owed, also once the state folder is gone with its volume")
  func aWriteThatWentThroughIsNotOwedOnceItsFolderIsGone() {
    // Arrange: Homebrew is reset from 125%. The disk takes the record of the reset, and reports a failure. The file
    // says the same as the tool. Then the volume goes away.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.tellsTheNextSaveAsFailed = true
    _ = engine.apply(.frontmost, .reset)
    let owedAfterTheReset = engine.unwrittenRecordFailure()?.code
    world.journal.folderGone = true

    // Act
    let report = engine.restoreAll(reason: .userRequest)

    // Assert: the file says what the tool knows, so nothing is owed and nothing is tried again.
    #expect(owedAfterTheReset == nil)
    #expect(report.total == 0)
    #expect(engine.unwrittenRecordFailure() == nil)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A record stays owed when the volume goes away while the tool is reading it back")
  func aRecordStaysOwedWhenItsFolderGoesAwayDuringTheRead() {
    // Arrange: Homebrew at 125%, its window on record. The disk takes no write, and the volume goes away in the
    // moment in which the tool reads the record back after the write that failed.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.failSaves = true
    world.journal.beforeLoad = { world.journal.folderGone = true }

    // Act
    _ = engine.restoreAll(reason: .userRequest)

    // Assert: the empty read is not taken for what the volume holds, which names the window that is back.
    #expect(engine.unwrittenRecordFailure() != nil)
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
  }

  @Test("A record stays owed when the volume comes back while the tool is reading it back")
  func aRecordStaysOwedWhenItsFolderComesBackDuringTheRead() {
    // Arrange: Homebrew at 125%, its window on record. The volume is gone, and comes back in the moment in which the
    // tool has read that there is no file, before it asks whether the folder is there.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.folderGone = true
    world.journal.afterLoad = { world.journal.folderGone = false }

    // Act: every window is put back.
    let report = engine.restoreAll(reason: .userRequest)
    world.journal.afterLoad = nil

    // Assert: the record on the volume still names the window that is back.
    #expect(report.restored == 1)
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
    #expect(engine.unwrittenRecordFailure()?.code == .unexpected)
  }

  @Test("A quit is not held up by a disk that takes no write when the record on file already says what is known")
  func aQuitWithACurrentRecordNeedsNoWrite() {
    // Arrange: Homebrew quit while it was zoomed to 125%, a quarter of a second past the full second, and its
    // record was written. The file keeps that moment to the second. From now on the disk takes no write.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.clock.advance(0.25)
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    world.journal.failSaves = true

    // Act: multi-scale quits. Nothing is away, and the restore's write of the unchanged record fails.
    _ = engine.restoreAll(reason: .quit)
    let written = engine.writeJournalNow(tries: 2) {}

    // Assert: the file says the same already, so nothing is owed.
    #expect(written == true)
    #expect(world.journal.journal.entries.map(\.state) == [.record])
  }

  @Test("A quit with no window away is not held up by a disk that takes no write")
  func aQuitWithNothingAwayNeedsNoWrite() {
    // Arrange: nothing was ever zoomed, and the disk takes no write.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    world.journal.failSaves = true
    _ = engine.restoreAll(reason: .quit)

    // Act
    let written = engine.writeJournalNow(tries: 5) {}

    // Assert: the file says what the engine knows, which is nothing.
    #expect(written == true)
  }

  @Test("A zoom is refused while macOS does not hand the keys and the pointer to the tool, and no window moves")
  func aZoomNeedsTheKeysAndThePointer() {
    // Arrange: both permissions are granted, and the event tap is off.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.pointer.running = false
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .percent(125))

    // Assert: MS1003, with nothing on record and nothing moved.
    #expect(World.failure(reply)?.code == .grantRefusedForThisBuild)
    #expect(World.failure(reply)?.leftChanged == "nothing")
    #expect(world.windows.moves.isEmpty)
    #expect(world.journal.journal.entries.isEmpty)
    #expect(world.displays.created.isEmpty)
  }

  @Test("A reset still puts the window back while the keys and the pointer do not reach the tool")
  func aResetNeedsNoKeys() {
    // Arrange: Homebrew is zoomed to 125%, and then macOS switches the event tap off.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.pointer.running = false

    // Act
    let reply = engine.apply(.frontmost, .reset)

    // Assert
    #expect(World.outcome(reply)?.appliedPercent == 100)
    #expect(world.windows.frame(of: 11) == fixtureFrame)
  }

  @Test("A window that still refuses its smallest size is zoomed to the percentage that fits it with one display")
  func aRememberedSmallestSizeSavesADisplay() {
    // Arrange: a window of 1200 by 800 that will not be smaller than 1152 by 732. Asked for 150%, it got 148%,
    // the largest percentage at which 732 points of height fit the display. Then it was reset.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    let displaysBefore = world.displays.created.count

    // Act
    let reply = engine.apply(.frontmost, .percent(150))

    // Assert: 148% at once, without a display for 150% that the window would have refused again.
    #expect(World.outcome(reply)?.appliedPercent == 148)
    #expect(Array(world.displays.created.dropFirst(displaysBefore)) == [LevelKey(realDisplayID: 1, percent: 148)])
  }

  @Test("A window that can be smaller than it once could is zoomed to the step that was asked for at the first try")
  func aSmallestSizeThatIsOutOfDateDoesNotCapAZoom() {
    // Arrange: as above. Since the reset the app lets the window be as small as 400 by 300.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    world.windows.minimumSizes[11] = CGSize(width: 400, height: 300)

    // Act
    let reply = engine.apply(.frontmost, .percent(150))

    // Assert: 150%, not the 148% that the old size allowed.
    #expect(World.outcome(reply)?.appliedPercent == 150)
    #expect(World.outcome(reply)?.isFittedMaximum == false)
    #expect(world.journal.journal.entries.map(\.percent) == [150])
  }

  @Test("A window that fills its display is not capped by a size it once refused and no longer refuses")
  func aWindowThatFillsItsDisplayIsNotCappedFromMemory() {
    // Arrange: a window over the whole usable area, 1728 by 1084, that would not be shorter than 732 points:
    // 148% for 150%. Since the reset it can be as small as 400 by 300. At 148% a level asks it for exactly
    // 732 points of height, which it takes either way: only asked for less does it show that it can be smaller.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 0, y: 33, width: 1728, height: 1084))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    world.windows.minimumSizes[11] = CGSize(width: 400, height: 300)

    // Act
    let reply = engine.apply(.frontmost, .percent(150))

    // Assert
    #expect(World.outcome(reply)?.appliedPercent == 150)
    #expect(World.outcome(reply)?.isFittedMaximum == false)
  }

  @Test("A window whose smallest size has grown since still gets the largest zoom that fits it")
  func aSmallestSizeThatGrewStillGetsItsFit() {
    // Arrange: 148% for 150% as above, then a reset. Since then the window will not be shorter than 800 points,
    // which fit the display up to 135%.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 800)

    // Act
    let reply = engine.apply(.frontmost, .percent(150))

    // Assert: not refused because the remembered 148% no longer fits.
    #expect(World.outcome(reply)?.appliedPercent == 135)
    #expect(World.outcome(reply)?.isFittedMaximum == true)
  }

  // Value: protects=a zoom from an out-of-date size hint whose window will not go back fails honestly, with the window on record as away;
  // fails_when=the count of windows that did not go back is ignored after a hint that no longer held;
  // why_new=the hint tests above cover a window that goes back; seam=none;
  // no_claim=what a real window does with a move it refuses (FakeWindows.refuseOnce stands in; unit only)
  @Test("A zoom from an out-of-date size hint whose window will not go back fails, and the window stays on record as away")
  func aHintThatNoLongerHoldsAndAWindowThatWillNotGoBack() {
    // Arrange: a window of 1200 by 800 that would not be smaller than 1152 by 732: 148% for 150%, then a reset.
    // Since then it can be as small as 400 by 300, so the hint no longer holds. And it refuses its old place
    // twice: on the step's way back, and at the rollback after it.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    world.windows.minimumSizes[11] = CGSize(width: 400, height: 300)
    let oldPlace = CGRect(x: 100, y: 100, width: 1200, height: 800)
    world.windows.refuseOnce = [oldPlace, oldPlace]

    // Act
    let reply = engine.apply(.frontmost, .percent(150))

    // Assert: no zoom at 150% beside a display that could not be let go, and the window is owed its frame.
    #expect(World.failure(reply)?.code == .unexpected)
    #expect(World.failure(reply)?.restore?.missing.count == 1)
    #expect(world.journal.journal.entries.map(\.state) == [.unresolved])
  }

  // Value: protects=a window that closes during a step does not cap the zoom of the windows that are left at what its size once allowed;
  // fails_when=a size hint whose window gave no answer counts as confirmed; why_new=the hint tests above keep the window open;
  // seam=none; no_claim=the moment at which a real window closes (FakeWindows.beforeMove stands in; unit only)
  @Test("A window that closes during a zoom does not cap the other windows at the percentage its size once allowed")
  func aHintedWindowThatClosesDoesNotCapTheOthers() {
    // Arrange: two windows. The first would not be smaller than 1152 by 732, so the app got 148% for 150%. Then a
    // reset. At the next zoom the first window closes as it is asked to move.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 300, y: 200, width: 600, height: 400))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    let movesBefore = world.windows.moves.count
    world.windows.beforeMove = {
      if world.windows.moves.count == movesBefore { world.windows.windowsByPID[100]?.removeAll { $0.id == 11 } }
    }

    // Act
    let reply = engine.apply(.frontmost, .percent(150))

    // Assert: the window that is left is zoomed to the step that was asked for.
    #expect(World.outcome(reply)?.appliedPercent == 150)
    #expect(world.journal.journal.entries.map(\.windowNumber) == [12])
    #expect(world.journal.journal.entries.map(\.percent) == [150])
  }

  @Test("A window that closes right after it said how small it can be does not cap the other windows either")
  func aHintedWindowThatClosesAfterItsAnswerDoesNotCapTheOthers() {
    // Arrange: two windows. The first fills the display and would not be shorter than 732 points, so the app got
    // 148% for 150%. Then a reset. At the next zoom the first window is asked how small it can be, answers, and
    // closes before it is placed.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 0, y: 33, width: 1728, height: 1084))
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 300, y: 200, width: 600, height: 400))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    let movesBefore = world.windows.moves.count
    world.windows.beforeMove = {
      if world.windows.moves.count == movesBefore + 1 { world.windows.windowsByPID[100]?.removeAll { $0.id == 11 } }
    }

    // Act
    let reply = engine.apply(.frontmost, .percent(150))

    // Assert: the window that is left is zoomed to the step that was asked for.
    #expect(World.outcome(reply)?.appliedPercent == 150)
    #expect(world.journal.journal.entries.map(\.windowNumber) == [12])
  }

  @Test("A window that may be closing keeps the periodic check running until it is known to be closed, also when no app is zoomed")
  func aClosingEntryKeepsTheCheckRunning() {
    // Arrange: Homebrew was zoomed to 125%, and its window was not listed a moment ago: its entry waits to be
    // known as closed. The tool is started again: no app is zoomed, and that entry is all there is.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    _ = first.handle(.tick)
    let engine = world.makeEngine()

    // Act: is the check asked for while the entry waits? Then it runs, after the window's three seconds.
    let checkedWhileItWaits = engine.snapshot.needsPeriodicCheck
    world.clock.advance(3.5)
    _ = engine.handle(.tick)

    // Assert
    #expect(checkedWhileItWaits == true)
    #expect(engine.currentJournal.outstanding.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A zoomed window that was not listed for a moment still counts as away until it is known to be closed")
  func aWindowThatSeemsClosedStillCountsAsAway() {
    // Arrange: Homebrew's window is zoomed to 125% and is then not listed any more.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []

    // Act: the check that notes it, and the check after its three seconds.
    _ = engine.handle(.tick)
    let awayWhileItWaits = engine.currentJournal.outstanding.map(\.windowNumber)
    let watchedWhileItWaits = engine.snapshot.hasWindowsAway
    world.clock.advance(3.5)
    _ = engine.handle(.tick)

    // Assert
    #expect(awayWhileItWaits == [11])
    #expect(watchedWhileItWaits == true)
    #expect(engine.currentJournal.outstanding.isEmpty)
    #expect(engine.snapshot.hasWindowsAway == false)
  }

  @Test("A window whose record is in a state of a later version counts as away, and a restore puts it back")
  func anEntryInAnUnknownStateIsRestored() throws {
    // Arrange: the journal of an earlier run says "parked" for Homebrew's zoomed window. This build has no such state.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    let index = try #require(world.journal.journal.entries.firstIndex { $0.windowNumber == 11 })
    world.journal.journal.entries[index].state = EntryState(rawValue: "parked")
    let engine = world.makeEngine()

    // Act
    let awayBefore = engine.currentJournal.outstanding.map(\.windowNumber)
    let report = engine.restoreAll(reason: .afterCrash)

    // Assert
    #expect(awayBefore == [11])
    #expect(report == RestoreReport(restored: 1, missing: []))
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(engine.currentJournal.outstanding.isEmpty)
  }

  @Test("A zoom keeps the real frame of a window whose record is in a state of a later version")
  func aZoomPutsAnUnknownEntryBackFirst() throws {
    // Arrange: as above, and the record of the level is gone, so nobody can map the frame the window has now.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    let index = try #require(world.journal.journal.entries.firstIndex { $0.windowNumber == 11 })
    world.journal.journal.entries[index].state = EntryState(rawValue: "parked")
    world.journal.journal.levels = []
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .percent(150))

    // Assert: what the window resets to is its frame from before the first zoom, not a frame on a display that is gone.
    #expect(World.outcome(reply)?.appliedPercent == 150)
    #expect(world.journal.journal.entries.map(\.realFrame) == [fixtureFrame])
  }

  @Test("A record without a title does not take a window whose title names another record")
  func titlesAreMatchedBeforeRecordsWithoutOne() {
    // Arrange: two windows that were 720 by 505 on their levels, one at 125% and one at 150%. The first
    // record lost its title when the tool was started again; the second is called "Invoice". "Invoice" comes back first.
    func record(window: WindowID, title: String, real: CGRect, percent: Int) -> JournalEntry {
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: window, title: title, realFrame: real,
        realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: real, percent: percent,
        zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505), state: .record, stateSince: Date(timeIntervalSince1970: 0))
    }
    let records = [
      record(window: 11, title: "", real: CGRect(x: 100, y: 100, width: 900, height: 632), percent: 125),
      record(window: 12, title: "Invoice", real: CGRect(x: 300, y: 200, width: 1080, height: 758), percent: 150),
    ]
    let back = WindowInfo(id: 31, pid: 101, title: "Invoice", frame: CGRect(x: 50, y: 60, width: 720, height: 505))

    // Act
    let corrections = RestorePlanner.relaunchCorrections(records: records, windows: [back])

    // Assert: its own size and place, not those of the record that happened to come first.
    #expect(corrections.map(\.size) == [CGSize(width: 1080, height: 758)])
    #expect(corrections.map(\.origin) == [CGPoint(x: 300, y: 200)])
  }

  @Test("A record whose window took only a part of its size is tried again on that window, not on a look-alike that has that size by now")
  func aBoundRecordIsTriedOnItsOwnWindow() {
    // Arrange: two windows called "Untitled" came back. Window 32 got its real size, 800 by 562, and its record is
    // spent. Window 31 grew only to 800 by 562 of its 900 by 632: its record is bound to it, with that size. The app
    // lists window 32 first.
    let bound = JournalEntry(
      pid: 101, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 31, title: "Untitled",
      realFrame: CGRect(x: 100, y: 100, width: 900, height: 632), realDisplayID: 1, realDisplayUUID: "DISPLAY-1",
      relativeFrame: CGRect(x: 100, y: 100, width: 900, height: 632), percent: 125,
      zoomedFrame: CGRect(x: 10176, y: 2184, width: 800, height: 562), state: .record, stateSince: Date(timeIntervalSince1970: 0))
    let windows = [
      WindowInfo(id: 32, pid: 101, title: "Untitled", frame: CGRect(x: 300, y: 200, width: 800, height: 562)),
      WindowInfo(id: 31, pid: 101, title: "Untitled", frame: CGRect(x: 100, y: 100, width: 800, height: 562)),
    ]

    // Act: as it is, and after the user gave window 31 a size of their own.
    let corrections = RestorePlanner.relaunchCorrections(records: [bound], windows: windows)
    let resizedByHand = [windows[0], WindowInfo(id: 31, pid: 101, title: "Untitled", frame: CGRect(x: 100, y: 100, width: 760, height: 520))]
    let afterAResizeByHand = RestorePlanner.relaunchCorrections(records: [bound], windows: resizedByHand)

    // Assert: window 31 and no other; and nothing at all once the window has a size somebody chose.
    #expect(corrections.map(\.window.id) == [31])
    #expect(corrections.map(\.size) == [CGSize(width: 900, height: 632)])
    #expect(corrections.map(\.origin) == [nil])
    #expect(afterAResizeByHand.isEmpty)
  }

  @Test("A window the user resized is not taken by another record that happens to have that size")
  func aBoundWindowIsNotTakenByAnotherRecord() {
    // Arrange: window 31 owes its size and is bound to its record; the user then gave it 760 by 520. Another record
    // of the run before, for a window that is not back yet, was 760 by 520 on its level.
    func record(pid: Int32, window: WindowID, real: CGSize, known: CGSize) -> JournalEntry {
      JournalEntry(
        pid: pid, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: window, title: "Untitled",
        realFrame: CGRect(origin: CGPoint(x: 100, y: 100), size: real), realDisplayID: 1, realDisplayUUID: "DISPLAY-1",
        relativeFrame: CGRect(origin: CGPoint(x: 100, y: 100), size: real), percent: 125,
        zoomedFrame: CGRect(origin: CGPoint(x: 10176, y: 2184), size: known), state: .record, stateSince: Date(timeIntervalSince1970: 0))
    }
    let bound = record(pid: 101, window: 31, real: CGSize(width: 900, height: 632), known: CGSize(width: 800, height: 562))
    let notBackYet = record(pid: 100, window: 12, real: CGSize(width: 950, height: 650), known: CGSize(width: 760, height: 520))
    let resizedByHand = WindowInfo(id: 31, pid: 101, title: "Untitled", frame: CGRect(x: 100, y: 100, width: 760, height: 520))

    // Act
    let corrections = RestorePlanner.relaunchCorrections(records: [bound, notBackYet], windows: [resizedByHand])

    // Assert: the window keeps the size its user gave it.
    #expect(corrections.isEmpty)
  }

  @Test("A window that came back under another name gets its real size although its look-alike kept the name")
  func aLookAlikeUnderAnotherNameStillGetsItsSize() {
    // Arrange: two windows called "Untitled", both 720 by 505 on their level at 125%. One is back as "Untitled",
    // the other as "Invoice".
    func record(window: WindowID, real: CGRect) -> JournalEntry {
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: window, title: "Untitled", realFrame: real,
        realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: real, percent: 125,
        zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505), state: .record, stateSince: Date(timeIntervalSince1970: 0))
    }
    let records = [
      record(window: 11, real: CGRect(x: 100, y: 100, width: 900, height: 632)),
      record(window: 12, real: CGRect(x: 300, y: 200, width: 900, height: 632)),
    ]
    let windows = [
      WindowInfo(id: 31, pid: 101, title: "Untitled", frame: CGRect(x: 50, y: 60, width: 720, height: 505)),
      WindowInfo(id: 32, pid: 101, title: "Invoice", frame: CGRect(x: 80, y: 90, width: 720, height: 505)),
    ]

    // Act
    let corrections = RestorePlanner.relaunchCorrections(records: records, windows: windows)

    // Assert: both get the real size. Neither gets a place: nobody can say which of the two came back under which name.
    #expect(corrections.map(\.window.id) == [31, 32])
    #expect(corrections.map(\.size) == [CGSize(width: 900, height: 632), CGSize(width: 900, height: 632)])
    #expect(corrections.map(\.origin) == [nil, nil])
  }

  @Test("A window that matches look-alike records from two runs of its app gets the size of the run that ended last")
  func theRecordOfTheLastEndGivesTheSize() {
    // Arrange: Homebrew quit at 125% with a 900 by 632 window, 720 by 505 on its level. The process that came
    // after it was only lent that size, so the record stayed on file. That process was zoomed to 150% with the
    // window at 1080 by 757, which is 720 by 505 on its level as well, and quit a minute later.
    func record(pid: Int32, window: WindowID, real: CGSize, percent: Int, left: TimeInterval) -> JournalEntry {
      JournalEntry(
        pid: pid, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: window, title: "Main",
        realFrame: CGRect(origin: CGPoint(x: 220, y: 225), size: real), realDisplayID: 1, realDisplayUUID: "DISPLAY-1",
        relativeFrame: CGRect(origin: CGPoint(x: 220, y: 225), size: real), percent: percent,
        zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505), state: .record, stateSince: Date(timeIntervalSince1970: left))
    }
    let records = [
      record(pid: 100, window: 11, real: CGSize(width: 900, height: 632), percent: 125, left: 1_000),
      record(pid: 101, window: 31, real: CGSize(width: 1080, height: 757), percent: 150, left: 1_060),
    ]
    let back = WindowInfo(id: 41, pid: 102, title: "Main", frame: CGRect(x: 220, y: 225, width: 720, height: 505))

    // Act
    let corrections = RestorePlanner.relaunchCorrections(records: records, windows: [back])

    // Assert: the size the window had when the app quit last, not the one it had a run earlier. No place:
    // two records claim the one window.
    #expect(corrections.map(\.window.id) == [41])
    #expect(corrections.map(\.size) == [CGSize(width: 1080, height: 757)])
    #expect(corrections.map(\.origin) == [nil])
  }

  @Test("Look-alike windows of one run get their sizes in the order their app was zoomed, whatever came after that run")
  func theRecordsOfOneEndKeepTheirOrder() {
    // Arrange: Homebrew quit with two windows called "Main", both 720 by 505 on their levels: one from 900 by
    // 632 at 125%, one from 1080 by 757 at 150%. Both became records at the same moment.
    func record(window: WindowID, real: CGSize, percent: Int) -> JournalEntry {
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: window, title: "Main",
        realFrame: CGRect(origin: CGPoint(x: 220, y: 225), size: real), realDisplayID: 1, realDisplayUUID: "DISPLAY-1",
        relativeFrame: CGRect(origin: CGPoint(x: 220, y: 225), size: real), percent: percent,
        zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505), state: .record, stateSince: Date(timeIntervalSince1970: 1_000))
    }
    let records = [
      record(window: 11, real: CGSize(width: 900, height: 632), percent: 125),
      record(window: 12, real: CGSize(width: 1080, height: 757), percent: 150),
    ]
    let windows = [
      WindowInfo(id: 41, pid: 102, title: "Main", frame: CGRect(x: 50, y: 60, width: 720, height: 505)),
      WindowInfo(id: 42, pid: 102, title: "Main", frame: CGRect(x: 80, y: 90, width: 720, height: 505)),
    ]

    // Act
    let corrections = RestorePlanner.relaunchCorrections(records: records, windows: windows)

    // Assert: the first record with the first window, as before records were ordered by the end they are from.
    #expect(corrections.map(\.window.id) == [41, 42])
    #expect(corrections.map(\.size) == [CGSize(width: 900, height: 632), CGSize(width: 1080, height: 757)])
  }
}
