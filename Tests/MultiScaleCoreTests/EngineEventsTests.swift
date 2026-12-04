import CoreGraphics
import Foundation
import Testing

@testable import MultiScaleCore

private let fixtureFrame = CGRect(x: 220, y: 225, width: 900, height: 632)

@Suite("Windows that come and go")
struct EngineReconcileTests {
  @Test("A window the app opens after the zoom is taken in and moved to the app's level")
  func aLaterWindowIsAdopted() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.launch(homebrew, window: 12, title: "Settings", frame: CGRect(x: 300, y: 300, width: 600, height: 400))

    // Act
    _ = engine.handle(.windowsChanged(pid: 100))

    // Assert
    #expect(world.windows.frame(of: 12) == CGRect(x: 10240, y: 2244, width: 480, height: 320))
    #expect(world.journal.journal.entries.map(\.windowNumber).sorted() == [11, 12])
    #expect(world.journal.journal.entries.first { $0.windowNumber == 12 }?.realFrame == CGRect(x: 300, y: 300, width: 600, height: 400))
    #expect(engine.snapshot.levels.first?.windows == [11, 12])
  }

  @Test("A returning window's backup size is recovered before an already-zoomed app adopts it")
  func aReturningWindowsBackupSizeIsRecoveredBeforeAdoption() {
    // Arrange: Homebrew is already zoomed in this run. A restored backup alone still knows
    // that window 12 was 600 x 400 before it was zoomed; the window returns 480 x 320.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    let backup = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 12, title: "", realFrame: CGRect(x: 300, y: 300, width: 600, height: 400),
      realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: CGRect(x: 300, y: 267, width: 600, height: 400), percent: 125,
      zoomedFrame: CGRect(x: 300, y: 300, width: 480, height: 320), state: .record, stateSince: Date(timeIntervalSince1970: 1_800_000_000),
      realDisplayBounds: testDisplay.bounds)
    world.journal.replacementEvidence = Journal(entries: [backup])
    world.launch(homebrew, window: 12, title: "Settings", frame: CGRect(x: 300, y: 300, width: 480, height: 320))

    // Act: the window is noticed, then the next check adopts it once its size is corrected.
    _ = engine.handle(.windowsChanged(pid: 100))
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: adoption must not measure the shrunken size as the real one and shrink the window again.
    #expect(world.windows.frame(of: 12)?.size == CGSize(width: 480, height: 320))
    #expect(world.journal.journal.entries.first { $0.windowNumber == 12 }?.realFrame.size == CGSize(width: 600, height: 400))
  }

  @Test("A window too large for its app's zoom is tried once and then left where it is, not moved away and back at every check")
  func aWindowThatCannotFollowIsLeftAlone() {
    // Arrange: the app is at 125% and opens a panel that cannot shrink below 1500 x 900.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    let panel = CGRect(x: 100, y: 100, width: 1500, height: 900)
    world.launch(homebrew, window: 12, title: "Panel", frame: panel)
    world.windows.minimumSizes[12] = CGSize(width: 1500, height: 900)

    // Act: the panel is noticed, then three periodic checks pass.
    _ = engine.handle(.windowsChanged(pid: 100))
    _ = engine.handle(.tick)
    _ = engine.handle(.tick)
    _ = engine.handle(.tick)

    // Assert: one try, there and back, and the panel is where it was.
    #expect(world.windows.moves.filter { $0.window == 12 }.count == 2)
    #expect(world.windows.frame(of: 12) == panel)
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
  }

  @Test("A window that was too large for its app's zoom is taken along once it was made smaller")
  func aWindowThatWasTooLargeFollowsOnceItFits() {
    // Arrange: the panel was tried at 1500 x 900 and left alone.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.launch(homebrew, window: 12, title: "Panel", frame: CGRect(x: 100, y: 100, width: 1500, height: 900))
    world.windows.minimumSizes[12] = CGSize(width: 1500, height: 900)
    _ = engine.handle(.windowsChanged(pid: 100))

    // Act: the user makes it 800 x 600, and the next periodic check comes.
    world.windows.minimumSizes[12] = nil
    world.windows.windowsByPID[100] = world.windows.windowsByPID[100]?.map {
      $0.id == 12 ? WindowInfo(id: 12, pid: 100, title: "Panel", frame: CGRect(x: 100, y: 100, width: 800, height: 600)) : $0
    }
    _ = engine.handle(.tick)

    // Assert
    #expect(world.windows.frame(of: 12)?.size == CGSize(width: 640, height: 480))
    #expect(world.journal.journal.entries.first { $0.windowNumber == 12 }?.percent == 125)
    #expect(engine.snapshot.levels.first?.windows == [11, 12])
  }

  @Test("A window whose move failed is tried again ten seconds later, not at every check")
  func aWindowWhoseMoveFailedIsTriedAgainLater() {
    // Arrange: the app is at 125%; its new window takes the move and then does not answer, once.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.launch(homebrew, window: 12, title: "Settings", frame: CGRect(x: 300, y: 300, width: 600, height: 400))
    world.windows.movesThenFails = [12]

    // Act: noticed, then two periodic checks two seconds apart.
    _ = engine.handle(.windowsChanged(pid: 100))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let movesWhileWaiting = world.windows.moves.filter { $0.window == 12 }.count
    let entriesWhileWaiting = world.journal.journal.entries.map(\.windowNumber)
    // Ten seconds after the failed try the next check takes the window along.
    world.clock.advance(7)
    _ = engine.handle(.tick)

    // Assert: the failed move and the move back, nothing more until the pause is over.
    #expect(movesWhileWaiting == 2)
    #expect(entriesWhileWaiting == [11])
    #expect(world.windows.frame(of: 12) == CGRect(x: 10240, y: 2244, width: 480, height: 320))
    #expect(world.journal.journal.entries.map(\.windowNumber).sorted() == [11, 12])
  }

  @Test("A window the app opened on the level's display is recorded where it is, without being moved")
  func aWindowBornOnTheLevelIsOnlyRecorded() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    let movesBefore = world.windows.moves.count
    world.launch(homebrew, window: 12, title: "Panel", frame: CGRect(x: 10500, y: 2300, width: 400, height: 300))

    // Act
    _ = engine.handle(.windowsChanged(pid: 100))

    // Assert
    #expect(world.windows.moves.count == movesBefore)
    let entry = world.journal.journal.entries.first { $0.windowNumber == 12 }
    #expect(entry?.zoomedFrame == CGRect(x: 10500, y: 2300, width: 400, height: 300))
    #expect(entry?.realFrame == CGRect(x: 625, y: 371, width: 500, height: 375))
  }

  @Test("A closed window stays on record for three seconds, then its level's display is removed")
  func aClosedWindowIsDroppedAfterThreeSeconds() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []

    // Act
    _ = engine.handle(.tick)
    let stateRightAfterClosing = world.journal.journal.entries.first?.state
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let entriesAfterTwoSeconds = world.journal.journal.entries.count
    world.clock.advance(1.5)
    _ = engine.handle(.tick)

    // Assert
    #expect(stateRightAfterClosing == .closing)
    #expect(entriesAfterTwoSeconds == 1)
    #expect(world.journal.journal.entries.isEmpty)
    #expect(world.displays.removed == [1001])
    #expect(engine.snapshot.apps.first?.appliedPercent == 125)
  }

  @Test("A restore cannot report completeness while recovery evidence is unreadable")
  func aRestoreCannotReportCompletenessWhileRecoveryEvidenceIsUnreadable() {
    // Arrange: a zoomed window is away, and the side evidence that alone names
    // it cannot be decoded.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.unreadableDisplacedEvidenceNames = ["journal.displaced-damaged.json"]

    // Act
    let report = engine.restoreAll(reason: .userRequest)

    // Assert: whatever the count of restored windows, the report is not complete.
    #expect(report.unreadableEvidence == ["journal.displaced-damaged.json"])
    #expect(!report.isComplete)
  }

  @Test("A level whose display removal is refused stays on record, and a later pass removes it once removal answers")
  func aLevelWhoseDisplayRemovalIsRefusedStaysOnRecord() {
    // Arrange: a zoomed window closes and outlives its three seconds of grace.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    _ = engine.handle(.tick)
    world.clock.advance(4)
    world.displays.removalRefused.insert(1001)

    // Act: the pass that would remove the level finds the removal refused.
    _ = engine.handle(.tick)

    // Assert: nothing is forgotten — the record and the journal keep the level.
    #expect(world.displays.removed.isEmpty)
    #expect(world.journal.journal.levels.contains { $0.key.percent == 125 })

    // Act: the keeper answers again, and a later pass asks once more.
    world.displays.removalRefused.removeAll()
    _ = engine.handle(.tick)

    // Assert
    #expect(world.displays.removed == [1001])
    #expect(world.journal.journal.levels.isEmpty)
  }

  @Test("An app that quits while zoomed gets its window's real size and place back when it is launched again")
  func aRelaunchedAppIsCorrectedBeforeItIsZoomedAgain() {
    // Arrange: Homebrew is zoomed to 125% and quits; its window closes first.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    // It comes back with the shrunken size it saved.
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    let movesBefore = world.windows.moves.count

    // Act
    _ = engine.handle(.appLaunched(relaunched))
    let notices = engine.handle(.tick)

    // Assert
    // The first move after the launch, if there was one: an index would end the run where an expectation only fails.
    let firstMove = world.windows.moves.dropFirst(movesBefore).first
    #expect(firstMove?.window == 31)
    #expect(firstMove?.frame == fixtureFrame)
    #expect(world.windows.frame(of: 31) == CGRect(x: 20176, y: 2184, width: 720, height: 505))
    #expect(world.journal.journal.entries.map(\.realFrame) == [fixtureFrame])
    #expect(notices.count == 1)
  }

  @Test("A launched app waiting for its windows is watched for windows that open in the background")
  func aLaunchedAppWaitingForWindowsIsWatched() {
    // Arrange: Homebrew quit while zoomed and is launched again before its first window appears.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")

    // Act
    _ = engine.handle(.appLaunched(relaunched))

    // Assert: a second window opening before the correction is finished can invalidate the window listing.
    #expect(engine.snapshot.pidsNeedingWindowObservation == [101])
  }

  @Test("A window that answers its correction with a frame that is not a number keeps a record that can be written")
  func aCorrectionThatIsAnsweredWithNonsenseKeepsASoundRecord() {
    // Arrange: Homebrew quit at 125% and is back with the size it saved. Asked for its real size, the window
    // stays as it is and reports a frame that is not a number.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.answersNonsense = [31]

    // Act
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert: the record stays with the window, with the frame the window was listed with.
    let records = world.journal.journal.entries.filter { $0.state == .record }
    #expect(records.map(\.windowNumber) == [31])
    #expect(records.map(\.zoomedFrame) == [CGRect(x: 220, y: 225, width: 720, height: 505)])
  }

  @Test("A second copy of an app does not spend the records of the copy that quit while it was zoomed")
  func aCopyThatRanBesideDoesNotSpendTheRecords() {
    // Arrange: two copies of Homebrew run, two processes with one bundle id. The first is zoomed to 125% and quits.
    let world = World()
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appTerminated(pid: 100))

    // Act: the copy that still runs is zoomed. Then the app that quit is opened again, with the window size it saved.
    _ = engine.apply(.pid(150), .percent(110))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert: the window that came back was given its real frame before it was zoomed again.
    let back = world.journal.journal.entries.first { $0.windowNumber == 31 }
    #expect(back?.realFrame == fixtureFrame)
  }

  @Test("An unrelated process that reuses an ended app's process number does not erase which copy ran beside it")
  func pidReuseByAnotherAppDoesNotEraseCopyOwnership() {
    // Arrange: two copies of Homebrew run. The zoomed one quits, and an unrelated app reuses its
    // process number without ever being zoomed.
    let world = World()
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appTerminated(pid: 100))
    let reused = AppIdentity(pid: 100, bundleID: "com.example.notes", name: "Notes")
    world.apps.running = [copy, reused]
    _ = engine.handle(.appLaunched(reused))
    world.apps.running = [copy]
    _ = engine.handle(.appTerminated(pid: 100))

    // Act: the copy that already ran beside the zoomed process is zoomed.
    _ = engine.apply(.pid(150), .percent(110))

    // Assert: the first copy's record is still only lent, not spent by the long-running sibling.
    #expect(world.journal.journal.entries.contains { $0.state == .record && $0.windowNumber == 11 })
  }

  @Test("Copies launched after an observed end are not all made borrowers of a repaired record")
  func copiesLaunchedAfterAnObservedEndAreNotAllBorrowers() {
    // Arrange: the tool starts with a damaged record while the zoomed process still runs, sees that
    // process end with no copy beside it, and then two copies launch before the record is repaired.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let first = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    let second = AppIdentity(pid: 102, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(first, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.launch(second, window: 32, frame: CGRect(x: 300, y: 225, width: 720, height: 505))
    world.journal.loadError = nil
    _ = engine.restoreAll(reason: .userRequest)

    // Act: the first post-exit copy is zoomed.
    _ = engine.apply(.pid(101), .percent(110))

    // Assert: its correction spent the record; the same saved frame is not lent to the second copy too.
    #expect(world.journal.journal.entries.contains { $0.state == .record && $0.windowNumber == 11 } == false)
  }

  @Test("A record repaired during a remembered zoom is not spent before the relaunched app shows a window")
  func aRecordRepairedDuringReapplyWaitsForWindows() {
    // Arrange: Homebrew's old process is still active in the damaged record. Its new process runs
    // without windows yet, and the record is repaired between the start's first and second looks.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.apps.running = [AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")]
    world.windows.windowsByPID = [101: []]
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()
    world.journal.afterLoad = {
      world.journal.loadError = nil
      world.journal.afterLoad = nil
    }

    // Act: the first pass stops at the damaged record; the next one takes the repaired record over.
    _ = engine.reapplyRemembered()
    _ = engine.reapplyRemembered()

    world.launch(AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew"), window: 31, frame: CGRect(x: 10176, y: 2184, width: 720, height: 505))
    _ = engine.reapplyRemembered()

    // Assert: the window was put back at its real size before the remembered zoom measured it.
    let entry = world.journal.journal.entries.first { $0.pid == 101 && $0.windowNumber == 31 }
    #expect(entry?.realFrame.size.width == 900)
    #expect(entry?.realFrame.size.height == 632)
  }

  @Test("A silent relaunch does not spend a record on the evidence of a stale window list")
  func aSilentRelaunchDoesNotSpendARecordOnAStaleWindowList() {
    // Arrange: Homebrew quit at 125%. Its successor first answers with no windows;
    // a window then comes back without a change notice, and the app stops answering.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    world.windows.windowsByPID = [101: []]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    world.windows.windowsByPID[101] = [
      WindowInfo(id: 31, pid: 101, title: "Main", frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    ]
    world.windows.silentPIDs = [101]

    // Act: the wait ends while the app's fresh listing cannot be read.
    world.clock.advance(31)
    _ = engine.handle(.tick)

    // Assert: the empty listing from before the window came back is no evidence that the record is spent.
    #expect(world.journal.journal.entries.contains { $0.state == .record && $0.windowNumber == 11 })
  }

  @Test("A process that leaves a bound record still records which copies ran beside it")
  func aProcessLeavingABoundRecordRecordsWhoRanBesideIt() {
    // Arrange: a relaunched window refuses its real size, so its record is bound to its new
    // process. A second copy was already running when that process ends.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let copy = AppIdentity(pid: 102, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 12, title: "Second", frame: CGRect(x: 300, y: 225, width: 800, height: 600))
    _ = engine.handle(.appLaunched(copy))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Act: the copy has been running for longer than a successor would be when the process ends.
    world.clock.advance(11)
    world.windows.windowsByPID[101] = []
    world.apps.running.removeAll { $0.pid == 101 }
    _ = engine.handle(.appTerminated(pid: 101))

    // Assert: the copy is remembered as a borrower, not as the launch the record waits for.
    _ = engine.apply(.pid(102), .percent(110))
    #expect(world.journal.journal.entries.contains { $0.state == .record && $0.pid == 101 && $0.windowNumber == 31 })
  }

  @Test("An end that can leave no recoverable record is not kept in memory forever")
  func anEndThatCanLeaveNoRecoverableRecordIsNotKept() throws {
    // Arrange: the tool starts while the record's folder is away, so this run can never adopt the
    // journal. The process that was zoomed in the earlier run then ends without entries in memory.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.journal.folderGone = true
    let engine = world.makeEngine()
    world.windows.windowsByPID[100] = []
    world.apps.running = []

    // Act
    _ = engine.handle(.appTerminated(pid: 100))

    // Assert: nothing is retained for an end whose hidden records this run can never read.
    let ownership = try #require(Mirror(reflecting: engine).children.first { $0.label == "ranBeside" }?.value as? [ZoomEngine.EndedProcess: [Int32: Bool]])
    #expect(ownership.keys.contains { $0.pid == 100 } == false)
  }

  @Test("An app that is launched again with the process number it had before gets its window's real frame back")
  func aRelaunchWithTheSameProcessNumberIsCorrected() {
    // Arrange: Homebrew is zoomed to 125%, and quits. macOS gives its next process the number that the last one had.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    world.launch(homebrew, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.appLaunched(homebrew))
    world.clock.advance(2)

    // Act: the check after the launch, at which the remembered zoom comes back, and a reset.
    _ = engine.handle(.tick)
    let onItsLevel = world.windows.frame(of: 31)?.size
    _ = engine.apply(.frontmost, .reset)

    // Assert: the record was the window's, whatever number its process has. It was zoomed from its real size.
    #expect(onItsLevel == CGSize(width: 720, height: 505))
    #expect(world.windows.frame(of: 31) == fixtureFrame)
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("After the tool was started again, a record whose window refused its size and is minimized waits for that window, and no other gets its size")
  func aBoundRecordStaysBoundAfterTheToolWasStartedAgain() {
    // Arrange: Homebrew quit at 125% and is back with one window of the size it saved, which refuses its real size. The
    // tool is started again; that window is minimized by then, and Homebrew has opened another one of that very size.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.stuckWindows = [31]
    _ = first.handle(.appLaunched(relaunched))
    _ = first.handle(.tick)
    let second = world.makeEngine()
    world.windows.stuckWindows = []
    world.windows.windowsByPID[101] = [
      WindowInfo(id: 31, pid: 101, title: "Main", frame: CGRect(x: 220, y: 225, width: 720, height: 505), isMinimized: true),
      WindowInfo(id: 32, pid: 101, title: "Second", frame: CGRect(x: 400, y: 300, width: 720, height: 505)),
    ]

    // Act
    _ = second.reapplyRemembered()
    _ = second.apply(.pid(101), .reset)

    // Assert
    #expect(world.windows.frame(of: 32) == CGRect(x: 400, y: 300, width: 720, height: 505))
  }

  @Test("An app that starts its successor a moment before it is gone still gets its window's real frame back")
  func aSuccessorThatStartsBeforeTheEndIsNotACopy() {
    // Arrange: Homebrew is zoomed to 125%. It starts a new process of itself, which opens the window with
    // the size that was saved, and ends a second later.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    let successor = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(successor, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.appLaunched(successor))
    world.clock.advance(1)
    world.windows.windowsByPID[100] = []
    world.apps.running = [successor]
    _ = engine.handle(.appTerminated(pid: 100))

    // Act
    _ = engine.handle(.tick)

    // Assert: the window was given its real frame before it was zoomed again.
    #expect(world.journal.journal.entries.first { $0.windowNumber == 31 }?.realFrame == fixtureFrame)
  }

  @Test("A successor whose window was zoomed from the size that its app saved, before the app was gone, gets the real size when the app is gone")
  func aSuccessorTakenInBeforeTheEndGetsTheRealSize() {
    // Arrange: Homebrew is zoomed to 125%. It starts a new process of itself, which opens the window with the size
    // that was saved. A check comes, at which the remembered zoom is applied to it; then the old process ends.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    let successor = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(successor, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.appLaunched(successor))
    world.clock.advance(0.3)
    _ = engine.handle(.tick)
    let zoomedFromTheSavedSize = world.windows.frame(of: 31)?.size
    world.clock.advance(0.3)
    world.windows.windowsByPID[100] = []
    world.apps.running = [successor]

    // Act: the old process ends.
    _ = engine.handle(.appTerminated(pid: 100))
    let onItsLevel = world.windows.frame(of: 31)?.size
    let zoomed = engine.snapshot.apps.map(\.appliedPercent)
    _ = engine.apply(.pid(101), .reset)

    // Assert: 720 by 505 was what the app had saved, not its window's size. On the level it has the size of the
    // real one at 125%, and the reset gives the real frame back.
    #expect(zoomedFromTheSavedSize == CGSize(width: 576, height: 404))
    #expect(onItsLevel == CGSize(width: 720, height: 505))
    #expect(zoomed == [125])
    #expect(world.windows.frame(of: 31) == fixtureFrame)
  }

  @Test("A new window of a copy that was opened a minute before the other one quit is not given a size that the other one saved")
  func aCopyOpenedAMinuteEarlierIsACopy() {
    // Arrange: Homebrew is zoomed to 125%. A second copy of it is opened and zoomed to 125% as well, and a minute
    // later the first one quits: its window was 720 by 505 on its level.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(125))
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    _ = engine.handle(.appLaunched(copy))
    _ = engine.apply(.pid(150), .percent(125))
    world.clock.advance(60)
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appTerminated(pid: 100))

    // Act: the copy opens a window that happens to have that size and that title.
    world.launch(copy, window: 22, title: "Main", frame: CGRect(x: 400, y: 300, width: 720, height: 505))
    _ = engine.handle(.tick)

    // Assert: it follows its app's zoom from the size it has, and the record still waits for the app that quit.
    let followed = world.journal.journal.entries.first { $0.windowNumber == 22 }
    #expect(followed?.realFrame == CGRect(x: 400, y: 300, width: 720, height: 505))
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.windowNumber) == [11])
  }

  @Test("A copy whose launch and the other's end are handled back to back is still told by when they happened")
  func aCopyIsToldByWhenEventsHappenedNotWhenTheyAreHandled() {
    // Arrange: Homebrew is zoomed to 125%. A second copy of it is opened, and twenty seconds later the first
    // one quits — but the engine's queue was busy, and both events are handled only now, back to back.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(125))
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    _ = engine.apply(.pid(150), .percent(125))
    let launchedAt = world.clock.now
    world.clock.advance(20)
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appLaunched(copy), at: launchedAt)
    _ = engine.handle(.appTerminated(pid: 100), at: world.clock.now)

    // Act: the copy opens a window that happens to have the size the other one's window was left with.
    world.launch(copy, window: 22, title: "Main", frame: CGRect(x: 400, y: 300, width: 720, height: 505))
    _ = engine.handle(.tick)

    // Assert: the copy ran for twenty seconds at the end — it is no successor even handled late. Its window
    // is not given the saved size on loan: its entry keeps the frame it really has, and the record waits on.
    #expect(world.journal.journal.entries.first { $0.windowNumber == 22 }?.realFrame == CGRect(x: 400, y: 300, width: 720, height: 505))
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.windowNumber) == [11])
  }

  @Test("A copy whose launch the engine never heard of is taken for one that was there at the end")
  func aCopyWhoseLaunchWasNeverSeenCountsAsHavingBeenThere() {
    // Arrange: Homebrew is zoomed to 125%. A second copy of it is opened, but its launch event never reaches
    // the engine — the observer was restarted, or the event was dropped. Then the first one quits: its window
    // was 720 by 505 on its level.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(125))
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    world.clock.advance(4)
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appTerminated(pid: 100))

    // Act: the user zooms the copy — the windows it has are looked at, and none claims the other's record.
    _ = engine.apply(.pid(150), .percent(125))

    // Assert: the copy never heard of still ran beside the end — it may not spend the records: the record
    // of the window that quit is still there for the app that comes back.
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.windowNumber) == [11])
  }

  @Test("The copies of an app are told from the app that quit, not from an old record that carries its process number")
  func theAppThatEndedIsNotReadFromAnOldRecord() {
    // Arrange: Notes ran as process 100, quit while it was zoomed, and left a record. Later Homebrew gets that
    // process number and is zoomed to 125%. A second copy of Homebrew is opened and zoomed, and a minute later
    // the first one quits: its window was 720 by 505 on its level.
    let world = World()
    let oldNotes = AppIdentity(pid: 100, bundleID: "com.example.notes", name: "Notes")
    world.launch(oldNotes, window: 51, title: "Note", frame: CGRect(x: 100, y: 100, width: 600, height: 400))
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = engine.handle(.appLaunched(homebrew))
    _ = engine.apply(.pid(100), .percent(125))
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    _ = engine.handle(.appLaunched(copy))
    _ = engine.apply(.pid(150), .percent(125))
    world.clock.advance(60)
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appTerminated(pid: 100))

    // Act: the copy opens a window that happens to have that size and that title.
    world.launch(copy, window: 22, title: "Main", frame: CGRect(x: 400, y: 300, width: 720, height: 505))
    _ = engine.handle(.tick)

    // Assert: it follows its app's zoom from the size it has.
    #expect(world.journal.journal.entries.first { $0.windowNumber == 22 }?.realFrame == CGRect(x: 400, y: 300, width: 720, height: 505))
  }

  @Test("A window that a zoomed app opens while the keys and the pointer do not reach the tool stays on the real display")
  func aNewWindowIsNotTakenInWhileTheTapIsOff() {
    // Arrange: Homebrew is zoomed to 125%. Then the event tap goes off, and Homebrew opens a second window.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.pointer.running = false
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 300, y: 300, width: 800, height: 600))

    // Act: the check that would take the window in; then the tap is on again, and the check after the pause.
    _ = engine.handle(.tick)
    let whileTheTapIsOff = world.windows.frame(of: 12)
    world.pointer.running = true
    world.clock.advance(11)
    _ = engine.handle(.tick)

    // Assert: on a level it could have been seen and not clicked on. Once input follows, it is zoomed with its app.
    #expect(whileTheTapIsOff == CGRect(x: 300, y: 300, width: 800, height: 600))
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11, 12])
    #expect(world.journal.journal.entries.map(\.percent) == [125, 125])
  }

  @Test("A window that a zoomed app opens on its level while the keys and the pointer do not reach the tool comes onto the real display at once")
  func aWindowBornOnTheLevelComesBackWhileTheTapIsOff() {
    // Arrange: Homebrew is zoomed to 125%. Then the event tap goes off, and Homebrew opens a panel on the level's display.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.pointer.running = false
    world.launch(homebrew, window: 12, title: "Panel", frame: CGRect(x: 10500, y: 2300, width: 400, height: 300))

    // Act: the check that sees the panel; then the tap is on again, and the check after the pause.
    _ = engine.handle(.windowsChanged(pid: 100))
    let whileTheTapIsOff = world.windows.frame(of: 12)
    let onRecordWhileTheTapIsOff = world.journal.journal.entries.map(\.windowNumber)
    world.pointer.running = true
    world.clock.advance(11)
    _ = engine.handle(.tick)

    // Assert: on the level it could have been seen and not clicked on. It came to where its picture was, with the size
    // its picture had, and Homebrew stays zoomed. Once input follows, it is zoomed with its app.
    #expect(whileTheTapIsOff == CGRect(x: 625, y: 371, width: 500, height: 375))
    #expect(onRecordWhileTheTapIsOff == [11])
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11, 12])
    #expect(world.journal.journal.entries.map(\.percent) == [125, 125])
  }

  @Test("A copy that was opened a few seconds before the other one quit does not spend that one's records either")
  func aCopyOpenedAMomentEarlierSpendsNothing() {
    // Arrange: Homebrew is zoomed to 125%. A second copy of it is opened, and four seconds later the first quits.
    // A process that young may be the app coming back, so it is not ruled out as a copy.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(125))
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    _ = engine.handle(.appLaunched(copy))
    world.clock.advance(4)
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appTerminated(pid: 100))

    // Act: the copy is zoomed, its wait for a launch ends half a minute later, and it is reset and zoomed once more.
    _ = engine.handle(.tick)
    _ = engine.apply(.pid(150), .percent(110))
    world.clock.advance(31)
    _ = engine.handle(.tick)
    _ = engine.apply(.pid(150), .reset)
    _ = engine.apply(.pid(150), .percent(125))

    // Assert: none of its windows claimed the record, and the record is still there for the app that quit.
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.windowNumber) == [11])
  }

  @Test("A copy that was opened a few seconds before the other one quit, with a window of that very size, leaves the record for the app that quit")
  func aYoungCopyDoesNotTakeTheRecordAway() {
    // Arrange: Homebrew is zoomed to 125%. A second copy of it is opened and zoomed too, and four seconds later
    // the first one quits: its window was 720 by 505 on its level. A process that young may be the app coming
    // back, so a window of it with that size and title is given the real size.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(125))
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    _ = engine.handle(.appLaunched(copy))
    _ = engine.apply(.pid(150), .percent(125))
    world.clock.advance(4)
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appTerminated(pid: 100))
    world.launch(copy, window: 22, title: "Main", frame: CGRect(x: 400, y: 300, width: 720, height: 505))
    _ = engine.handle(.tick)
    _ = engine.handle(.tick)

    // Act: the app that quit is opened again, with the window size it saved.
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert: the copy's window got the real size on loan, and was taken in after that one try, with that size as its
    // real one. The record was still there for the app that quit.
    #expect(world.journal.journal.entries.first { $0.windowNumber == 22 }?.realFrame.size == CGSize(width: 900, height: 632))
    #expect(world.journal.journal.entries.contains { $0.windowNumber == 22 && $0.state == .active })
    #expect(world.journal.journal.entries.first { $0.windowNumber == 31 }?.realFrame == fixtureFrame)
  }

  @Test("A copy that was opened a few seconds before the other one quit, and whose window does not take that size, does not keep the record for itself")
  func aYoungCopyDoesNotBindTheRecord() {
    // Arrange: as above, and the copy's window of that size will not grow.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(125))
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    _ = engine.handle(.appLaunched(copy))
    _ = engine.apply(.pid(150), .percent(125))
    world.clock.advance(4)
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appTerminated(pid: 100))
    world.launch(copy, window: 22, title: "Main", frame: CGRect(x: 400, y: 300, width: 720, height: 505))
    world.windows.maximumSizes[22] = CGSize(width: 720, height: 505)

    // Act: the check that gives the window its one try, and the check after it. Then the app that quit is
    // opened again, with the window size it saved.
    _ = engine.handle(.tick)
    _ = engine.handle(.tick)
    let followsAfterItsOneTry = world.journal.journal.entries.first { $0.windowNumber == 22 }?.realFrame.size
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert: the copy's window follows its app's zoom from the size it has, and the app that quit gets its size back.
    #expect(followsAfterItsOneTry == CGSize(width: 720, height: 505))
    #expect(world.journal.journal.entries.first { $0.windowNumber == 31 }?.realFrame == fixtureFrame)
  }

  @Test("A lent size is tried once more when the borrower window refused only the first time")
  func aLentSizeIsTriedOnceMoreAfterATransientRefusal() {
    // Arrange: as in the young-copy loan case, but the copy's window refuses its first correction only.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(125))
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    _ = engine.handle(.appLaunched(copy))
    _ = engine.apply(.pid(150), .percent(125))
    world.clock.advance(4)
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appTerminated(pid: 100))
    world.launch(copy, window: 22, title: "Main", frame: CGRect(x: 400, y: 300, width: 720, height: 505))
    world.windows.refuseOnce = [CGRect(x: 220, y: 225, width: 900, height: 632)]

    // Act: the first correction is refused, and the next check sees the same borrower window.
    _ = engine.handle(.tick)
    #expect(world.windows.frame(of: 22)?.size == CGSize(width: 720, height: 505))
    _ = engine.handle(.tick)

    // Assert: the same borrower gets one bounded retry and takes its real size. The copy's
    // app is still zoomed, so the window is then shown shrunken again with that real size on record.
    #expect(world.journal.journal.entries.first { $0.windowNumber == 22 }?.realFrame.size == CGSize(width: 900, height: 632))
    #expect(world.windows.frame(of: 22)?.size == CGSize(width: 720, height: 505))
    #expect(world.journal.journal.entries.contains { $0.state == .record && $0.windowNumber == 11 })
  }

  @Test("A window that took one lent size is not grown again by a look-alike record")
  func aWindowTakesOnlyOneLentSize() {
    // Arrange: an older process leaves a record whose shrunken size is 900 by 632.
    // The next process's real window is 900 by 632, so at 125% it leaves a record
    // whose shrunken size is 720 by 505. A young copy's 720 by 505 window can take
    // the newer loan and then look exactly like the older record.
    let world = World()
    let older = AppIdentity(pid: 90, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(older, window: 5, title: "Main", frame: CGRect(x: 220, y: 225, width: 1125, height: 790))
    let engine = world.makeEngine()
    _ = engine.apply(.pid(90), .percent(125))
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = engine.handle(.appLaunched(homebrew))
    _ = engine.apply(.pid(100), .percent(125))
    world.clock.advance(11)
    world.windows.windowsByPID[90] = []
    world.apps.running = [homebrew]
    world.apps.front = homebrew
    _ = engine.handle(.appTerminated(pid: 90))

    // A second copy runs for only four seconds when the process of window 11 quits.
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    _ = engine.handle(.appLaunched(copy))
    _ = engine.apply(.pid(150), .percent(125))
    world.clock.advance(4)
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appTerminated(pid: 100))
    world.launch(copy, window: 22, title: "Main", frame: CGRect(x: 400, y: 300, width: 720, height: 505))

    // Act: the first loan grows the window to 900 by 632, which itself matches the older record.
    _ = engine.handle(.tick)
    _ = engine.handle(.tick)
    _ = engine.handle(.tick)

    // Assert: one window receives one loan, not a second growth to 1125 by 790.
    #expect(world.journal.journal.entries.first { $0.windowNumber == 22 }?.realFrame.size == CGSize(width: 900, height: 632))
    #expect(world.windows.frame(of: 22)?.size == CGSize(width: 720, height: 505))
    #expect(world.journal.journal.entries.contains { $0.state == .record && $0.windowNumber == 5 })
    #expect(world.journal.journal.entries.contains { $0.state == .record && $0.windowNumber == 11 })
  }

  @Test("A process that gets the number of a copy that has quit is a launch like any other, and gets the size the app saved")
  func aLoanEndsWithTheProcessThatTookIt() {
    // Arrange: Homebrew is zoomed to 125%. A second copy of it is opened and zoomed too, and four seconds later
    // the first one quits: its window was 720 by 505 on its level. The copy opens a window of that size, which
    // is given the real size once, on loan. Then the copy quits as well.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(125))
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    _ = engine.handle(.appLaunched(copy))
    _ = engine.apply(.pid(150), .percent(125))
    world.clock.advance(4)
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appTerminated(pid: 100))
    world.launch(copy, window: 22, title: "Main", frame: CGRect(x: 400, y: 300, width: 720, height: 505))
    _ = engine.handle(.tick)
    _ = engine.handle(.tick)
    world.windows.windowsByPID[150] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 150))

    // Act: a minute later the app is opened again. The new process has the number the copy had, and its
    // window has the size the first one saved.
    world.clock.advance(60)
    let relaunched = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 41, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert: the window has its real frame back, although a process of that number had its one try with the record.
    #expect(world.journal.journal.entries.first { $0.windowNumber == 41 }?.realFrame == fixtureFrame)
  }

  @Test("A window that comes back after its app's successor quit gets the size the successor left it with, not the one from the run before")
  func theSuccessorsRecordComesBeforeTheOneItWasLent() {
    // Arrange: Homebrew is zoomed to 125%: 900 by 632, which is 720 by 505 on its level. It starts a new process
    // of itself, which opens the window with the size that was saved and is lent the real size; the old process
    // ends a second later. The user resets the zoom, makes the window 1080 by 757 and zooms to 150%, which is
    // 720 by 505 on its level once more. A minute later that process quits too.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    let successor = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(successor, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.appLaunched(successor))
    world.clock.advance(1)
    world.windows.windowsByPID[100] = []
    world.apps.running = [successor]
    _ = engine.handle(.appTerminated(pid: 100))
    _ = engine.handle(.tick)
    let afterTheLoan = world.journal.journal.entries.first { $0.windowNumber == 31 }?.realFrame.size
    _ = engine.apply(.pid(101), .reset)
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: CGRect(x: 220, y: 225, width: 1080, height: 757)))
    _ = engine.apply(.pid(101), .percent(150))
    let onItsLevel = world.windows.frame(of: 31)?.size
    world.clock.advance(60)
    world.windows.windowsByPID[101] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 101))
    let recordsOnFile = world.journal.journal.entries.filter { $0.state == .record }.map(\.windowNumber)

    // Act: a minute later the app is opened again, with the window size it saved.
    world.clock.advance(60)
    let relaunched = AppIdentity(pid: 102, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 41, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert: the record that was lent is still on file beside the successor's own, and both name a 720 by 505
    // window called "Main". The window gets the size it had when the app quit last.
    #expect(afterTheLoan == CGSize(width: 900, height: 632))
    #expect(onItsLevel == CGSize(width: 720, height: 505))
    #expect(recordsOnFile == [11, 31])
    #expect(world.journal.journal.entries.first { $0.windowNumber == 41 }?.realFrame.size == CGSize(width: 1080, height: 757))
  }

  @Test("The copies of an app are known also when the app that quit was never seen to open")
  func theAppThatEndedIsFoundByItsZoomedWindow() {
    // Arrange: a copy of Homebrew runs when the tool starts. A second copy is opened, and the tool is not told
    // of it: it learns of the process when it is zoomed. Both are at 125%, and the second one quits: its
    // window was 720 by 505 on its level.
    let world = World()
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    let engine = world.makeEngine()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = engine.apply(.pid(150), .percent(125))
    _ = engine.apply(.pid(100), .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appTerminated(pid: 100))

    // Act: the copy that still runs opens a window that happens to have that size and that title.
    world.launch(copy, window: 22, title: "Main", frame: CGRect(x: 400, y: 300, width: 720, height: 505))
    _ = engine.handle(.tick)

    // Assert: it follows its app's zoom from the size it has, and the record still waits for the app that quit.
    let followed = world.journal.journal.entries.first { $0.windowNumber == 22 }
    #expect(followed?.realFrame == CGRect(x: 400, y: 300, width: 720, height: 505))
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.windowNumber) == [11])
  }

  @Test("A new window of a copy that kept running is not given a size that the other copy saved")
  func aCopyThatRanBesideIsNotCorrected() {
    // Arrange: two copies of Homebrew, both at 125%. The first quits: its window was 720 by 505 on its level.
    let world = World()
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 21, title: "Other", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.pid(150), .percent(125))
    _ = engine.apply(.pid(100), .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = [copy]
    world.apps.front = copy
    _ = engine.handle(.appTerminated(pid: 100))

    // Act: the copy that still runs opens a window that happens to have that size and that title.
    world.launch(copy, window: 22, title: "Main", frame: CGRect(x: 400, y: 300, width: 720, height: 505))
    _ = engine.handle(.tick)

    // Assert: it follows its app's zoom from the size it has, and the record still waits for the app that quit.
    let followed = world.journal.journal.entries.first { $0.windowNumber == 22 }
    #expect(followed?.realFrame == CGRect(x: 400, y: 300, width: 720, height: 505))
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.windowNumber) == [11])
  }

  @Test("A record that is bound to a window of one copy is not used for a window of another copy")
  func aBoundRecordIsItsCopysAlone() {
    // Arrange: Homebrew quit at 125% and is back. Its window has the size it saved, 720 by 505, and does not
    // grow yet, so its record stays with it.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.maximumSizes[31] = CGSize(width: 720, height: 505)
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Act: a second copy of the app is opened, with a window of that very size and title.
    let copy = AppIdentity(pid: 150, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(copy, window: 41, frame: CGRect(x: 500, y: 300, width: 720, height: 505))
    _ = engine.handle(.appLaunched(copy))
    _ = engine.handle(.tick)

    // Assert: the copy's window keeps its size, and the record is still the first window's.
    #expect(world.journal.journal.entries.first { $0.windowNumber == 41 }?.realFrame.size == CGSize(width: 720, height: 505))
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.windowNumber) == [31])
  }

  @Test("After the tool was started again, a relaunched app's window is found by its shrunken size alone and gets its real size back")
  func aRecordWithoutATitleMatchesBySize() {
    // Arrange: Homebrew quit at 125%. Then the tool was started again, so its record of the window has no title any more.
    let world = World()
    world.launch(homebrew, window: 11, title: "Formulae", frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let engine = world.makeEngine()
    let titlesAfterTheRestart = world.journal.journal.entries.isEmpty ? [] : (try? world.journal.load())?.entries.map(\.title)
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, title: "Formulae", frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    let movesBefore = world.windows.moves.count

    // Act
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert
    #expect(titlesAfterTheRestart == [""])
    #expect(world.windows.moves.dropFirst(movesBefore).first?.window == 31)
    #expect(world.windows.moves.dropFirst(movesBefore).first?.frame == fixtureFrame)
  }

  @Test("Two windows with the same title get their real size back and keep the places the app gave them")
  func lookAlikeWindowsOnlyGetTheirSizeBack() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, title: "Untitled", frame: CGRect(x: 100, y: 100, width: 900, height: 632))
    world.launch(homebrew, window: 12, title: "Untitled", frame: CGRect(x: 300, y: 200, width: 900, height: 632))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 41, title: "Untitled", frame: CGRect(x: 50, y: 60, width: 720, height: 505))
    world.launch(relaunched, window: 42, title: "Untitled", frame: CGRect(x: 400, y: 300, width: 720, height: 505))
    let movesBefore = world.windows.moves.count

    // Act
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert
    #expect(world.windows.moves.dropFirst(movesBefore).first?.frame == CGRect(x: 50, y: 60, width: 900, height: 632))
    #expect(world.windows.moves.dropFirst(movesBefore + 1).first?.frame == CGRect(x: 400, y: 300, width: 900, height: 632))
  }

  @Test("A zoomed window that enters native full screen is taken out of it, put back, and its zoom is turned off")
  func fullScreenTurnsZoomOff() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 10000, y: 2000, width: 1382, height: 897), isFullScreen: true))

    // Act
    let notices = engine.handle(.windowsChanged(pid: 100))

    // Assert
    #expect(notices == [.fullScreenTurnedZoomOff(homebrew)])
    #expect(world.windows.leftFullScreen == [11])
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("A zoomed window that does not come back from full screen stays in the journal as waiting to be restored")
  func aWindowStuckInFullScreenStaysInTheJournal() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 10000, y: 2000, width: 1382, height: 897), isFullScreen: true))
    world.windows.stuckWindows = [11]

    // Act
    _ = engine.handle(.windowsChanged(pid: 100))

    // Assert
    #expect(world.journal.journal.entries.map(\.state) == [.unresolved])
    #expect(world.journal.journal.entries.first?.realFrame == CGRect(x: 220, y: 225, width: 900, height: 632))
    #expect(engine.snapshot.hasUnresolvedWindows == true)
  }

  @Test("A window that does not come back from full screen is told as still away, not as \"zoom is off for this window\"")
  func aWindowStuckInFullScreenIsToldAsAway() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 10000, y: 2000, width: 1382, height: 897), isFullScreen: true))
    world.windows.stuckWindows = [11]

    // Act
    let notices = engine.handle(.windowsChanged(pid: 100))

    // Assert: the notice that names the window and offers "Try again".
    let stillAway = RestoreReport(restored: 0, missing: [RestoreReport.Missing(appName: "Homebrew", bundleID: "sh.brew.app", title: "Main")])
    #expect(notices == [.restored(stillAway, .userRequest)])
  }

  @Test("A new window of a zoomed app that moved and then could not be moved back stays in the journal with its real frame")
  func aNewWindowThatCannotBeUndoneStaysInTheJournal() {
    // Arrange: the app is at 125%. It opens a second window, which takes its
    // place on the level, stops answering, and then accepts no move at all.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.windows.movesThenFails = [12]
    world.windows.beforeMove = {
      if world.windows.movesThenFails.isEmpty { world.windows.stuckWindows = [12] }
    }

    // Act
    _ = engine.handle(.windowsChanged(pid: 100))

    // Assert
    let entry = world.journal.journal.entries.first { $0.windowNumber == 12 }
    #expect(entry?.state == .unresolved)
    #expect(entry?.realFrame == CGRect(x: 300, y: 200, width: 800, height: 600))
  }

  @Test("A window that cannot shrink to its app's new zoom keeps its older zoom and its place in the journal")
  func aWindowThatCannotFollowKeepsItsOlderZoom() {
    // Arrange: two windows at 125%. The second, which cannot get narrower than
    // 1200 points, is on another desktop while the app goes to 150%, and comes back.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 100, y: 100, width: 1500, height: 600))
    world.windows.minimumSizes[12] = CGSize(width: 1200, height: 100)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    let atOlderZoom = world.windows.windowsByPID[100]!.first { $0.id == 12 }!
    world.windows.windowsByPID[100]?.removeAll { $0.id == 12 }
    world.windows.elsewhere = [12]
    _ = engine.apply(.frontmost, .percent(150))
    world.windows.elsewhere = []
    world.windows.replace(atOlderZoom)

    // Act
    _ = engine.handle(.windowsChanged(pid: 100))

    // Assert
    let entry = world.journal.journal.entries.first { $0.windowNumber == 12 }
    #expect(entry?.percent == 125)
    #expect(entry?.realFrame == CGRect(x: 100, y: 100, width: 1500, height: 600))
    #expect(entry?.state == .active)
    #expect(world.windows.frame(of: 12) == atOlderZoom.frame)
    #expect(engine.snapshot.levels.map(\.key.percent).sorted() == [125, 150])
  }

  @Test("A window that was taken out of full screen is not zoomed again at the next check, only when its app is zoomed anew")
  func aWindowTakenOutOfFullScreenStaysUnzoomed() {
    // Arrange: the window went into full screen while zoomed, and was put back at its real frame.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 10000, y: 2000, width: 1382, height: 897), isFullScreen: true))
    _ = engine.handle(.windowsChanged(pid: 100))

    // Act
    _ = engine.handle(.tick)
    let afterTheCheck = world.windows.frame(of: 11)
    _ = engine.apply(.frontmost, .zoomIn)

    // Assert: the user was told that zoom is off for it; the next press of Command-plus takes it along again.
    #expect(afterTheCheck == fixtureFrame)
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
    #expect(world.journal.journal.entries.map(\.percent) == [150])
  }

  @Test("A window that is taken in but whose picture cannot be shown goes back to where it was")
  func aWindowWithoutAPictureIsNotLeftOnItsLevel() {
    // Arrange: Homebrew is zoomed while it has no window, so its next window needs a picture of its own.
    let world = World()
    world.apps.running = [homebrew]
    world.apps.front = homebrew
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.launch(homebrew, window: 12, frame: fixtureFrame)
    world.presentation.presentError = PresentationError.captureFailed("the test shows no picture")

    // Act
    _ = engine.handle(.windowsChanged(pid: 100))

    // Assert: a zoomed window nobody can see is worse than a window that is not zoomed.
    #expect(world.windows.frame(of: 12) == fixtureFrame)
    #expect(world.journal.journal.entries.isEmpty)
    #expect(world.displays.removed == [1001])
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
  }

  @Test("A window that a relaunched app brings back after its first one still gets its real size before it is zoomed")
  func aLateWindowOfARelaunchedAppIsCorrectedToo() {
    // Arrange: Homebrew quits with two windows at 125%, and comes back with the first one only.
    let world = World()
    world.launch(homebrew, window: 11, title: "Formulae", frame: CGRect(x: 100, y: 100, width: 900, height: 632))
    world.launch(homebrew, window: 12, title: "Casks", frame: CGRect(x: 300, y: 200, width: 600, height: 400))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 41, title: "Formulae", frame: CGRect(x: 100, y: 100, width: 720, height: 505))
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    let movesBefore = world.windows.moves.count

    // Act: the second window appears, with the shrunken size the app saved.
    world.launch(relaunched, window: 42, title: "Casks", frame: CGRect(x: 300, y: 200, width: 480, height: 320))
    _ = engine.handle(.tick)

    // Assert: its real size first, then the move to the level; no record is left.
    #expect(world.windows.moves.dropFirst(movesBefore).first?.window == 42)
    #expect(world.windows.moves.dropFirst(movesBefore).first?.frame == CGRect(x: 300, y: 200, width: 600, height: 400))
    #expect(world.journal.journal.entries.first { $0.windowNumber == 42 }?.realFrame == CGRect(x: 300, y: 200, width: 600, height: 400))
    #expect(world.journal.journal.entries.filter { $0.state == .record }.count == 0)
  }

  @Test("The record of a window that did not come back is dropped half a minute after its app was launched")
  func recordsOfWindowsThatStayAwayExpire() {
    // Arrange: Homebrew quits with two windows at 125% and comes back with one.
    let world = World()
    world.launch(homebrew, window: 11, title: "Formulae", frame: CGRect(x: 100, y: 100, width: 900, height: 632))
    world.launch(homebrew, window: 12, title: "Casks", frame: CGRect(x: 300, y: 200, width: 600, height: 400))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 41, title: "Formulae", frame: CGRect(x: 100, y: 100, width: 720, height: 505))
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    let recordsWhileWaiting = world.journal.journal.entries.filter { $0.state == .record }.map(\.title)

    // Act
    world.clock.advance(31)
    _ = engine.handle(.tick)

    // Assert
    #expect(recordsWhileWaiting == ["Casks"])
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.title) == [])
  }

  @Test("A relaunched app's window that does not take its real size keeps its record and is not zoomed from the shrunken size")
  func aWindowThatRefusesItsRealSizeIsNotZoomedYet() {
    // Arrange: Homebrew quit at 125% and is back with the shrunken size; for now its window cannot be resized.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.stuckWindows = [31]

    // Act
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    let recordsWhileRefused = world.journal.journal.entries.filter { $0.state == .record }.count
    let zoomedAppsWhileRefused = engine.snapshot.apps.count
    world.windows.stuckWindows = []
    _ = engine.handle(.tick)

    // Assert: once the window takes its real size, it is zoomed from that size.
    #expect(recordsWhileRefused == 1)
    #expect(zoomedAppsWhileRefused == 0)
    #expect(world.journal.journal.entries.map(\.realFrame) == [fixtureFrame])
    #expect(world.windows.frame(of: 31) == CGRect(x: 20176, y: 2184, width: 720, height: 505))
  }

  @Test("A new window of a zoomed app that accepts the move and stays where it is is not recorded as zoomed")
  func aWindowThatDoesNotMoveIsNotTakenIn() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.launch(homebrew, window: 12, title: "Settings", frame: CGRect(x: 300, y: 300, width: 600, height: 400))
    world.windows.stuckWindows = [12]

    // Act
    _ = engine.handle(.windowsChanged(pid: 100))

    // Assert: it never left the real display, so every later check must still see it as not zoomed.
    #expect(world.windows.frame(of: 12) == CGRect(x: 300, y: 300, width: 600, height: 400))
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
    #expect(engine.snapshot.levels.first?.windows == [11])
  }

  @Test("A window that was resized while it was zoomed gets the new size back when its app is quit and launched again")
  func aResizeWhileZoomedSurvivesARelaunch() {
    // Arrange: Homebrew is at 125%. The user drags an edge of its window: 800 by 560 on the level's display,
    // which is 1000 by 700 on screen. Then Homebrew quits, and comes back with the size it saved.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: CGRect(x: 10176, y: 2184, width: 800, height: 560)))
    _ = engine.handle(.tick)
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 800, height: 560))
    let movesBefore = world.windows.moves.count

    // Act
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert: first its size on screen, then the zoom from that size. It is not shrunk a second time.
    // Its top edge is where the picture's was: 225.54 on screen, which is 226 in whole points.
    #expect(world.windows.moves.dropFirst(movesBefore).first?.window == 31)
    #expect(world.windows.moves.dropFirst(movesBefore).first?.frame == CGRect(x: 220, y: 226, width: 1000, height: 700))
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 800, height: 560))
  }

  @Test("Windows that were renamed while they were zoomed are told apart by their new titles after a relaunch, and each gets its own place back")
  func aTitleThatChangedWhileZoomedStillTellsWindowsApart() {
    // Arrange: two documents of one size at 125%, both called "Untitled". Each is saved under a name, then the app quits.
    let world = World()
    world.launch(homebrew, window: 11, title: "Untitled", frame: CGRect(x: 100, y: 100, width: 900, height: 632))
    world.launch(homebrew, window: 12, title: "Untitled", frame: CGRect(x: 600, y: 300, width: 900, height: 632))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Letter", frame: world.windows.frame(of: 11)!))
    world.windows.replace(WindowInfo(id: 12, pid: 100, title: "Invoice", frame: world.windows.frame(of: 12)!))
    _ = engine.handle(.tick)
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 41, title: "Invoice", frame: CGRect(x: 50, y: 60, width: 720, height: 505))
    world.launch(relaunched, window: 42, title: "Letter", frame: CGRect(x: 400, y: 300, width: 720, height: 505))
    let movesBefore = world.windows.moves.count

    // Act
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert: the first move of each window is its correction.
    let moves = world.windows.moves.dropFirst(movesBefore)
    #expect(moves.first { $0.window == 41 }?.frame == CGRect(x: 600, y: 300, width: 900, height: 632))
    #expect(moves.first { $0.window == 42 }?.frame == CGRect(x: 100, y: 100, width: 900, height: 632))
  }

  @Test("A relaunched app's window that comes back under another title is still found by its shrunken size and gets its real frame back")
  func aWindowUnderAnotherTitleIsFoundByItsSize() {
    // Arrange: a browser quit at 125% while its window was called after a page. It comes back with a window of
    // the size it saved, called "Start Page".
    let world = World()
    world.launch(homebrew, window: 11, title: "Apple", frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, title: "Start Page", frame: CGRect(x: 50, y: 60, width: 720, height: 505))
    let movesBefore = world.windows.moves.count

    // Act
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert: without the correction it would be zoomed from 720 by 505 and shrink at every relaunch.
    #expect(world.windows.moves.dropFirst(movesBefore).first?.window == 31)
    #expect(world.windows.moves.dropFirst(movesBefore).first?.frame == fixtureFrame)
  }

  @Test("A window that comes back under its own title gets its own place, also while another window of that size is not back yet")
  func aTitledWindowIsNotGivenAnotherWindowsPlace() {
    // Arrange: "Letter" and "Invoice", the same size, at 125%. The app quits and brings "Invoice" back first.
    let world = World()
    world.launch(homebrew, window: 11, title: "Letter", frame: CGRect(x: 100, y: 100, width: 900, height: 632))
    world.launch(homebrew, window: 12, title: "Invoice", frame: CGRect(x: 600, y: 300, width: 900, height: 632))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 41, title: "Invoice", frame: CGRect(x: 50, y: 60, width: 720, height: 505))
    let movesBefore = world.windows.moves.count

    // Act
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert: the record of "Letter", which found no window of its title, did not take this one.
    #expect(world.windows.moves.dropFirst(movesBefore).first?.window == 41)
    #expect(world.windows.moves.dropFirst(movesBefore).first?.frame == CGRect(x: 600, y: 300, width: 900, height: 632))
  }

  @Test("A level that was made for a window that could not be put on record is removed again")
  func aLevelMadeForAWindowThatIsNotTakenInGoesAgain() {
    // Arrange: Homebrew is zoomed while it has no window. Its next window needs a level of its own,
    // and the journal cannot be written at that moment.
    let world = World()
    world.apps.running = [homebrew]
    world.apps.front = homebrew
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.launch(homebrew, window: 12, frame: fixtureFrame)
    world.journal.failNextSaves = 1

    // Act
    _ = engine.handle(.windowsChanged(pid: 100))

    // Assert: the window did not move, and no empty display is held for it.
    #expect(world.windows.frame(of: 12) == fixtureFrame)
    #expect(engine.snapshot.levels.isEmpty)
    #expect(world.displays.removed == [1001])
  }

  @Test("A new window of a zoomed app that does not move in from the edge of its level is not taken in")
  func aNewWindowThatRefusesTheShiftIsNotTakenIn() {
    // Arrange: Homebrew at 110%. Its new window cannot get narrower than 500 points, so on the level it sticks
    // out and is shifted. It takes that shift without moving; the move back finds it willing again.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(110))
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 1200, y: 100, width: 500, height: 600))
    world.windows.minimumSizes[12] = CGSize(width: 500, height: 100)
    let movesBefore = world.windows.moves.count
    world.windows.beforeMove = {
      if world.windows.moves.count == movesBefore + 1 { world.windows.stuckWindows = [12] }
      if world.windows.moves.count == movesBefore + 2 { world.windows.stuckWindows = [] }
    }

    // Act
    _ = engine.handle(.windowsChanged(pid: 100))

    // Assert: it is back where it was and not on record as zoomed. Three moves were made of it: onto the level,
    // the shift it did not follow, and the way back. Without them the two lines below would also hold for a window
    // that nobody ever tried to take in.
    let moves = world.windows.moves.dropFirst(movesBefore)
    #expect(moves.map(\.window) == [12, 12, 12])
    #expect(moves.last?.frame == CGRect(x: 1200, y: 100, width: 500, height: 600))
    #expect(world.windows.frame(of: 12) == CGRect(x: 1200, y: 100, width: 500, height: 600))
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
  }

  @Test("A relaunched window that still refuses its real size when the wait ends keeps its record, and gets the size before the next zoom")
  func aSizeStillOwedAtTheEndOfTheWaitKeepsItsRecord() {
    // Arrange: Homebrew quit at 125% and is back with the shrunken size. Its window cannot be resized for longer
    // than the tool waits for a launch.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Act: the wait of 30 seconds ends, and later the window can be resized again and the user zooms the app.
    world.clock.advance(31)
    _ = engine.handle(.tick)
    let recordsAfterTheWait = world.journal.journal.entries.filter { $0.state == .record }.count
    world.windows.stuckWindows = []
    let zoomed = engine.apply(.pid(101), .percent(125))

    // Assert: zoomed, and from its real size, not from the shrunken one.
    #expect(recordsAfterTheWait == 1)
    #expect(World.outcome(zoomed)?.appliedPercent == 125)
    #expect(world.journal.journal.entries.map(\.state) == [.active])
    #expect(world.journal.journal.entries.map(\.realFrame) == [fixtureFrame])
  }

  @Test("A window that comes back shrunken while its app is zoomed again is not taken in before it has its real size")
  func aLateWindowGetsItsRealSizeBeforeItFollows() {
    // Arrange: Homebrew quit at 125% with two windows. It is back with the first one, which is zoomed again.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    // The second window comes back later with its shrunken size, and cannot be made larger for now.
    world.launch(relaunched, window: 32, title: "Second", frame: CGRect(x: 300, y: 300, width: 640, height: 480))
    world.windows.maximumSizes[32] = CGSize(width: 640, height: 480)

    // Act: a check while the size is owed, then the window can be resized and two more checks follow.
    _ = engine.handle(.tick)
    let takenInWhileOwed = world.journal.journal.entries.contains { $0.windowNumber == 32 && $0.state != .record }
    world.windows.maximumSizes[32] = nil
    _ = engine.handle(.tick)
    _ = engine.handle(.tick)

    // Assert: it follows the zoom from its real size, not from the size the app saved.
    #expect(takenInWhileOwed == false)
    let second = world.journal.journal.entries.first { $0.windowNumber == 32 && $0.state != .record }
    #expect(second?.state == .active)
    #expect(second?.realFrame.size == CGSize(width: 800, height: 600))
    #expect(world.journal.journal.entries.filter { $0.state == .record }.isEmpty)
  }

  @Test("A window that opens between the two looks of one check is not taken in with the size its app saved")
  func aWindowThatOpensBetweenTwoLooksGetsItsSizeFirst() {
    // Arrange: Homebrew quit at 125% with two windows. It is back with the first one, which is zoomed again.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    // One check lists the app twice: once to give sizes back, once to take windows in. The second window opens
    // after the first of the two, with its shrunken size.
    var looks = 0
    world.windows.beforeListing = {
      looks += 1
      if looks == 2 { world.launch(relaunched, window: 32, title: "Second", frame: CGRect(x: 300, y: 300, width: 640, height: 480)) }
    }

    // Act: that check, and the two after it.
    _ = engine.handle(.tick)
    let takenInAtOnce = world.journal.journal.entries.contains { $0.windowNumber == 32 && $0.state != .record }
    world.windows.beforeListing = nil
    _ = engine.handle(.tick)
    _ = engine.handle(.tick)

    // Assert: it follows the zoom from its real size.
    #expect(takenInAtOnce == false)
    let second = world.journal.journal.entries.first { $0.windowNumber == 32 && $0.state != .record }
    #expect(second?.realFrame.size == CGSize(width: 800, height: 600))
  }

  @Test("Two windows that come back after the wait, one of them under another name, do not trade their real sizes")
  func lateWindowsKeepTheirOwnSizes() {
    // Arrange: Homebrew quit at 125% with four windows. "Second" does not get smaller than 720 by 505, so its
    // size on the level is that of "Main" (720 by 505.6), and their real sizes differ: 800 by 600 and 900 by 632.
    let world = World()
    world.launch(homebrew, window: 10, title: "Zero", frame: CGRect(x: 60, y: 60, width: 700, height: 480))
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    world.launch(homebrew, window: 11, title: "Main", frame: fixtureFrame)
    world.launch(homebrew, window: 13, title: "Stuck", frame: CGRect(x: 100, y: 100, width: 750, height: 500))
    world.windows.minimumSizes[12] = CGSize(width: 720, height: 505)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    // It is back with "Zero", which is zoomed again. Then "Stuck" comes back and cannot be made larger, for longer
    // than the tool waits for a launch: the records of the windows that are not back yet stay with it.
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 30, title: "Zero", frame: CGRect(x: 60, y: 60, width: 560, height: 384))
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    world.launch(relaunched, window: 33, title: "Stuck", frame: CGRect(x: 100, y: 100, width: 600, height: 400))
    world.windows.maximumSizes[33] = CGSize(width: 600, height: 400)
    _ = engine.handle(.tick)
    world.clock.advance(31)
    _ = engine.handle(.tick)

    // Act: "Main" comes back under another name, a point wider than it was left, and "Second" under its own.
    world.launch(relaunched, window: 34, title: "Renamed", frame: CGRect(x: 220, y: 225, width: 721, height: 505))
    world.launch(relaunched, window: 35, title: "Second", frame: CGRect(x: 300, y: 300, width: 720, height: 505))
    _ = engine.handle(.tick)
    _ = engine.handle(.tick)

    // Assert: each has the real size of its own record. "Second" is found by its title, and what is left is "Main".
    let renamed = world.journal.journal.entries.first { $0.windowNumber == 34 && $0.state != .record }
    let second = world.journal.journal.entries.first { $0.windowNumber == 35 && $0.state != .record }
    #expect(renamed?.realFrame.size == CGSize(width: 900, height: 632))
    #expect(second?.realFrame.size == CGSize(width: 800, height: 600))
  }

  @Test("A late look-alike window does not take a place after a passing failure kept its launch unserved")
  func aLateLookAlikeDoesNotTakeAPlaceWhenTheLaunchIsUnserved() {
    // Arrange: Homebrew quits with two same-titled windows that have the same shrunken size.
    let world = World()
    world.launch(homebrew, window: 11, title: "Main", frame: CGRect(x: 100, y: 100, width: 900, height: 632))
    world.launch(homebrew, window: 12, title: "Main", frame: CGRect(x: 300, y: 200, width: 900, height: 632))
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))

    // The app comes back. Its first window is corrected, but the remembered zoom
    // cannot run while the event tap is off, so the launch stays unserved.
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    let engine = world.makeEngine()
    _ = engine.reapplyRemembered()
    world.pointer.running = false
    world.launch(relaunched, window: 31, title: "Main", frame: CGRect(x: 50, y: 60, width: 720, height: 505))
    _ = engine.handle(.tick)

    // Act: the second look-alike appears while the launch is still unserved.
    world.launch(relaunched, window: 32, title: "Main", frame: CGRect(x: 80, y: 90, width: 720, height: 505))
    let movesBefore = world.windows.moves.count
    _ = engine.handle(.tick)
    let lateMoves = world.windows.moves.dropFirst(movesBefore).filter { $0.window == 32 }

    // Assert: its size is corrected, but it keeps the place it opened at: with one
    // look-alike missing at the first look, nobody knows which record's place is its own.
    #expect(lateMoves.first?.frame.size == CGSize(width: 900, height: 632))
    #expect(lateMoves.first?.frame.origin == CGPoint(x: 80, y: 90))
  }

  @Test("An app that runs without a window when the tool starts keeps its records until its windows are there")
  func recordsWaitForAnAppThatIsStillOpening() {
    // Arrange: Homebrew quit at 125%. The tool starts again while Homebrew is running and has not opened its
    // window yet.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    let engine = world.makeEngine()

    // Act: the start of the tool, then the window opens with the size the app saved, and a check follows.
    _ = engine.reapplyRemembered()
    let recordsWhileItOpens = world.journal.journal.entries.filter { $0.state == .record }.count
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.tick)

    // Assert: zoomed from its real size, not from the shrunken one.
    #expect(recordsWhileItOpens == 1)
    #expect(world.journal.journal.entries.filter { $0.state != .record }.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
    #expect(engine.snapshot.zoom(ofPID: 101)?.appliedPercent == 125)
  }

  @Test("An app that ran without a window when the tool started is zoomed when it opens one after the wait")
  func aWindowAfterTheWaitIsStillZoomed() {
    // Arrange: Homebrew quit at 125%. The tool starts again while Homebrew runs without a window, and Homebrew
    // stays without one for longer than the tool waits.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    let engine = world.makeEngine()
    _ = engine.reapplyRemembered()
    world.clock.advance(31)
    _ = engine.handle(.tick)

    // Act: it opens a window.
    world.launch(relaunched, window: 31, frame: fixtureFrame)
    _ = engine.handle(.windowsChanged(pid: 101))

    // Assert: the remembered zoom applies to it, as to a window of any app that the tool found running.
    #expect(engine.snapshot.zoom(ofPID: 101)?.appliedPercent == 125)
    #expect(world.journal.journal.entries.filter { $0.state != .record }.map(\.percent) == [125])
  }

  @Test("A remembered zoom that is applied at the end of the wait for a window is told of once, also when it was refused a moment before")
  func aZoomAtTheEndOfTheWaitIsToldOfOnce() {
    // Arrange: Homebrew quit at 125%. The tool starts again while Homebrew runs without a window. Half a minute later the
    // Mac wakes while the event tap is off, which refuses the zoom, before the check that ends the wait for a window.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    let engine = world.makeEngine()
    _ = engine.reapplyRemembered()
    world.clock.advance(31)
    world.pointer.running = false
    _ = engine.handle(.sessionWillPause)
    _ = engine.handle(.sessionResumed)
    world.pointer.running = true

    // Act: the check that ends the wait.
    let notices = engine.handle(.tick)

    // Assert
    #expect(engine.snapshot.zoom(ofPID: 101)?.appliedPercent == 125)
    #expect(notices.count == 1)
    #expect(engine.snapshot.needsPeriodicCheck == true)
  }

  @Test("The records of an app that never answered while it was waited for are kept, and its window gets its real size before the next zoom")
  func recordsNobodyLookedForAreKept() {
    // Arrange: Homebrew quit at 125% and is back with the shrunken size, and does not answer for longer than the
    // tool waits for a launch.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.silentPIDs = [101]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Act: the wait of 30 seconds ends, and later the app answers again and the user zooms it.
    world.clock.advance(31)
    _ = engine.handle(.tick)
    let recordsAfterTheWait = world.journal.journal.entries.filter { $0.state == .record }.count
    world.windows.silentPIDs = []
    let zoomed = engine.apply(.pid(101), .percent(125))

    // Assert: zoomed from its real size, not from the shrunken one.
    #expect(recordsAfterTheWait == 1)
    #expect(World.outcome(zoomed)?.appliedPercent == 125)
    #expect(world.journal.journal.entries.map(\.realFrame) == [fixtureFrame])
  }

  @Test("The first window of an app that was zoomed without one is on record as away before it moves")
  func aFollowedWindowIsWatchedBeforeItMoves() {
    // Arrange: Homebrew runs without a window and is zoomed to 125%. Nothing is away, so the keeper watches nothing.
    let world = World()
    world.apps.running = [homebrew]
    world.apps.front = homebrew
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    let beforeTheWindow = engine.snapshot.hasWindowsAway
    var awayAtTheFirstMove: Bool?
    world.windows.beforeMove = { if awayAtTheFirstMove == nil { awayAtTheFirstMove = engine.snapshot.hasWindowsAway } }

    // Act: its first window opens and follows the zoom.
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = engine.handle(.windowsChanged(pid: 100))

    // Assert: the snapshot that makes the keeper watch is out before the window leaves.
    #expect(beforeTheWindow == false)
    #expect(awayAtTheFirstMove == true)
    #expect(world.journal.journal.entries.map(\.percent) == [125])
  }

  @Test("A relaunched window that refuses its real size is not zoomed from the smaller one: the zoom stops and the record stays")
  func aZoomDoesNotStartFromASizeThatIsStillOwed() {
    // Arrange: Homebrew quit at 125% and is back with the shrunken size. The wait for its launch has ended, and its
    // window still cannot be resized.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(31)
    _ = engine.handle(.tick)

    // Act: the user zooms the app.
    let reply = engine.apply(.pid(101), .percent(125))

    // Assert: refused, and the only thing on record is still the real size from before the quit.
    let failure = World.failure(reply)
    #expect(failure?.code == .sizeStillOwed)
    #expect(failure?.leftChanged == "nothing was zoomed; windows that took their real size back keep it")
    #expect(world.journal.journal.entries.map(\.state) == [.record])
    #expect(world.journal.journal.entries.map(\.realFrame) == [fixtureFrame])
  }

  @Test("Of two look-alike windows, the one that took a part of its size gets the rest, and the one that is right already is left alone")
  func thePartIsCompletedOnTheWindowThatOwesIt() {
    // Arrange: two windows called "Main", 900 by 632 and 800 by 560, at 125%. The app quits and comes back with both
    // at their shrunken sizes. The first grows only to 800 by 560, which is the full size of the second.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.windows.windowsByPID[100]?.append(WindowInfo(id: 12, pid: 100, title: "Main", frame: CGRect(x: 300, y: 200, width: 800, height: 560)))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.windowsByPID[101]?.append(WindowInfo(id: 32, pid: 101, title: "Main", frame: CGRect(x: 300, y: 200, width: 640, height: 448)))
    world.windows.maximumSizes[31] = CGSize(width: 800, height: 560)
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    let afterTheFirstLook = world.windows.windowsByPID[101]?.map(\.frame.size)

    // Act: the app now lists the second window first, the first can grow again, and the tool looks once more.
    world.windows.windowsByPID[101]?.reverse()
    world.windows.maximumSizes[31] = nil
    _ = engine.handle(.tick)

    // Assert: both were 800 by 560 after the first look. The rest went to window 31, which owed it.
    #expect(afterTheFirstLook == [CGSize(width: 800, height: 560), CGSize(width: 800, height: 560)])
    let real = world.journal.journal.entries.sorted { $0.windowNumber < $1.windowNumber }.map { [$0.realFrame.width, $0.realFrame.height] }
    #expect(world.journal.journal.entries.map(\.windowNumber).sorted() == [31, 32])
    #expect(real == [[900, 632], [800, 560]])
  }

  @Test("A restore retry that succeeds does not leave its first failure in the report")
  func aSuccessfulRestoreRetryClearsTheFirstFailureFromTheReport() {
    // Arrange: Homebrew is zoomed. A second window exists only in a backup that arrives during the final write.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.replace(WindowInfo(id: 12, pid: 100, title: "Settings", frame: CGRect(x: 300, y: 300, width: 480, height: 320)))
    let imported = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 12, title: "Settings",
      realFrame: CGRect(x: 300, y: 300, width: 600, height: 400), realDisplayID: 1, realDisplayUUID: "DISPLAY-1",
      relativeFrame: CGRect(x: 300, y: 267, width: 600, height: 400), percent: 125,
      zoomedFrame: CGRect(x: 300, y: 300, width: 480, height: 320), state: .active,
      stateSince: Date(timeIntervalSince1970: 1_800_000_000), realDisplayBounds: testDisplay.bounds)
    world.windows.failNextListings = 1
    world.journal.beforeSave = {
      world.journal.replacementEvidence = Journal(entries: [imported])
      world.journal.beforeSave = nil
    }

    // Act: the first pass cannot list Homebrew; the write imports window 12, and the retry restores both.
    let report = engine.restoreAll(reason: .userRequest)

    // Assert: both windows are back, so the report is complete instead of keeping the first pass's failure.
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(world.windows.frame(of: 12)?.size == CGSize(width: 600, height: 400))
    #expect(report.restored == 2)
    #expect(report.missing.isEmpty)
  }

  @Test("A final journal write restores evidence it imports before the restore ends")
  func aFinalJournalWriteRestoresEvidenceItImportsBeforeTheRestoreEnds() {
    // Arrange: the first restore puts window 11 back, but its cleanup write fails.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.failNextSaves = 1
    let initial = engine.restoreAll(reason: .userRequest)
    world.windows.replace(WindowInfo(id: 12, pid: 100, title: "Settings", frame: CGRect(x: 300, y: 300, width: 480, height: 320)))
    let imported = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 12, title: "Settings",
      realFrame: CGRect(x: 300, y: 300, width: 600, height: 400), realDisplayID: 1, realDisplayUUID: "DISPLAY-1",
      relativeFrame: CGRect(x: 300, y: 267, width: 600, height: 400), percent: 125,
      zoomedFrame: CGRect(x: 300, y: 300, width: 480, height: 320), state: .active,
      stateSince: Date(timeIntervalSince1970: 1_800_000_000), realDisplayBounds: testDisplay.bounds)
    world.journal.replacementEvidence = Journal(entries: [imported])

    // Act: the final write imports window 12 only when it commits.
    let settlement = engine.writeJournalNowRestoringImportedEntries(tries: 1, pause: {})

    // Assert: the imported window is restored before the answer and the record are final.
    #expect(initial.restored == 1)
    #expect(settlement.written)
    #expect(settlement.report?.restored == 1)
    #expect(settlement.report?.missing.isEmpty == true)
    #expect(world.windows.frame(of: 12)?.size == CGSize(width: 600, height: 400))
    #expect(engine.currentJournal.outstanding.isEmpty)
  }

  @Test("A final journal write does not restore a stale copy of a window already put back")
  func aFinalJournalWriteDoesNotRestoreAStaleCopyOfAWindowAlreadyPutBack() throws {
    // Arrange: window 11 is restored, the cleanup write fails, and the user moves it.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    let original = try #require(engine.currentJournal.entries.first { $0.windowNumber == 11 })
    world.journal.failNextSaves = 1
    #expect(engine.restoreAll(reason: .userRequest).restored == 1)
    let userFrame = CGRect(x: 420, y: 260, width: 700, height: 500)
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: userFrame))
    world.journal.replacementEvidence = Journal(entries: [original])

    // Act: the final write imports the stale copy of the window already put back.
    let settlement = engine.writeJournalNowRestoringImportedEntries(tries: 1, pause: {})

    // Assert: the evidence is consumed, but the user's newer position is not undone.
    #expect(settlement.written)
    #expect(settlement.report?.restored == 0)
    #expect(settlement.report?.missing.isEmpty == true)
    #expect(world.windows.frame(of: 11) == userFrame)
    #expect(engine.currentJournal.outstanding.isEmpty)
  }

  @Test("A setting that could not be saved is saved at the next periodic check")
  func settingsAreSavedAgain() {
    // Arrange: the disk is full for one write.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    world.settings.failNextSaves = 1

    // Act
    engine.updateSettings { $0.showHUD = false }
    let onDiskAfterTheChange = world.settings.settings.showHUD
    let checksWhileUnsaved = engine.snapshot.needsPeriodicCheck
    _ = engine.handle(.tick)

    // Assert
    #expect(onDiskAfterTheChange == true)
    #expect(checksWhileUnsaved == true)
    #expect(world.settings.settings.showHUD == false)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A capture that ends while a window cannot be put back does not say that the windows were restored")
  func aLostCaptureSaysWhatIsStillAway() {
    // Arrange: Homebrew at 125%, and its window does not move.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.stuckWindows = [11]

    // Act
    let notices = engine.handle(.captureFailed(LevelKey(realDisplayID: 1, percent: 125)))

    // Assert
    guard case .failure(let failure)? = notices.first else {
      Issue.record("the first notice is not the failure of the capture")
      return
    }
    #expect(failure.code == .captureFailed)
    #expect(failure.leftChanged == "restore finished for 0 of 1 windows; not back yet: 1 of Homebrew")
  }

  @Test("A window that is back when its three seconds are over is not dropped from the record")
  func aWindowThatIsBackIsNotDropped() {
    // Arrange: Homebrew at 125%. Its window is not listed for a moment (another desktop), and is listed again
    // without the tool hearing of it.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    let onItsLevel = world.windows.windowsByPID[100] ?? []
    world.windows.windowsByPID[100] = []
    _ = engine.handle(.tick)
    world.windows.windowsByPID[100] = onItsLevel

    // Act: the periodic check that comes four seconds later.
    world.clock.advance(4)
    _ = engine.handle(.tick)

    // Assert: still on record with the frame it resets to, and its level is still there.
    #expect(world.journal.journal.entries.map(\.realFrame) == [fixtureFrame])
    #expect(world.journal.journal.entries.map(\.state) == [.active])
    #expect(world.displays.removed.isEmpty)
  }

  @Test("A window that is on another desktop when its three seconds are over keeps its record and its display")
  func aWindowOnAnotherDesktopIsNotDropped() {
    // Arrange: Homebrew at 125%. Its window disappears for a moment, and is then there again on another desktop,
    // where the app does not list it.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    _ = engine.handle(.tick)
    world.windows.elsewhere = [11]

    // Act: the periodic check that comes four seconds later.
    world.clock.advance(4)
    _ = engine.handle(.tick)

    // Assert: the entry a restore finds the window by is still there, and so is the display the window is on.
    #expect(world.journal.journal.entries.map(\.windowNumber) == [11])
    #expect(world.journal.journal.entries.map(\.realFrame) == [fixtureFrame])
    #expect(world.displays.removed.isEmpty)
  }

  @Test("A window that a reset could not give its size back is put back before its app is zoomed again")
  func whatIsOwedComesBeforeANewZoom() {
    // Arrange: Homebrew at 125%. At the reset its window comes onto the screen and refuses to grow.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.maximumSizes[11] = CGSize(width: 720, height: 505)
    _ = engine.apply(.frontmost, .reset)

    // Act: a zoom while the window still refuses, then one when it can grow again, and a reset.
    let whileOwed = engine.apply(.frontmost, .percent(125))
    world.windows.maximumSizes[11] = nil
    let afterwards = engine.apply(.frontmost, .percent(125))
    _ = engine.apply(.frontmost, .reset)

    // Assert: the 900 by 632 from before the first zoom, not the 720 by 505 the window had in between.
    #expect(World.failure(whileOwed)?.code == .partialRestore)
    #expect(World.outcome(afterwards)?.appliedPercent == 125)
    #expect(world.windows.frame(of: 11) == fixtureFrame)
  }

  @Test("A remembered zoom that fails for a passing reason at a launch is tried again at the next check")
  func aRememberedZoomIsTriedAgain() {
    // Arrange: Homebrew quit at 125% and is launched again. The picture does not come at the first try.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.presentation.presentError = PresentationError.captureFailed("no frame came")
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    let afterTheFirstTry = engine.snapshot.apps.map(\.appliedPercent)

    // Act
    world.presentation.presentError = nil
    _ = engine.handle(.tick)

    // Assert
    #expect(afterTheFirstTry == [])
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
  }

  @Test("A remembered zoom that is refused at a launch because the keys and the pointer do not reach the tool yet is applied once they do")
  func aRememberedZoomWaitsForTheKeysAndThePointer() {
    // Arrange: Homebrew quit at 125% and is launched again. The event tap is off at the first try: it could not
    // be created a moment ago, and is created again after a pause.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.pointer.running = false
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    let afterTheFirstTry = engine.snapshot.apps.map(\.appliedPercent)
    let frameAfterTheFirstTry = world.windows.frame(of: 31)

    // Act: the event tap is on, and the next check comes.
    world.pointer.running = true
    _ = engine.handle(.tick)

    // Assert: nothing was zoomed while no click could have reached the window, and the window had its real
    // frame back by then. With the tap on, the app has the zoom it had when it quit.
    #expect(afterTheFirstTry == [])
    #expect(frameAfterTheFirstTry == fixtureFrame)
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
  }

  @Test("A remembered zoom is given up when the keys and the pointer still do not reach the tool half a minute after the launch")
  func aRememberedZoomIsNotWaitedForWithoutEnd() {
    // Arrange: as above, and the event tap stays off.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.pointer.running = false
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    let checkedWhileItWaits = engine.snapshot.needsPeriodicCheck

    // Act: the wait for the launch ends, and only then is the event tap on.
    world.clock.advance(31)
    _ = engine.handle(.tick)
    world.pointer.running = true
    _ = engine.handle(.tick)

    // Assert: the app is left at its real size, and nothing keeps the periodic check running for it.
    #expect(checkedWhileItWaits == true)
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [])
    #expect(engine.snapshot.needsPeriodicCheck == false)
    #expect(world.windows.frame(of: 31) == fixtureFrame)
  }

  @Test("A window that comes back only at the second try of an undo is not left on record as still away")
  func aWindowBackAtTheSecondTryIsNotOwed() {
    // Arrange: a window that fills the screen and cannot get lower than 732 points, so 150% does not fit and 148%
    // would. Between the two the window goes back to its place: the first request for that is refused, the second
    // is taken.
    let filling = CGRect(x: 0, y: 33, width: 1728, height: 1084)
    let world = World()
    world.launch(homebrew, window: 11, frame: filling)
    world.windows.minimumSizes[11] = CGSize(width: 1000, height: 732)
    world.windows.refuseOnce = [filling]
    let engine = world.makeEngine()

    // Act
    let reply = engine.apply(.frontmost, .percent(150))

    // Assert: the step failed, the window is back, and nothing is on record.
    #expect(World.failure(reply)?.code == .unexpected)
    #expect(world.windows.frame(of: 11) == CGRect(x: 0, y: 33, width: 1728, height: 1084))
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("A zoom does not measure a relaunched app's windows when nobody could look at them first")
  func aZoomWaitsForTheLookAtARelaunchedApp() {
    // Arrange: Homebrew quit at 125% and is back with the shrunken size; the wait for its launch ended with the
    // window still refusing its size. Now the app does not answer the first question, and answers the second.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(31)
    _ = engine.handle(.tick)
    world.windows.stuckWindows = []
    world.windows.failNextListings = 1

    // Act
    let reply = engine.apply(.pid(101), .percent(125))

    // Assert: refused, and the size from before the quit is still on record for the next try.
    #expect(World.failure(reply)?.code == .appDidNotAnswer)
    #expect(world.journal.journal.entries.map(\.state) == [.record])
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 720, height: 505))
  }

  @Test("A relaunched window is not sent to a place on a display that is gone")
  func noPlaceOnADisplayThatIsGone() {
    // Arrange: Homebrew quit at 125% with its window at (220, 225). The display it was on is gone; the only display
    // now starts at x 3000. The window comes back there with the shrunken size.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    world.displays.displays = [
      RealDisplay(
        id: 2, uuid: "DISPLAY-2", bounds: CGRect(x: 3000, y: 0, width: 1728, height: 1117),
        usable: CGRect(x: 3000, y: 33, width: 1728, height: 1084), refreshRate: 60, isMain: true)
    ]
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 3400, y: 200, width: 720, height: 505))

    // Act
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert: its real size, at the place it has.
    #expect(world.journal.journal.entries.map(\.realFrame) == [CGRect(x: 3400, y: 200, width: 900, height: 632)])
  }

  @Test("A relaunched window that hung over the edge of its display gets that place back")
  func aPlaceOverTheEdgeComesBack() {
    // Arrange: Homebrew's window is at x 1400 on a display 1728 points wide: 328 points of it are on the display, and
    // its middle is not. The app quits at 125% and is back at x 100 with the shrunken size.
    let overTheEdge = CGRect(x: 1400, y: 225, width: 800, height: 600)
    let world = World()
    world.launch(homebrew, window: 11, frame: overTheEdge)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 100, y: 225, width: 640, height: 480))
    let movesBefore = world.windows.moves.count

    // Act
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Assert: the first move puts it where it was before the quit, over the edge, with its real size. The zoom that
    // follows starts from there, so that frame is the one on record. The record alone would not show the move: a
    // window that sticks out is shifted on its level, and the frame on record is worked out from the level.
    #expect(world.windows.moves.dropFirst(movesBefore).first?.frame == CGRect(x: 1400, y: 225, width: 800, height: 600))
    #expect(world.journal.journal.entries.map(\.realFrame) == [CGRect(x: 1400, y: 225, width: 800, height: 600)])
  }

  @Test("A relaunched window that refused its frame at first gets its place back with its size, unless somebody moved it since")
  func thePlaceComesBackWithTheSize() {
    // Arrange: Homebrew quit at 125% with its window at (220, 225). It is back at (400, 200) with the shrunken size,
    // and refuses every frame at the first look. The same once more in a second world, where the user then moves the
    // window to (500, 300).
    func relaunchedAndStuck() -> (World, ZoomEngine) {
      let world = World()
      world.launch(homebrew, window: 11, frame: fixtureFrame)
      let engine = world.makeEngine()
      _ = engine.apply(.frontmost, .percent(125))
      world.windows.windowsByPID[100] = []
      world.apps.running = []
      _ = engine.handle(.appTerminated(pid: 100))
      let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
      world.launch(relaunched, window: 31, frame: CGRect(x: 400, y: 200, width: 720, height: 505))
      world.windows.stuckWindows = [31]
      _ = engine.handle(.appLaunched(relaunched))
      _ = engine.handle(.tick)
      world.windows.stuckWindows = []
      return (world, engine)
    }
    let (left, engineLeft) = relaunchedAndStuck()
    let (moved, engineMoved) = relaunchedAndStuck()
    moved.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: CGRect(x: 500, y: 300, width: 720, height: 505)))
    // And a third time, where the moved window refuses its size at one more look before it takes it.
    let (movedAndSlow, engineSlow) = relaunchedAndStuck()
    movedAndSlow.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: CGRect(x: 500, y: 300, width: 720, height: 505)))
    movedAndSlow.windows.stuckWindows = [31]
    _ = engineSlow.handle(.tick)
    movedAndSlow.windows.stuckWindows = []

    // Act: the window takes frames again, and the tool looks once more. It then zooms the app as remembered.
    _ = engineLeft.handle(.tick)
    _ = engineMoved.handle(.tick)
    _ = engineSlow.handle(.tick)

    // Assert: the frame on record as the real one, which is the frame the window had just before it was zoomed.
    #expect(left.journal.journal.entries.map(\.realFrame) == [CGRect(x: 220, y: 225, width: 900, height: 632)])
    #expect(moved.journal.journal.entries.map(\.realFrame) == [CGRect(x: 500, y: 300, width: 900, height: 632)])
    #expect(movedAndSlow.journal.journal.entries.map(\.realFrame) == [CGRect(x: 500, y: 300, width: 900, height: 632)])
  }

  @Test("A window the user resized by hand after it refused its real size is zoomed as it is")
  func aWindowResizedByHandIsTakenAsItIs() {
    // Arrange: Homebrew quit at 125% and is back at the shrunken 720 by 505. Its window refuses its real size, and a
    // zoom is refused for that reason.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(31)
    _ = engine.handle(.tick)
    let refused = engine.apply(.pid(101), .percent(125))

    // Act: the user gives the window 760 by 520, and zooms. Then resets.
    world.windows.stuckWindows = []
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: CGRect(x: 220, y: 225, width: 760, height: 520)))
    let zoomed = engine.apply(.pid(101), .percent(125))
    _ = engine.apply(.pid(101), .reset)

    // Assert: the size the user chose is the real size now, not the 900 by 632 of the run before.
    #expect(World.failure(refused)?.code == .sizeStillOwed)
    #expect(World.outcome(zoomed)?.appliedPercent == 125)
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 760, height: 520))
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("A window the user resized while its launch retry was pending does not keep its old record")
  func aWindowResizedWhileItsLaunchRetryWasPendingDoesNotKeepItsOldRecord() {
    // Arrange: Homebrew quit at 125% and is back at the shrunken 720 by 505. Its window refuses its real size,
    // so its record is bound while the bounded launch retry is still pending.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)

    // Act: before the launch wait ends, the user chooses another size, zooms, and resets.
    world.windows.stuckWindows = []
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: CGRect(x: 220, y: 225, width: 760, height: 520)))
    _ = engine.handle(.windowsChanged(pid: 101))
    let zoomed = engine.apply(.pid(101), .percent(125))
    _ = engine.apply(.pid(101), .reset)

    // Assert: the user's size replaces the old recovery record; a later launch must not be given 900 by 632 back.
    #expect(World.outcome(zoomed)?.appliedPercent == 125)
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 760, height: 520))
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("A relaunched window that takes only a part of its real size is not zoomed from that part, and a later reset gives the whole size back")
  func aPartOfTheRealSizeIsNotTakenForTheWhole() {
    // Arrange: Homebrew quit at 125% with a window of 900 by 632, and is back at the shrunken 720 by 505. For now the
    // window grows to 800 by 562 and no further.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.maximumSizes[31] = CGSize(width: 800, height: 562)
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    _ = engine.handle(.tick)

    // Act: the user zooms while the window is held at the part, then the window can grow again and the user zooms,
    // and resets.
    let whileHeld = engine.apply(.pid(101), .percent(125))
    let sizeWhileHeld = world.windows.frame(of: 31)?.size
    world.windows.maximumSizes[31] = nil
    let afterwards = engine.apply(.pid(101), .percent(125))
    _ = engine.apply(.pid(101), .reset)

    // Assert
    #expect(World.failure(whileHeld)?.code == .sizeStillOwed)
    #expect(sizeWhileHeld == CGSize(width: 800, height: 562))
    #expect(World.outcome(afterwards)?.appliedPercent == 125)
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 900, height: 632))
  }
}

/// A world in which Homebrew quit at 125% and runs again, as process 101, when the tool starts again: its window 41 has
/// the shrunken size that it saved, 720 by 505, and 900 by 632 is on record for it.
///
/// - Parameter step: The percentage that is remembered for Homebrew; 100 when its zoom was reset since.
private func worldAfterAQuitAt125(remembering step: Int) -> World {
  let world = World()
  world.launch(homebrew, window: 11, title: "Formulae", frame: CGRect(x: 100, y: 100, width: 900, height: 632))
  let first = world.makeEngine()
  _ = first.apply(.frontmost, .percent(125))
  world.windows.windowsByPID[100] = []
  world.apps.running = []
  _ = first.handle(.appTerminated(pid: 100))
  world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = step }
  let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
  world.launch(relaunched, window: 41, title: "Formulae", frame: CGRect(x: 100, y: 100, width: 720, height: 505))
  return world
}

/// A second running copy of Homebrew.
private let secondCopy = AppIdentity(pid: 102, bundleID: "sh.brew.app", name: "Homebrew")

@Suite("Displays and the session")
struct EngineSystemEventsTests {
  @Test("While the displays change, a zoom is refused with MS3003 and no window moves")
  func aZoomDuringADisplayChangeIsRefused() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.handle(.displaysChanging)

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    let failure = World.failure(reply)
    #expect(failure?.code == .displaysChanging)
    #expect(failure?.leftChanged == "nothing")
    #expect(world.windows.moves.isEmpty)
  }

  @Test("A display change puts every window back at once and zooms again after the displays settled")
  func aDisplayChangeResetsAndRezooms() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))

    // Act
    let whileChanging = engine.handle(.displaysChanging)
    let frameWhileChanging = world.windows.frame(of: 11)
    let afterSettling = engine.handle(.displaysSettled)

    // Assert
    #expect(whileChanging == [.restored(RestoreReport(restored: 1, missing: []), .displayChange)])
    #expect(frameWhileChanging == fixtureFrame)
    #expect(afterSettling.count == 1)
    #expect(world.windows.frame(of: 11) == CGRect(x: 20176, y: 2184, width: 720, height: 505))
    #expect(engine.snapshot.apps.first?.appliedPercent == 125)
  }

  @Test("Before sleep every window is put back, and after waking the remembered zoom returns")
  func sleepRestoresAndWakingRezooms() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(110))

    // Act
    let beforeSleep = engine.handle(.sessionWillPause)
    let frameWhileAsleep = world.windows.frame(of: 11)
    _ = engine.handle(.sessionResumed)

    // Assert
    #expect(beforeSleep == [.restored(RestoreReport(restored: 1, missing: []), .sessionChange)])
    #expect(frameWhileAsleep == fixtureFrame)
    #expect(engine.snapshot.apps.first?.appliedPercent == 110)
  }

  @Test("When the tool starts, running apps with a remembered zoom are zoomed again")
  func rememberedZoomIsAppliedAtStart() {
    // Arrange: an earlier run remembered 125% for Homebrew and quit cleanly.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()

    // Act
    let notices = engine.reapplyRemembered()

    // Assert
    #expect(notices.count == 1)
    #expect(world.windows.frame(of: 11) == CGRect(x: 10176, y: 2184, width: 720, height: 505))
  }

  @Test("A remembered zoom that is refused when the tool starts, because the keys and the pointer do not reach it yet, is applied once they do")
  func aRememberedZoomAtTheStartWaitsForTheKeysAndThePointer() {
    // Arrange: an earlier run remembered 125% for Homebrew. The tool starts while its event tap is off: the tap
    // could not be created a moment ago, and is created again after a pause.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    let afterTheStart = engine.snapshot.apps.map(\.appliedPercent)
    let frameAfterTheStart = world.windows.frame(of: 11)

    // Act: the event tap is on, and the next check comes.
    world.pointer.running = true
    world.clock.advance(2)
    let notices = engine.handle(.tick)

    // Assert: nothing was zoomed while no click could have reached the window. With the tap on, Homebrew has its
    // remembered zoom, as it has after a launch, and the user is told of it.
    #expect(afterTheStart == [])
    #expect(notices.count == 1)
    #expect(frameAfterTheStart == fixtureFrame)
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
    #expect(world.windows.frame(of: 11) == CGRect(x: 10176, y: 2184, width: 720, height: 505))
  }

  @Test("A remembered zoom that is refused when the tool starts is still applied when the keys and the pointer reach the tool 26 seconds later")
  func aRememberedZoomAtTheStartWaitsForNearlyHalfAMinute() {
    // Arrange: an earlier run remembered 125% for Homebrew. The event tap is off when the tool starts, and at every
    // check of the next 24 seconds.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    for _ in 1...12 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }
    let appliedAfter24Seconds = engine.snapshot.apps.map(\.appliedPercent)

    // Act: the event tap is on, and the check 26 seconds after the start comes.
    world.pointer.running = true
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert
    #expect(appliedAfter24Seconds == [])
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
  }

  @Test("A remembered zoom that is refused when the tool starts is given up when the keys and the pointer still do not reach the tool half a minute later")
  func aRememberedZoomAtTheStartIsNotWaitedForWithoutEnd() {
    // Arrange: as above, and the event tap stays off.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    let checkedWhileItWaits = engine.snapshot.needsPeriodicCheck

    // Act: the wait ends, and only then is the event tap on.
    world.clock.advance(31)
    _ = engine.handle(.tick)
    world.pointer.running = true
    _ = engine.handle(.tick)

    // Assert: Homebrew is left at its real size, and nothing keeps the periodic check running for it.
    #expect(checkedWhileItWaits == true)
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [])
    #expect(engine.snapshot.needsPeriodicCheck == false)
    #expect(world.windows.frame(of: 11) == fixtureFrame)
  }

  @Test("A remembered zoom whose picture does not come when the tool starts is tried again at every check until it does")
  func aRememberedZoomAtTheStartWaitsForThePicture() {
    // Arrange: an earlier run remembered 125% for Homebrew. When the tool starts, the live picture does not come, and it
    // does not come at the first check either.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    _ = engine.reapplyRemembered()
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let appliedAfterTheFirstCheck = engine.snapshot.apps.map(\.appliedPercent)
    let checkedWhileItWaits = engine.snapshot.needsPeriodicCheck

    // Act: the picture is there, and the next check comes.
    world.presentation.presentError = nil
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: a retry that lost its picture did not end the wait.
    #expect(appliedAfterTheFirstCheck == [])
    #expect(checkedWhileItWaits == true)
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
  }

  @Test("A remembered zoom that was refused while the event tap was off is tried again when its first retry loses the picture")
  func aRetryThatLosesItsPictureDoesNotEndTheWait() {
    // Arrange: an earlier run remembered 125% for Homebrew. The tool starts while the event tap is off. At the first
    // check the tap is on, but the live picture does not come.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let checkedAfterTheFirstRetry = engine.snapshot.needsPeriodicCheck

    // Act: the picture is there, and the next check comes.
    world.presentation.presentError = nil
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert
    #expect(checkedAfterTheFirstRetry == true)
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
  }

  @Test("A remembered zoom whose picture never comes when the tool starts is given up after half a minute")
  func aRememberedZoomWhosePictureNeverComesIsGivenUp() {
    // Arrange: as above, and the picture does not come at any check of half a minute.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    _ = engine.reapplyRemembered()
    for _ in 1...15 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }
    let checkedInTheLastSecond = engine.snapshot.needsPeriodicCheck

    // Act: the wait ends, and only then is the picture there.
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.presentation.presentError = nil
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: Homebrew is left as it is, and nothing is checked for it any more.
    #expect(checkedInTheLastSecond == true)
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [])
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A remembered zoom that is refused again when the displays settle does not make a launch wait longer than half a minute")
  func aRefusalAfterTheDisplaysSettleKeepsTheLaunchsWait() {
    // Arrange: an earlier run remembered 125% for Homebrew. Homebrew is launched while the event tap is off, and
    // its window is there at once.
    let world = World()
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = engine.handle(.appLaunched(homebrew))
    _ = engine.handle(.tick)

    // Act: twenty seconds later the displays settle, and the tool applies remembered zooms again, still without
    // the tap. The half minute of the launch ends, and only then is the tap on.
    world.clock.advance(20)
    _ = engine.reapplyRemembered()
    world.clock.advance(11)
    _ = engine.handle(.tick)
    world.pointer.running = true
    _ = engine.handle(.tick)

    // Assert: the wait ended half a minute after the launch, as it does when the displays do not settle.
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [])
    #expect(world.windows.frame(of: 11) == fixtureFrame)
  }

  // Value: protects=a remembered zoom refused at a wake for the event tap is tried again, also when a launch's wait for the app ran out in the sleep;
  // fails_when=a launch's wait that ran out in the sleep still counts as the app's own wait, and the zoom refused at the wake is never owed;
  // why_new=the other retry tests refuse the zoom at the tool's start; none at a wake after a launch's wait ran out; seam=none;
  // no_claim=a real sleep and wake (the session events stand in; unit only)
  @Test("A remembered zoom that is refused after a wake is tried again, also for an app that was launched a moment before the Mac went to sleep")
  func aRefusalAtAWakeIsTriedAgainAfterALaunchsWaitRanOutInTheSleep() {
    // Arrange: an earlier run remembered 125% for Homebrew. Homebrew is launched while the event tap is off, and
    // five seconds later the Mac goes to sleep. It wakes an hour later, with the tap still off: no check ran in
    // between, so the launch's wait is still listed, long run out.
    let world = World()
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = engine.handle(.appLaunched(homebrew))
    _ = engine.handle(.tick)
    world.clock.advance(5)
    _ = engine.handle(.sessionWillPause)
    world.clock.advance(3600)
    _ = engine.handle(.sessionResumed)

    // Act: the tap is on, and the next check comes.
    world.pointer.running = true
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the wake waits for the tap as the tool's start does, and Homebrew has its remembered zoom.
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
    #expect(world.windows.frame(of: 11) == CGRect(x: 10176, y: 2184, width: 720, height: 505))
  }

  // Value: protects=the record of a window that never came back is dropped at the first check after a wake past the launch's half minute;
  // fails_when=a refusal at the wake starts a launch's wait again after its zoom was applied, and the record stays another half minute;
  // why_new=the expiry test ends the wait at a check; none ends a wait that ran out in a sleep with a refusal at the wake; seam=none;
  // no_claim=a real sleep and wake (the session events stand in; unit only)
  @Test("The record of a window that did not come back is dropped at the first check after a wake that came more than half a minute after the launch")
  func aWaitForAWindowThatStayedAwayEndsAtTheWake() {
    // Arrange: Homebrew quits with two windows at 125% and comes back with one, which is zoomed again. Five
    // seconds later the Mac goes to sleep. It wakes an hour later with the event tap off, so the zoom that the
    // wake asks for is refused.
    let world = World()
    world.launch(homebrew, window: 11, title: "Formulae", frame: CGRect(x: 100, y: 100, width: 900, height: 632))
    world.launch(homebrew, window: 12, title: "Casks", frame: CGRect(x: 300, y: 200, width: 600, height: 400))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 41, title: "Formulae", frame: CGRect(x: 100, y: 100, width: 720, height: 505))
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    let recordsWhileWaiting = world.journal.journal.entries.filter { $0.state == .record }.map(\.title)
    world.clock.advance(5)
    _ = engine.handle(.sessionWillPause)
    world.clock.advance(3600)
    world.pointer.running = false
    _ = engine.handle(.sessionResumed)

    // Act: the first check after the wake.
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the launch's half minute is long over. The record of the window that never came back is dropped
    // now, as it is at the end of a launch's wait: kept longer, it could be taken for another window.
    #expect(recordsWhileWaiting == ["Casks"])
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.title) == [])
  }

  // Value: protects=a remembered zoom whose app does not answer when the tool starts is applied at a later check, not lost;
  // fails_when=an app that does not answer (MS2005) stops counting as a passing reason, or the start drops its refusal;
  // why_new=the start tests refuse through the event tap only; no test gets MS2005 out of a zoom that waits; seam=none;
  // no_claim=how slow a real app is at login (FakeWindows.silentPIDs stands in; unit only)
  @Test("A remembered zoom that is refused when the tool starts, because the app does not answer yet, is applied once it does")
  func aRememberedZoomAtTheStartWaitsForAnAppThatDoesNotAnswerYet() {
    // Arrange: an earlier run remembered 125% for Homebrew. The tool starts while Homebrew, which is starting at the
    // same moment, does not answer Accessibility yet.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.windows.silentPIDs = [100]
    _ = engine.reapplyRemembered()
    let afterTheStart = engine.snapshot.apps.map(\.appliedPercent)
    let checkedWhileItWaits = engine.snapshot.needsPeriodicCheck

    // Act: a check while Homebrew is still silent; then it answers, and the next check comes.
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let checkedAfterASilentCheck = engine.snapshot.needsPeriodicCheck
    world.windows.silentPIDs = []
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: nothing was zoomed while Homebrew was silent, and a check was kept running for it. Once it answers,
    // it has its remembered zoom, as it has after a launch.
    #expect(afterTheStart == [])
    #expect(checkedWhileItWaits == true)
    #expect(checkedAfterASilentCheck == true)
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
    #expect(world.windows.frame(of: 11) == CGRect(x: 10176, y: 2184, width: 720, height: 505))
  }

  // Value: protects=a remembered zoom that is refused for a lasting reason when the tool starts is not tried again at every check;
  // fails_when=every refusal, not only a passing one, starts the half-minute wait, and the window moves out and back each time;
  // why_new=no test makes the start's zoom fail for a reason that a wait cannot cure; seam=none;
  // no_claim=other lasting reasons than MS2001 (a window that will not shrink stands in; unit only)
  @Test("A retry that loses a window after its placement keeps its real size on record")
  func aRetryThatLosesAWindowAfterItsPlacementKeepsItsRealSizeOnRecord() {
    // Arrange: the first remembered pass cannot start while the event tap is off.
    // At the retry, the second window takes its placement and closes before the shift.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 1200, y: 100, width: 500, height: 600))
    world.windows.minimumSizes[12] = CGSize(width: 500, height: 100)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 110 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.afterMove = {
      if world.windows.moves.count == 2 { world.windows.windowsByPID[100]?.removeAll { $0.id == 12 } }
    }

    // Act
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the confirmed placement is evidence that the app may have quit zoomed.
    let closing = world.journal.journal.entries.first { $0.windowNumber == 12 }
    #expect(closing?.state == .closing)
    #expect(closing?.realFrame == CGRect(x: 1200, y: 100, width: 500, height: 600))
    #expect(closing?.zoomedFrame?.size == CGSize(width: 500, height: 545))
  }

  @Test("A remembered zoom that is refused for a lasting reason when the tool starts is not tried again at every check")
  func aRememberedZoomAtTheStartIsNotRepeatedForALastingReason() {
    // Arrange: an earlier run remembered 125% for Homebrew. Its window nearly fills the display and will not be
    // smaller than it is, so no zoom of 110% or more can fit it.
    let filling = CGRect(x: 0, y: 33, width: 1700, height: 1000)
    let world = World()
    world.launch(homebrew, window: 11, frame: filling)
    world.windows.minimumSizes[11] = CGSize(width: 1700, height: 1000)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()

    // Act: the start of the tool, then two checks.
    let notices = engine.reapplyRemembered()
    let checkedAfterTheStart = engine.snapshot.needsPeriodicCheck
    let movesAfterTheStart = world.windows.moves.count
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the refusal is final, as it is for a zoom the user asks for. Nothing keeps the check running, and no
    // later check moves the window out to a level and back.
    #expect(notices == [])
    #expect(engine.snapshot.apps.isEmpty)
    #expect(checkedAfterTheStart == false)
    #expect(world.windows.moves.count == movesAfterTheStart)
    #expect(world.windows.frame(of: 11) == filling)
  }

  @Test("A remembered zoom that is refused again when the displays settle is tried for half a minute from that second refusal")
  func aSecondRefusalStartsTheHalfMinuteAgain() {
    // Arrange: an earlier run remembered 125% for Homebrew. The tool starts while the event tap is off. Twenty-five
    // seconds later the displays change and settle, and the tap is still off.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.clock.advance(25)
    _ = engine.handle(.displaysChanging)
    _ = engine.handle(.displaysSettled)

    // Act: ten seconds later the tap is on, and the next check comes.
    world.pointer.running = true
    world.clock.advance(10)
    _ = engine.handle(.tick)

    // Assert: 35 seconds after the start, and 10 after the second refusal: the zoom is applied.
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
  }

  @Test("A remembered zoom that is refused when the tool starts is applied to a window that its app opens within the half minute")
  func aRememberedZoomAtTheStartIsAppliedToAWindowThatOpensInTime() {
    // Arrange: an earlier run remembered 125% for Homebrew. The tool starts while Homebrew runs without a window
    // and the event tap is off. Two seconds later the tap is on.
    let world = World()
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    world.apps.running = [homebrew]
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let appliedWithoutAWindow = engine.snapshot.apps.map(\.appliedPercent)

    // Act: Homebrew opens its first window ten seconds after the start, and the next check comes.
    world.clock.advance(8)
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = engine.handle(.tick)

    // Assert: nothing was held for a window that was not there; the window that opened in time is zoomed.
    #expect(appliedWithoutAWindow == [])
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
    #expect(world.windows.frame(of: 11) == CGRect(x: 10176, y: 2184, width: 720, height: 505))
  }

  @Test("A remembered zoom that is refused when the tool starts is not held for a window that its app opens after the half minute")
  func aRememberedZoomAtTheStartIsNotHeldPastTheHalfMinute() {
    // Arrange: as above.
    let world = World()
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    world.apps.running = [homebrew]
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    for _ in 1...16 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }

    // Act: Homebrew opens its first window 40 seconds after the start.
    world.clock.advance(8)
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = engine.handle(.windowsChanged(pid: 100))

    // Assert: as when the tool started without the retry, the user zooms it by hand.
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A remembered zoom that was refused when the tool starts is told of once, also when the displays settle before the next check")
  func aRememberedZoomThatWasOwedIsToldOfOnce() {
    // Arrange: an earlier run remembered 125% for Homebrew. The tool starts while the event tap is off. The tap is
    // on again before the next check, when the displays change and settle.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    _ = engine.handle(.displaysChanging)

    // Act
    let atTheSettle = engine.handle(.displaysSettled)
    world.clock.advance(2)
    let atTheNextCheck = engine.handle(.tick)

    // Assert: zoomed and told of when the displays settled, and not told of a second time.
    #expect(atTheSettle.count == 1)
    #expect(atTheNextCheck == [])
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
  }

  @Test("After Restore all windows, a remembered zoom that was refused when the tool started is not applied a moment later")
  func restoreAllEndsTheWaitForARefusedZoom() {
    // Arrange: an earlier run remembered 125% for Homebrew. The tool starts while the event tap is off.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()

    // Act: the user asks for every window back. Then the tap is on, and the next check comes.
    _ = engine.restoreAll(reason: .userRequest)
    let checkedAfterTheRestore = engine.snapshot.needsPeriodicCheck
    world.pointer.running = true
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the restore the user asked for is not undone.
    #expect(checkedAfterTheRestore == false)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.frame(of: 11) == fixtureFrame)
  }

  @Test("A remembered zoom that was refused when the tool started is dropped when its app quits, and when the user zooms the app back to 100%")
  func aRefusedZoomEndsWithItsAppAndWithAReset() {
    // Arrange: an earlier run remembered 125% for Homebrew and for Notes. The tool starts while the event tap is off.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(notes, window: 21, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    world.settings.settings.update("com.example.notes", name: "Notes") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()

    // Act: Homebrew quits, and the user resets Notes. Then the tap is on, and two checks come.
    world.windows.windowsByPID[100] = []
    world.apps.running = [notes]
    _ = engine.handle(.appTerminated(pid: 100))
    _ = engine.apply(.pid(200), .reset)
    world.pointer.running = true
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let checkedAfterwards = engine.snapshot.needsPeriodicCheck

    // Assert: nothing is zoomed, and nothing keeps the periodic check running.
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.frame(of: 21) == CGRect(x: 100, y: 100, width: 800, height: 600))
    #expect(checkedAfterwards == false)
  }

  @Test("A reset of one copy of an app ends the zoom it is owed, also when another copy is zoomed before the next check")
  func aResetOfOneCopyEndsTheZoomItIsOwed() {
    // Arrange: an earlier run remembered 125% for Homebrew, of which two copies run. The tool starts while the event
    // tap is off, and both are owed their zoom. The tap is on again.
    let world = World()
    let copy = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(copy, window: 12, title: "Second", frame: CGRect(x: 300, y: 225, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true

    // Act: before the next check the user resets the first copy and zooms the second to 125%.
    _ = engine.apply(.pid(100), .reset)
    _ = engine.apply(.pid(101), .percent(125))
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the percentage is remembered for the app, so the second copy's zoom must not become the first one's.
    #expect(engine.snapshot.apps.map { "\($0.app.pid) \($0.appliedPercent)" } == ["101 125"])
    #expect(world.windows.frame(of: 11) == fixtureFrame)
  }

  @Test("A zoom by hand of one app leaves the zoom that another app is owed")
  func aZoomByHandLeavesTheZoomThatAnotherAppIsOwed() {
    // Arrange: an earlier run remembered 125% for Homebrew and for Notes. The tool starts while the event tap is off,
    // so both are owed their zoom. The tap is on again.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(notes, window: 21, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    world.settings.settings.update("com.example.notes", name: "Notes") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true

    // Act: the user zooms Homebrew to 150%, and the next check comes.
    _ = engine.apply(.pid(100), .percent(150))
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert
    #expect(engine.snapshot.zoom(ofPID: 100)?.appliedPercent == 150)
    #expect(engine.snapshot.zoom(ofPID: 200)?.appliedPercent == 125)
  }

  @Test("A reset of one app leaves the zoom that another app is owed")
  func aResetLeavesTheZoomThatAnotherAppIsOwed() {
    // Arrange: an earlier run remembered 125% for Homebrew and for Notes. The tool starts while the event tap is off,
    // so both are owed their zoom. The tap is on again.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(notes, window: 21, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    world.settings.settings.update("com.example.notes", name: "Notes") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true

    // Act: the user resets Homebrew, and the next check comes.
    _ = engine.apply(.pid(100), .reset)
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert
    #expect(engine.snapshot.zoom(ofPID: 100) == nil)
    #expect(engine.snapshot.zoom(ofPID: 200)?.appliedPercent == 125)
  }

  @Test("A zoom by hand that is refused ends the remembered zoom that the app was owed: the user has asked for another percentage")
  func aRefusedZoomByHandEndsTheZoomThatIsOwed() {
    // Arrange: an earlier run remembered 125% for Homebrew. The tool starts while the event tap is off, and the user asks
    // for 150% in the menu while it is still off.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    let reply = engine.apply(.pid(100), .percent(150))

    // Act: the event tap is on again, and the next check comes.
    world.pointer.running = true
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the user was told that the zoom was refused, and nothing is applied behind that answer.
    #expect(World.failure(reply)?.code == .grantRefusedForThisBuild)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A zoom by hand ends what an app is owed at once: a picture that fails right after it does not zoom the app again")
  func aZoomByHandEndsTheZoomThatIsOwed() {
    // Arrange: an earlier run remembered 125% for Homebrew. The tool starts while the event tap is off. The tap is on
    // again, and before the next check the user zooms Homebrew to 125%.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    _ = engine.apply(.pid(100), .percent(125))

    // Act: the picture of that level fails, so the window goes back. Then the next check comes.
    _ = engine.handle(.captureFailed(LevelKey(realDisplayID: 1, percent: 125)))
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the zoom that was owed is over. Homebrew stays at 100%, as after any failed picture.
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.frame(of: 11) == fixtureFrame)
  }

  @Test("A remembered zoom that was refused when the tool started is not told of when the user has zoomed the app by hand by the next check")
  func aRefusedZoomEndsWhenTheUserZoomsTheApp() {
    // Arrange: an earlier run remembered 125% for Homebrew. The tool starts while the event tap is off. The tap is
    // on again, and before the next check the user zooms Homebrew to 150%.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    _ = engine.apply(.pid(100), .percent(150))

    // Act
    world.clock.advance(2)
    let atTheNextCheck = engine.handle(.tick)

    // Assert: the zoom the user chose stays, and the HUD does not come up once more.
    #expect(atTheNextCheck == [])
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [150])
  }

  @Test("A remembered zoom that was refused for a passing reason and then for a lasting one is not tried again at every check")
  func aRefusedZoomEndsAtALastingReason() {
    // Arrange: an earlier run remembered 125% for Homebrew, whose window nearly fills the display and will not be
    // smaller than it is. The tool starts while the event tap is off, and the tap is on at the next check.
    let filling = CGRect(x: 0, y: 33, width: 1700, height: 1000)
    let world = World()
    world.launch(homebrew, window: 11, frame: filling)
    world.windows.minimumSizes[11] = CGSize(width: 1700, height: 1000)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let movesAtTheFirstCheck = world.windows.moves.count

    // Act: two more checks.
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the window was moved out and back once, and nothing keeps the check running.
    #expect(movesAtTheFirstCheck > 0)
    #expect(world.windows.moves.count == movesAtTheFirstCheck)
    #expect(engine.snapshot.needsPeriodicCheck == false)
    #expect(world.windows.frame(of: 11) == filling)
  }

  @Test("A remembered zoom that was refused when the tool started and fails for a lasting reason when the displays settle is not tried again at the next check")
  func aRefusedZoomEndsAtALastingReasonWhenTheDisplaysSettle() {
    // Arrange: an earlier run remembered 125% for Homebrew, whose window nearly fills the display and will not be
    // smaller than it is. The tool starts while the event tap is off. With the tap on, the displays change and settle.
    let filling = CGRect(x: 0, y: 33, width: 1700, height: 1000)
    let world = World()
    world.launch(homebrew, window: 11, frame: filling)
    world.windows.minimumSizes[11] = CGSize(width: 1700, height: 1000)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    _ = engine.handle(.displaysChanging)
    _ = engine.handle(.displaysSettled)
    let movesAtTheSettle = world.windows.moves.count
    let checkedAfterTheSettle = engine.snapshot.needsPeriodicCheck

    // Act
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the window was moved out and back at the settle, and is left alone from then on.
    #expect(movesAtTheSettle > 0)
    #expect(checkedAfterTheSettle == false)
    #expect(world.windows.moves.count == movesAtTheSettle)
  }

  @Test("While the displays change, no window is asked for the real size it owes since the tool started")
  func anOwedZoomWaitsForTheDisplays() {
    // Arrange: Homebrew quit at 125%, and runs again with the shrunken size it saved when the tool starts again. Its
    // window cannot be resized. Then the displays change.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.stuckWindows = [31]
    let engine = world.makeEngine()
    _ = engine.reapplyRemembered()
    _ = engine.handle(.displaysChanging)
    let movesBefore = world.windows.moves.count

    // Act: a check while they change. Then they settle, and the window takes sizes again.
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let movesWhileTheyChange = world.windows.moves.count
    world.windows.stuckWindows = []
    _ = engine.handle(.displaysSettled)

    // Assert: a frame that is asked for while the displays change can end up anywhere.
    #expect(movesWhileTheyChange == movesBefore)
    #expect(engine.snapshot.zoom(ofPID: 101)?.appliedPercent == 125)
  }

  @Test("An app that answers, then not, then again when the tool starts is zoomed from its real size at once")
  func anAppThatMissesOneQuestionAtTheStartIsZoomedFromItsRealSize() {
    // Arrange: Homebrew quit at 125% with the shrunken size it saved. When the tool starts, Homebrew answers the first
    // question about its windows, not the second, and the ones after it again.
    let world = worldAfterAQuitAt125(remembering: 125)
    let engine = world.makeEngine()
    var looks = 0
    world.windows.beforeListing = {
      looks += 1
      world.windows.silentPIDs = looks == 2 ? [101] : []
    }

    // Act
    _ = engine.reapplyRemembered()

    // Assert: the zoom asks once more, as it always did, and is applied from the size the window had before the quit.
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
    #expect(engine.currentJournal.entries.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A window that refuses its real size for half a minute after the tool's start is left alone then, and keeps its record for the next zoom")
  func aWindowThatAlwaysRefusesItsSizeIsLeftAloneAfterHalfAMinute() {
    // Arrange: as above, and the window cannot be resized at any check of half a minute.
    let world = World()
    world.launch(homebrew, window: 11, title: "Formulae", frame: CGRect(x: 100, y: 100, width: 900, height: 632))
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 100 }
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 41, title: "Formulae", frame: CGRect(x: 100, y: 100, width: 720, height: 505))
    world.windows.stuckWindows = [41]
    let engine = world.makeEngine()
    _ = engine.reapplyRemembered()
    for _ in 1...16 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }
    let checkedAfterHalfAMinute = engine.snapshot.needsPeriodicCheck
    let movesUntilThen = world.windows.moves.count

    // Act: one more check, and then the window can be resized and the user zooms Homebrew and resets it.
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let movesAtTheNextCheck = world.windows.moves.count
    world.windows.stuckWindows = []
    _ = engine.apply(.pid(101), .percent(125))
    _ = engine.apply(.pid(101), .reset)

    // Assert
    #expect(checkedAfterHalfAMinute == false)
    #expect(movesAtTheNextCheck == movesUntilThen)
    #expect(world.windows.frame(of: 41)?.size == CGSize(width: 900, height: 632))
  }

  @Test("An app that does not answer the first question when the tool starts is asked once more right away, and its window has its real size at once")
  func anAppThatDoesNotAnswerTheFirstQuestionIsAskedOnceMore() {
    // Arrange
    let world = worldAfterAQuitAt125(remembering: 100)
    let engine = world.makeEngine()
    world.windows.failNextListings = 1

    // Act
    _ = engine.reapplyRemembered()

    // Assert
    #expect(world.windows.frame(of: 41)?.size == CGSize(width: 900, height: 632))
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A copy whose second look at its windows gets no answer when the tool starts is zoomed from its real size at the start, also when another copy answers")
  func aCopyWhoseSecondLookFailsIsZoomedFromItsRealSizeAtTheStart() {
    // Arrange: the first copy answers the first question about its windows and not the second; the other copy answers.
    let world = worldAfterAQuitAt125(remembering: 125)
    world.launch(secondCopy, window: 42, title: "Casks", frame: CGRect(x: 300, y: 225, width: 800, height: 600))
    let engine = world.makeEngine()
    var looks = 0
    world.windows.beforeListing = {
      looks += 1
      if looks == 2 { world.windows.failNextListings = 1 }
    }

    // Act
    _ = engine.reapplyRemembered()

    // Assert: the zoom's own look at the windows got its answer, so the start zoomed the first copy from the real size
    // on record, and the other copy kept its own size on record, not that one.
    #expect(engine.snapshot.zoom(ofPID: 101)?.appliedPercent == 125)
    #expect(engine.currentJournal.entries.first { $0.windowNumber == 41 }?.realFrame.size == CGSize(width: 900, height: 632))
    #expect(engine.currentJournal.entries.first { $0.windowNumber == 42 }?.realFrame.size == CGSize(width: 800, height: 600))
  }

  @Test("An app that does not answer when the tool starts keeps no record of another app")
  func aSilentAppKeepsNoRecordOfAnotherApp() {
    // Arrange: 125% is remembered for Notes, which does not answer when the tool starts. Homebrew runs with another
    // window than the one that is on record for it.
    let world = worldAfterAQuitAt125(remembering: 100)
    world.windows.windowsByPID[101] = []
    world.launch(
      AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew"), window: 43, title: "Casks",
      frame: CGRect(x: 300, y: 225, width: 800, height: 600))
    world.apps.running.insert(notes, at: 0)
    world.settings.settings.update("com.example.notes", name: "Notes") { $0.step = 125 }
    world.windows.silentPIDs = [200]
    let engine = world.makeEngine()

    // Act
    _ = engine.reapplyRemembered()

    // Assert: every window Homebrew has is there, so the record that matches none is spent.
    #expect(engine.currentJournal.entries.isEmpty)
    #expect(world.windows.frame(of: 43)?.size == CGSize(width: 800, height: 600))
  }

  @Test("A copy that is owed its remembered zoom is not given the percentage that another copy is zoomed to meanwhile")
  func aCopyThatIsOwedItsZoomIsNotGivenAnotherCopysPercentage() {
    // Arrange: 125% is remembered for Homebrew, of which two copies run. The tool starts while the event tap is off.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(secondCopy, window: 42, title: "Casks", frame: CGRect(x: 300, y: 225, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true

    // Act: the user zooms the second copy to 150%, and the next check comes.
    _ = engine.apply(.pid(102), .percent(150))
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: nobody asked for 150% of the first copy, and 125% is no longer what is remembered.
    #expect(engine.snapshot.zoom(ofPID: 100) == nil)
    #expect(engine.snapshot.zoom(ofPID: 102)?.appliedPercent == 150)
    #expect(world.settings.settings.step(for: "sh.brew.app") == 150)
    #expect(engine.snapshot.needsPeriodicCheck == true)
  }

  @Test("A remembered zoom that is refused again when the displays settle is for the percentage that is remembered by then")
  func aSecondRefusalIsForThePercentageRememberedThen() {
    // Arrange: 125% is remembered for Homebrew, of which two copies run. The tool starts while the event tap is off. With
    // the tap on, the user zooms the second copy to 150%. The tap is off again when the displays settle after a change.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(secondCopy, window: 42, title: "Casks", frame: CGRect(x: 300, y: 225, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    _ = engine.apply(.pid(102), .percent(150))
    world.pointer.running = false
    _ = engine.handle(.displaysChanging)
    _ = engine.handle(.displaysSettled)
    let appliedAfterTheChange = engine.snapshot.apps.map(\.appliedPercent)

    // Act: the tap is on, and the next check comes.
    world.pointer.running = true
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: both copies get what is remembered for Homebrew, as they do when the displays settle with the tap on.
    #expect(appliedAfterTheChange == [])
    #expect(engine.snapshot.zoom(ofPID: 100)?.appliedPercent == 150)
    #expect(engine.snapshot.zoom(ofPID: 102)?.appliedPercent == 150)
  }

  @Test("A remembered zoom that is owed is not tried while a window of its app owes the frame that a restore could not give back")
  func anOwedZoomIsNotTriedWhileAWindowOwesItsFrame() {
    // Arrange: 125% is remembered for Homebrew. When the tool starts, the live picture of its level does not come, and the
    // window, moved back, stops answering right after the move: the restore cannot read where it is. The user then
    // moves the window and makes it larger.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    world.windows.beforeMove = { if world.windows.moves.count == 1 { world.windows.movesThenFails = [11] } }
    _ = engine.reapplyRemembered()
    world.windows.beforeMove = nil
    world.presentation.presentError = nil
    let usersFrame = CGRect(x: 240, y: 220, width: 1050, height: 704)
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: usersFrame))
    let movesBefore = world.windows.moves.count

    // Act: the next check.
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: nothing moves the window against the user's hand. Its next zoom by hand puts it back first, as before.
    #expect(world.windows.moves.count == movesBefore)
    #expect(world.windows.frame(of: 11) == usersFrame)
    #expect(engine.snapshot.apps.isEmpty)
  }

  @Test("A remembered zoom is not retried while a closing entry's window is still there")
  func anOwedZoomIsNotRetriedWhileAClosingWindowIsStillThere() {
    // Arrange: a earlier zoom left a valid level, and the journal says the window disappeared.
    // The window server still has it, so nobody may zoom it again as though it were closed.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.journal.journal.entries[0].state = .closing
    world.journal.journal.entries[0].stateSince = world.clock.now
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.moves = []

    // Act: the first check at which an owed retry would run.
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the retry is held back while the window on record is still there.
    #expect(world.windows.moves.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
  }

  @Test("A remembered zoom that is owed is not tried again once a failed try left a window that owes the frame a restore could not give back")
  func anOwedZoomStopsWhenATryLeavesAWindowOwed() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off. With the tap on, at the first
    // check the live picture does not come, and the window, moved back, stops answering right after the move. The user
    // then moves the window and makes it larger.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    world.windows.beforeMove = { if world.windows.moves.count == 1 { world.windows.movesThenFails = [11] } }
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.windows.beforeMove = nil
    world.presentation.presentError = nil
    let usersFrame = CGRect(x: 240, y: 220, width: 1050, height: 704)
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: usersFrame))
    let movesBefore = world.windows.moves.count

    // Act: the next check.
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: nothing moves the window against the user's hand.
    #expect(world.windows.moves.count == movesBefore)
    #expect(world.windows.frame(of: 11) == usersFrame)
    #expect(engine.snapshot.apps.isEmpty)
  }

  @Test("A remembered zoom that is owed is not applied to another app that got the process number of the app that was refused")
  func anOwedZoomIsNotAppliedToAnotherAppWithTheSameNumber() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off. Homebrew quits, and Notes is
    // started with the same process number before Homebrew's end is told. The tap is on again.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.apps.running = []
    world.windows.windowsByPID[100] = []
    let notesWithTheNumber = AppIdentity(pid: 100, bundleID: "com.example.notes", name: "Notes")
    world.launch(notesWithTheNumber, window: 21, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.pointer.running = true

    // Act
    world.clock.advance(2)
    let notices = engine.handle(.tick)

    // Assert: Notes is left alone, and nothing is checked for the zoom that was Homebrew's.
    #expect(notices.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.frame(of: 21) == CGRect(x: 100, y: 100, width: 800, height: 600))
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A remembered zoom that is owed and leaves a window away when its try fails says so, and is not tried again")
  func aFailedTryThatLeavesAWindowAwaySaysSo() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off. With the tap on, at the next
    // check the live picture does not come, and the window refuses once to go back to its frame.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    world.windows.refuseOnce = [fixtureFrame]

    // Act
    world.clock.advance(2)
    let notices = engine.handle(.tick)

    // Assert: the user is told which window is not back, with the way to try again: by a failure that names it, as the
    // interface leaves a restore after a lost picture to its failure. Nothing is tried behind that.
    let told = notices.compactMap { notice -> RestoreReport? in
      if case .failure(let failure) = notice { return failure.restore }
      return nil
    }
    #expect(told.map(\.missing.count) == [1])
    world.presentation.presentError = nil
    world.clock.advance(2)
    let atTheNextCheck = engine.handle(.tick)
    #expect(atTheNextCheck.filter { if case .rezoomed = $0 { return true } else { return false } }.isEmpty)
  }

  @Test("A remembered zoom that is refused when the displays settle and applied when they settle once more is not applied again after its picture fails")
  func aSecondSettleEndsWhatTheFirstOwed() {
    // Arrange: 125% is remembered for Homebrew, which is zoomed. The displays change twice before they settle; they
    // settle a first time while the event tap is off, and a second time with the tap on.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    _ = engine.apply(.pid(100), .percent(125))
    _ = engine.handle(.displaysChanging)
    _ = engine.handle(.displaysChanging)
    world.pointer.running = false
    _ = engine.handle(.displaysSettled)
    world.pointer.running = true
    let atTheSecondSettle = engine.handle(.displaysSettled)

    // Act: the picture of the level fails, so the window goes back. Then the next check comes.
    _ = engine.handle(.captureFailed(LevelKey(realDisplayID: 1, percent: 125)))
    world.clock.advance(2)
    let atTheCheck = engine.handle(.tick)

    // Assert: zoomed once by the second settle, and left at 100% after the failed picture.
    #expect(atTheSecondSettle.filter { if case .rezoomed = $0 { return true } else { return false } }.count == 1)
    #expect(atTheCheck.filter { if case .rezoomed = $0 { return true } else { return false } }.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
  }

  @Test("A remembered zoom that is owed ends when the clock is set back to a moment inside its half minute")
  func anOwedZoomEndsWhenTheClockGoesBackInsideTheHalfMinute() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off. Twenty seconds later the clock
    // is set back to six seconds after the start.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    for _ in 1...10 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }
    world.clock.advance(-14)

    // Act: the next check, and later the tap is on.
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.pointer.running = true
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the half minute cannot be counted any more, so the zoom is not applied.
    #expect(engine.snapshot.apps.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A remembered zoom that is owed to an app that shows no window while it ends is not applied, and ends with the app")
  func anOwedZoomOfAnAppThatShowsNoWindowWhileItEnds() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off. With the tap on, Homebrew is
    // quitting: it is still listed as running, and shows no window.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.windowsByPID[100] = []

    // Act: a check; then Homebrew is gone, and the next check comes.
    world.clock.advance(2)
    let whileItEnds = engine.handle(.tick)
    world.apps.running = []
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: nothing was zoomed or told, and nothing is checked for it any more.
    #expect(whileItEnds.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A remembered zoom that is owed to a process that has ended before its end is told is not applied, and nothing is checked for it")
  func anOwedZoomOfAnEndedProcessEnds() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off. Homebrew quits, and its end
    // is not told yet. The tap is on again.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.apps.running = []
    world.windows.windowsByPID[100] = []
    world.pointer.running = true

    // Act
    world.clock.advance(2)
    let notices = engine.handle(.tick)

    // Assert
    #expect(notices.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A remembered zoom that is owed ends half a minute after its refusal also when the clock is set back meanwhile")
  func anOwedZoomEndsWhenTheClockGoesBack() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off, and the clock is set back an
    // hour. The tap stays off for a minute.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.clock.advance(-3600)
    for _ in 1...30 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }

    // Act: the tap is on, and the next check comes.
    world.pointer.running = true
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert
    #expect(engine.snapshot.apps.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A remembered zoom that is owed leaves the zoom to the wait of a launch that is told late, which zooms the window from the size the user gave it")
  func anOwedZoomLeavesTheZoomToALaunchThatIsToldLate() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off and finds Homebrew running
    // before its launch is told; the launch is told a moment later. The tap is on again. At the next check Homebrew does
    // not answer the launch's first question; a zoom tried at that check would lose its picture, and the window's move
    // back would get no answer.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    _ = engine.handle(.appLaunched(homebrew))
    world.pointer.running = true
    world.windows.failNextListings = 1
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    var movesSeen = 0
    world.windows.beforeMove = {
      movesSeen += 1
      if movesSeen == 2 { world.windows.movesThenFails = [11] }
    }
    world.clock.advance(2)
    let atTheFirstCheck = engine.handle(.tick)
    world.presentation.presentError = nil
    world.windows.beforeMove = nil

    // Act: the user makes the window larger, and the next check comes.
    let resized = CGRect(x: 220, y: 225, width: 1000, height: 700)
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: resized))
    world.clock.advance(2)
    let atTheSecondCheck = engine.handle(.tick)

    // Assert: nothing was tried at the first check. The launch's wait zooms the window from the size the user gave it, and
    // tells of the zoom once.
    #expect(atTheFirstCheck.isEmpty)
    #expect(atTheSecondCheck.filter { if case .rezoomed = $0 { return true } else { return false } }.count == 1)
    #expect(engine.currentJournal.entries.first { $0.windowNumber == 11 }?.realFrame == resized)
  }

  @Test("A zoomed window resized while its state folder is away keeps the new size on record")
  func aZoomedWindowResizedWhileItsStateFolderIsAwayKeepsTheNewSizeOnRecord() {
    // Arrange: Homebrew is zoomed. The state volume goes away before the user resizes the window.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.journal.folderGone = true
    let resized = CGRect(x: 10176, y: 2184, width: 800, height: 552)
    world.windows.replace(WindowInfo(id: 11, pid: 100, title: "Main", frame: resized))

    // Act: a check passes while the folder is away, and Homebrew quits before it returns.
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))

    // Assert: the outage must not freeze the recovery record at the pre-resize size.
    #expect(engine.currentJournal.entries.first { $0.windowNumber == 11 }?.realFrame.size == CGSize(width: 1000, height: 690))
  }

  @Test("A remembered zoom that is owed ends when the wait of a launch that is told late meets a lasting refusal: the window goes out and back once")
  func aLastingRefusalAtALateLaunchEndsTheOwedZoom() {
    // Arrange: 125% is remembered for Homebrew, whose window is too large to shrink. The tool starts while the event tap
    // is off and finds Homebrew running before its launch is told; the launch is told a moment later. The tap is on again.
    let large = CGRect(x: 10, y: 50, width: 1700, height: 1000)
    let world = World()
    world.launch(homebrew, window: 11, frame: large)
    world.windows.minimumSizes[11] = large.size
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    _ = engine.handle(.appLaunched(homebrew))
    world.pointer.running = true

    // Act: two checks.
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: one try, whose window went out and back once; it is where it was, and nothing is checked for it any more.
    #expect(world.presentation.covers.count == 1)
    #expect(world.windows.moves.count == 2)
    #expect(world.windows.frame(of: 11) == large)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A remembered zoom that is owed is not applied to another app that gets the process number while the windows are listed")
  func anOwedZoomIsNotAppliedToAnAppThatGetsTheNumberWhileListed() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off. The tap is on again; at the
    // next check, while Homebrew's windows are listed, Homebrew quits and Notes is started with its process number.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    let notesWithTheNumber = AppIdentity(pid: 100, bundleID: "com.example.notes", name: "Notes")
    let notesFrame = CGRect(x: 100, y: 100, width: 1000, height: 700)
    world.windows.beforeListing = {
      world.windows.beforeListing = nil
      world.apps.running = []
      world.windows.windowsByPID[100] = []
      world.launch(notesWithTheNumber, window: 42, frame: notesFrame)
    }

    // Act
    world.clock.advance(2)
    let notices = engine.handle(.tick)

    // Assert: Notes' window is where it was, nothing is zoomed or recorded, and nothing is checked for Homebrew's zoom.
    #expect(notices.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.frame(of: 42) == notesFrame)
    #expect(engine.currentJournal.entries.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A remembered zoom that is owed holds nothing for a later window when the window it was tried for closes during the try")
  func anOwedZoomHoldsNothingWhenItsWindowClosesDuringTheTry() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off. With the tap on, at the next
    // check, Homebrew's only window closes as it is being moved.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.beforeMove = {
      world.windows.beforeMove = nil
      world.windows.windowsByPID[100] = []
    }
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)

    // Act: the checks of the half minute pass, and at second 40 Homebrew opens a new window.
    for _ in 0..<15 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }
    world.clock.advance(8)
    let later = CGRect(x: 100, y: 100, width: 1000, height: 700)
    world.launch(homebrew, window: 12, frame: later)
    let whenItOpens = engine.handle(.windowsChanged(pid: 100))

    // Assert: nothing was zoomed or told, the new window keeps its size, and nothing is checked any more.
    #expect(atTheTry.isEmpty)
    #expect(whenItOpens.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.frame(of: 12) == later)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A remembered zoom that is owed holds nothing for a later window when both its windows close during the try, one after its move")
  func anOwedZoomHoldsNothingWhenEveryWindowClosesAfterAMove() {
    // Arrange: 125% is remembered for Homebrew, which has two windows. The tool starts while the event tap is off. With
    // the tap on, at the next check, both windows close as the second one is being moved, after the first one took its move.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    var movesSeen = 0
    world.windows.beforeMove = {
      movesSeen += 1
      if movesSeen == 2 { world.windows.windowsByPID[100] = [] }
    }
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    world.windows.beforeMove = nil

    // Act: the checks of the half minute pass, and at second 40 Homebrew opens a new window.
    for _ in 0..<15 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }
    world.clock.advance(8)
    let later = CGRect(x: 100, y: 100, width: 1000, height: 700)
    world.launch(homebrew, window: 13, frame: later)
    let whenItOpens = engine.handle(.windowsChanged(pid: 100))

    // Assert: nothing was zoomed or told, the new window keeps its size, the closed windows left nothing on record and
    // no display, and nothing is checked any more.
    #expect(atTheTry.isEmpty)
    #expect(whenItOpens.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.frame(of: 13) == later)
    #expect(engine.currentJournal.entries.isEmpty)
    #expect(engine.snapshot.levels.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("An owed zoom whose window closes after its move while another window stays zooms the app, and the closed window's entry ends")
  func anOwedZoomGoesThroughWhenOnlyOneOfItsWindowsCloses() {
    // Arrange: 125% is remembered for Homebrew, which has two windows. The tool starts while the event tap is off. With
    // the tap on, at the next check, the first window closes as the second one is being moved, after it took its move.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    var movesSeen = 0
    world.windows.beforeMove = {
      movesSeen += 1
      if movesSeen == 2 { world.windows.windowsByPID[100]?.removeAll { $0.id == 11 } }
    }

    // Act: the try, and the checks of the next few seconds.
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    world.windows.beforeMove = nil
    for _ in 0..<3 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }

    // Assert: the zoom is told of once, Homebrew is at 125%, and only the window that stayed is on record.
    #expect(atTheTry.count == 1)
    #expect(engine.snapshot.zoom(ofPID: 100)?.appliedPercent == 125)
    #expect(engine.currentJournal.entries.map(\.windowNumber) == [12])
  }

  @Test("The windows of an owed zoom that close while their app stops answering after a move leave nothing on record as away")
  func anOwedZoomLeavesNoWindowAwayWhenItsWindowsCloseWhileTheAppIsSilentAfterAMove() {
    // Arrange: 125% is remembered for Homebrew, which has two windows. The tool starts while the event tap is off. With
    // the tap on, at the next check, both windows close and Homebrew stops answering as the second one is being moved,
    // after the first one took its move.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    var movesSeen = 0
    world.windows.beforeMove = {
      movesSeen += 1
      if movesSeen == 2 {
        world.windows.windowsByPID[100] = []
        world.windows.silentPIDs = [100]
      }
    }

    // Act: the try; then Homebrew answers again, and the checks of the half minute pass.
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    world.windows.beforeMove = nil
    let awayAfterTheTry = engine.snapshot.hasUnresolvedWindows
    world.windows.silentPIDs = []
    for _ in 0..<16 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }

    // Assert: nothing was told or named as away; once the app answers, the closed windows' entries and their display are
    // gone, and nothing is left to check.
    #expect(atTheTry.isEmpty)
    #expect(awayAfterTheTry == false)
    #expect(engine.currentJournal.entries.isEmpty)
    #expect(engine.snapshot.levels.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A window that took the move of an owed zoom keeps its real size on record when its app quits before the zoom is done")
  func anAppThatQuitsDuringAnOwedZoomKeepsItsRealSizeOnRecord() {
    // Arrange: 125% is remembered for Homebrew, which has two windows. The tool starts while the event tap is off. With
    // the tap on, at the next check, Homebrew quits as its second window is being moved, after the first one took its
    // move and the size of the zoom.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    var movesSeen = 0
    var savedSize: CGSize?
    world.windows.beforeMove = {
      movesSeen += 1
      if movesSeen == 2 {
        savedSize = world.windows.frame(of: 11)?.size
        world.windows.windowsByPID[100] = []
      }
    }
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.windows.beforeMove = nil
    world.apps.running = []

    // Act: its end is told, and it is launched again with its first window at the size it saved. Its remembered zoom
    // comes back, and the user resets it.
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(origin: CGPoint(x: 220, y: 225), size: savedSize ?? .zero))
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let percentAfterTheLaunch = engine.snapshot.zoom(ofPID: 101)?.appliedPercent
    _ = engine.apply(.frontmost, .reset)

    // Assert: it quit with the shrunken size; the launch zoomed it from its real size, which the reset gives back.
    #expect(savedSize == CGSize(width: 720, height: 505))
    #expect(percentAfterTheLaunch == 125)
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 900, height: 632))
  }

  @Test("A window whose only move was accepted before its answer was lost keeps its real size when its app quits")
  func aWindowWhoseOnlyMoveWasAcceptedBeforeItsAnswerWasLostKeepsItsRealSize() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off. With the tap on,
    // the retry moves the window to 720 by 505; the move reaches it, and the answer never comes as Homebrew quits.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.movesThenFails = [11]
    var savedSize: CGSize?
    world.windows.afterMove = {
      world.windows.afterMove = nil
      savedSize = world.windows.frame(of: 11)?.size
      world.windows.windowsByPID[100] = []
      world.windows.silentPIDs = [100]
    }
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.windows.silentPIDs = []
    world.apps.running = []

    // Act: its end is told within the grace, and Homebrew comes back with the size it saved.
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(origin: CGPoint(x: 220, y: 225), size: savedSize ?? .zero))
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the move reached the window, so the size it saved was the shrunken one; its real size comes back.
    #expect(savedSize == CGSize(width: 720, height: 505))
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 900, height: 632))
  }

  @Test("A window whose unanswered move was clamped keeps its real size when its app quits")
  func aWindowWhoseUnansweredMoveWasClampedKeepsItsRealSize() {
    // Arrange: the window takes the forward move but clamps it to its minimum size, and the answer never comes.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.windows.minimumSizes[11] = CGSize(width: 900, height: 600)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.movesThenFails = [11]
    var savedSize: CGSize?
    world.windows.afterMove = {
      world.windows.afterMove = nil
      savedSize = world.windows.frame(of: 11)?.size
      world.windows.windowsByPID[100] = []
      world.windows.silentPIDs = [100]
    }
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.windows.silentPIDs = []
    world.apps.running = []

    // Act: Homebrew ends within the grace and comes back with the clamped size it saved.
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(origin: CGPoint(x: 220, y: 225), size: savedSize ?? .zero))
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the uncertain closing record still recognizes the clamped size and gives the real size back.
    #expect(savedSize == CGSize(width: 900, height: 600))
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 900, height: 632))
  }

  @Test("A window gone after taking a retry's move keeps its real size when its app quits")
  func aWindowGoneAfterTakingARetryMoveKeepsItsRealSize() {
    // Arrange: the window was there when the retry checked it, takes the forward move, and is gone before the answer.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.takesThenGone = [11]
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.apps.running = []

    // Act: Homebrew ends within the grace and comes back with the size it saved after the move.
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the forward move may have reached the window, so its real size is kept for the relaunch.
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 900, height: 632))
  }

  @Test("A window that took the move of an owed zoom keeps its real size on record when its app quits while the zoom fails")
  func anAppThatQuitsWhileAnOwedZoomFailsKeepsItsRealSizeOnRecord() {
    // Arrange: 125% is remembered for Homebrew, which has two windows. The tool starts while the event tap is off. With
    // the tap on, at the next check, the first window takes its move and the size of the zoom; the second takes its move
    // and the answer never comes, as Homebrew quits, and when the step looks, the window server shows neither window.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.movesThenFails = [12]
    var movesSeen = 0
    var savedSize: CGSize?
    world.windows.afterMove = {
      movesSeen += 1
      if movesSeen == 2 {
        savedSize = world.windows.frame(of: 11)?.size
        world.windows.windowsByPID[100] = []
        world.windows.silentPIDs = [100]
      }
    }
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    world.windows.afterMove = nil
    world.windows.silentPIDs = []
    world.apps.running = []

    // Act: its end is told within the grace, and it is launched again with its first window at the size it saved. Its
    // remembered zoom comes back, and the user resets it.
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(origin: CGPoint(x: 220, y: 225), size: savedSize ?? .zero))
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the failed try named no window as away; the window quit with the shrunken size, and its real size came
    // back from the record.
    #expect(atTheTry.isEmpty)
    #expect(savedSize == CGSize(width: 720, height: 505))
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 900, height: 632))
  }

  // Value: protects=a window that refused its move in an owed zoom and then closed leaves no record, so a relaunched window of the same size keeps the place its user gave it;
  // fails_when=a read-back that shows the window where it was is kept as a move, and the window is kept as closed, becomes a record and moves another window on relaunch;
  // why_new=the closing tests move the window before it closes; none lets it refuse the move, stay where it was, and close while the step fails; seam=none;
  // no_claim=what a real app does as it refuses a frame and quits (FakeWindows.stuckWindows, beforeMove and movesThenFails stand in; unit only)
  @Test("A window that refused the move of an owed zoom and closed leaves no record that would move another window of its size on relaunch")
  func aWindowThatRefusedAnOwedZoomAndClosedLeavesNoRecord() {
    // Arrange: 125% is remembered for Homebrew, which has two windows. The tool starts while the event tap is off. With
    // the tap on, at the next check, the first window stays where it is when it is asked to move; then it closes, and the
    // second takes its move and the answer never comes. Homebrew quits within the grace and is launched again with one
    // window of the first window's size, which its user has put at (350, 200).
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.stuckWindows = [11]
    world.windows.beforeMove = {
      // The first window was asked and stayed: this is the move of the second.
      guard world.windows.moves.count == 1 else { return }
      world.windows.beforeMove = nil
      world.windows.windowsByPID[100]?.removeAll { $0.id == 11 }
      world.windows.movesThenFails = [12]
    }
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.windows.stuckWindows = []
    let entriesOfTheFirstWindow = engine.currentJournal.entries.filter { $0.windowNumber == 11 }.count
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let recordsAtTheEnd = engine.currentJournal.entries.filter { $0.state == .record }.count
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 350, y: 200, width: 900, height: 632))

    // Act: the relaunch, the check after it, at which the remembered zoom comes back, and a reset.
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the window that never moved is not kept, its app leaves no record, and the relaunched window is back
    // where its user put it, not at the first window's old place.
    #expect(entriesOfTheFirstWindow == 0)
    #expect(recordsAtTheEnd == 0)
    #expect(world.windows.frame(of: 31) == CGRect(x: 350, y: 200, width: 900, height: 632))
  }

  // Value: protects=a window whose move back gets no answer and that then closes leaves no record of an earlier frame, so another window of that size is not resized;
  // fails_when=a move that went out without an answer keeps the frame of the move before it, and the window is kept as closed with a size it no longer had;
  // why_new=the closing tests read back every move of the closed window, or lose the answer to its only move; none loses the answer to a later move; seam=none;
  // no_claim=what a real app does as it quits during a move (FakeWindows.afterMove and movesThenFails stand in; unit only)
  @Test("A window whose move back gets no answer and that then closes leaves no record that would resize another window at the next launch")
  func aWindowWhoseMoveBackIsNotAnsweredLeavesNoRecordOfItsEarlierFrame() {
    // Arrange: 150% is remembered for Homebrew, whose window will not be smaller than 1152 by 732, so the pass at 150% is
    // moved back. The tool starts while the event tap is off. With the tap on, at the next check, the window takes 1152 by
    // 732 on the level; its move back reaches 1200 by 800, and then the answer never comes, as Homebrew quits.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 150 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.beforeMove = {
      // The move onto the level is done: this is the move back, and its answer will not come.
      guard world.windows.moves.count == 1 else { return }
      world.windows.beforeMove = nil
      world.windows.movesThenFails = [11]
      world.windows.afterMove = {
        world.windows.afterMove = nil
        world.windows.windowsByPID[100] = []
      }
    }
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let entriesAfterTheTry = engine.currentJournal.entries.count
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let recordsAtTheEnd = engine.currentJournal.entries.filter { $0.state == .record }.count
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 350, y: 200, width: 1152, height: 732))

    // Act: the relaunch, the check after it, at which the remembered zoom comes back, and a reset.
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the window whose last move had no answer is not kept, its app leaves no record, and the relaunched window
    // of 1152 by 732 keeps its size.
    #expect(entriesAfterTheTry == 0)
    #expect(recordsAtTheEnd == 0)
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 1152, height: 732))
  }

  // Value: protects=of two windows of a refused first pass that close, the one whose move back landed elsewhere is on record; the one whose move back got no answer is on none;
  // fails_when=a move back with no answer clears the frames of other windows, or of the wrong one: the window that did answer is on none, or the one that did not is kept;
  // why_new=the move back tests close one window; none moves two back with the answer lost to the second, while the first holds a frame; seam=none;
  // no_claim=what a real app does as it changes its smallest sizes and quits (FakeWindows.minimumSizes, afterMove, movesThenFails stand in; unit only)
  @Test("A window whose move back got no answer is not kept on record beside one whose move back landed elsewhere and that closed with it")
  func aWindowWhoseMoveBackGotNoAnswerIsNotKeptBesideOneWhoseMoveBackLandedElsewhere() {
    // Arrange: 150% is remembered for Homebrew, which has two windows; the second will not be smaller than 1152 by 732, so
    // that the first pass at 150% is moved back. The tool starts while the event tap is off. With the tap on, at the next
    // check, both windows take their move onto the level. As the first is moved back, it will no longer be smaller than
    // 1300 by 900, so it stays at that size; the move back of the second goes out, and the answer never comes, as Homebrew
    // quits and both windows close.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.launch(homebrew, window: 12, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.windows.minimumSizes[12] = CGSize(width: 1152, height: 732)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 150 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.beforeMove = {
      // The two moves onto the level are done: the next move is the first of the way back.
      guard world.windows.moves.count == 2 else { return }
      world.windows.beforeMove = nil
      world.windows.minimumSizes[11] = CGSize(width: 1300, height: 900)
      world.windows.movesThenFails = [12]
      world.windows.afterMove = {
        // The move back of the second window is the fourth move: it goes out, both windows close, and no answer comes.
        guard world.windows.moves.count == 4 else { return }
        world.windows.afterMove = nil
        world.windows.windowsByPID[100] = []
      }
    }

    // Act: the check at which the zoom is tried.
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)

    // Assert: nothing is told. The first window is on record as one that closed, at 150% and with the frame it holds after
    // its move back (1300 by 900 at its old corner), the size its app saves as it quits; the second is on none, as where it
    // was when it closed is not known.
    let entries = engine.currentJournal.entries
    #expect(atTheTry.isEmpty)
    #expect(entries.map(\.windowNumber) == [11])
    #expect(entries.map(\.state) == [.closing])
    #expect(entries.map(\.percent) == [150])
    #expect(entries.compactMap(\.zoomedFrame) == [CGRect(x: 300, y: 200, width: 1300, height: 900)])
  }

  // Value: protects=a window that answered the probe of a size hint and closed while its next move had no answer leaves no record of the probe's frame;
  // fails_when=a move of the pass that went out without an answer keeps the probe's frame, and the window is kept as closed with a size it may no longer have;
  // why_new=the probe tests let the window refuse the probe or take it as its only move; none loses the answer to the move that follows the probe; seam=none;
  // no_claim=what a real app does as it quits during a move (FakeWindows hooks stand in; unit only)
  @Test("A window that answered the probe of a size hint and closed while its next move had no answer leaves no record of the probe's frame")
  func aWindowWhoseMoveAfterTheProbeIsNotAnsweredLeavesNoRecordOfTheProbe() {
    // Arrange: a window over the whole usable area, 1728 by 1084, that would not be smaller than 1152 by 732: 148% for
    // 150%, then a reset. 150% is remembered again, and the tool starts while the event tap is off. With the tap on, at
    // the next check, the pass at 148% asks the window for less than that height first, and it answers with 1168 by 732; the
    // level's own size is the next move, which reaches the window, and then the answer never comes, as Homebrew quits.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 0, y: 33, width: 1728, height: 1084))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    engine.updateSettings { $0.update("sh.brew.app", name: "Homebrew") { $0.step = 150 } }
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    let movesBeforeTheTry = world.windows.moves.count
    var probeAnswer: CGSize?
    world.windows.beforeMove = {
      // The probe is done: this is the move to the level's size, and its answer will not come.
      guard world.windows.moves.count == movesBeforeTheTry + 1 else { return }
      world.windows.beforeMove = nil
      probeAnswer = world.windows.frame(of: 11)?.size
      world.windows.movesThenFails = [11]
      world.windows.afterMove = {
        world.windows.afterMove = nil
        world.windows.windowsByPID[100] = []
      }
    }
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let entriesAfterTheTry = engine.currentJournal.entries.count
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let recordsAtTheEnd = engine.currentJournal.entries.filter { $0.state == .record }.count

    // Act: Homebrew is launched again with one window of the probe's size, and the next check comes.
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 350, y: 200, width: 1168, height: 732))
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the probe answered with 1168 by 732; the window whose next move had no answer is not kept, its app leaves no
    // record, and the relaunched window keeps its size and place.
    #expect(probeAnswer == CGSize(width: 1168, height: 732))
    #expect(entriesAfterTheTry == 0)
    #expect(recordsAtTheEnd == 0)
    #expect(world.windows.frame(of: 31) == CGRect(x: 350, y: 200, width: 1168, height: 732))
  }

  // Value: protects=a window that took the probe of a size hint as its placement and closed while another window's move got no answer is on record and gets its real size back;
  // fails_when=the probe's answer is not kept: the window is on none, and a window of its saved size is not given its real size at the app's next launch;
  // why_new=the closing tests lose the answer to the window's own next move or put it back; none lets it take the probe, close, and wait for another window's failure; seam=none;
  // no_claim=what a real app does as it quits during a move (FakeWindows.afterMove and movesThenFails stand in; unit only)
  @Test("A window that took the probe of a size hint and closed while another window's move got no answer is on record and gets its real size back")
  func aWindowThatTookTheProbeAndClosedWhileAnotherWindowFailedIsOnRecordWithTheProbesFrame() {
    // Arrange: a window of 1200 by 800 that would not be smaller than 1152 by 732: 148% for 150%, then a reset. Homebrew has
    // a second window, of 800 by 600, with no such limit. 150% is remembered again, and the tool starts while the event tap
    // is off. With the tap on, at the next check, the pass at 148% asks the first window for less than its remembered size,
    // which is the size of the level: it answers with 1152 by 732 and closes. The move of the second window, which comes
    // next, gets no answer. Homebrew quits within the grace and is launched again with one window of 1152 by 732, which its
    // user has put at (350, 200).
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    engine.updateSettings { $0.update("sh.brew.app", name: "Homebrew") { $0.step = 150 } }
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    let movesBeforeTheTry = world.windows.moves.count
    world.windows.afterMove = {
      // The probe of the first window is done: it closes, and the move of the second will get no answer.
      guard world.windows.moves.count == movesBeforeTheTry + 1 else { return }
      world.windows.afterMove = nil
      world.windows.windowsByPID[100]?.removeAll { $0.id == 11 }
      world.windows.movesThenFails = [12]
    }
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    let entriesAfterTheTry = engine.currentJournal.entries
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 350, y: 200, width: 1152, height: 732))

    // Act: the relaunch, the check after it, at which the remembered zoom comes back, and a reset.
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the first window is on record as one that closed, at the hinted 148% and with the size the probe gave it,
    // which its app saves as it quits; the second, which was put back, is on none; the relaunched window of that size is
    // given its real size back.
    #expect(atTheTry.isEmpty)
    #expect(entriesAfterTheTry.map(\.windowNumber) == [11])
    #expect(entriesAfterTheTry.map(\.state) == [.closing])
    #expect(entriesAfterTheTry.map(\.percent) == [148])
    #expect(entriesAfterTheTry.compactMap { $0.zoomedFrame?.size } == [CGSize(width: 1152, height: 732)])
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 1200, height: 800))
  }

  // Value: protects=a window that answered the probe of a size hint and was found gone at its placement, while another window's move got no answer, leaves no record of the probe's frame;
  // fails_when=the frame of the window's probe outlives its placement that ended in "gone", and the window is kept as closed with a size it may no longer have had;
  // why_new=the probe tests close the window before the probe, or lose the answer to its own next move; none finds it gone at its placement and fails on another window; seam=none;
  // no_claim=whether a real window took its placement before it closed (FakeWindows throws "gone" before a move; unit only)
  @Test("A window that answered the probe of a size hint and was found gone at its placement while another window failed leaves no record of the probe")
  func aWindowFoundGoneAfterItsProbeLeavesNoRecordOfTheProbe() {
    // Arrange: a window over the whole usable area, 1728 by 1084, that would not be smaller than 1152 by 732: 148% for
    // 150%, then a reset. Homebrew has a second window, of 800 by 600. 150% is remembered again, and the tool starts
    // while the event tap is off. With the tap on, at the next check, the pass at 148% asks the first window for less
    // than that height first, and it answers; the window is gone before its placement, and the move of the second
    // window, which comes next, gets no answer. Homebrew quits within the grace and is launched again with one window of
    // the probe's size, which its user has put at (350, 200).
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 0, y: 33, width: 1728, height: 1084))
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    engine.updateSettings { $0.update("sh.brew.app", name: "Homebrew") { $0.step = 150 } }
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    let movesBeforeTheTry = world.windows.moves.count
    var probeAnswer: CGSize?
    world.windows.beforeMove = {
      // The probe of the first window is done: it is gone before its placement, and the second window's move will get no answer.
      guard world.windows.moves.count == movesBeforeTheTry + 1 else { return }
      world.windows.beforeMove = nil
      probeAnswer = world.windows.frame(of: 11)?.size
      world.windows.windowsByPID[100]?.removeAll { $0.id == 11 }
      world.windows.movesThenFails = [12]
    }
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    let firstWindowAfterTheTry = engine.currentJournal.entries.filter { $0.windowNumber == 11 }.count
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 350, y: 200, width: 1168, height: 732))

    // Act: the relaunch, the check after it, at which the remembered zoom comes back, and a reset.
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the probe answered with 1168 by 732; the window found gone at its placement is not kept, and the relaunched
    // window of the probe's size keeps its size and place.
    #expect(probeAnswer == CGSize(width: 1168, height: 732))
    #expect(atTheTry.isEmpty)
    #expect(firstWindowAfterTheTry == 0)
    #expect(world.windows.frame(of: 31) == CGRect(x: 350, y: 200, width: 1168, height: 732))
  }

  // Value: protects=a window of an owed zoom that sat on another app's level, took the try's move to where it already was and closed, leaves no record that would enlarge a window at its app's next launch;
  // fails_when=the try's commit of windows that all closed keeps each as closed with its read-back, also one that moved nowhere;
  // why_new=the closing tests of a retry move each window away from where it was; none has a window that sits on a level already; seam=none;
  // no_claim=how a real app places a window on a virtual display (FakeWindows stands in; unit only)
  @Test("A window of an owed zoom that sat on another app's level and closed as the try moved it to where it was leaves no record")
  func aWindowOnAnotherAppsLevelThatClosedAtTheTryLeavesNoRecord() {
    // Arrange: Homebrew is at 125%. Notes, for which 125% is remembered, has a window of 640 by 480 on Homebrew's level,
    // and is refused at the start while the event tap is off. With the tap on, at the next check, the try moves the window
    // to where it is, and it closes. Notes quits within the grace and is launched again with one window of 640 by 480,
    // which its user has put at (300, 200).
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    engine.updateSettings { $0.update("com.example.notes", name: "Notes") { $0.step = 125 } }
    world.launch(notes, window: 21, frame: CGRect(x: 10500, y: 2300, width: 640, height: 480))
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    let movesBeforeTheTry = world.windows.moves.count
    world.windows.afterMove = {
      // The try's move of Notes' window is done: the window closes.
      guard world.windows.moves.last?.0 == 21 else { return }
      world.windows.afterMove = nil
      world.windows.windowsByPID[200] = []
    }
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    let movesOfTheTry = world.windows.moves.dropFirst(movesBeforeTheTry).map(\.1)
    let notesAfterTheTry = engine.currentJournal.entries.filter { $0.pid == 200 }.count
    world.apps.running.removeAll { $0 == notes }
    _ = engine.handle(.appTerminated(pid: 200))
    let relaunched = AppIdentity(pid: 201, bundleID: "com.example.notes", name: "Notes")
    world.launch(relaunched, window: 41, frame: CGRect(x: 300, y: 200, width: 640, height: 480))

    // Act: the relaunch, the check after it, at which the remembered zoom comes back, and a reset.
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the try moved the window to where it was; nothing is told, Notes keeps no entry, and the relaunched window
    // keeps its size and place.
    #expect(movesOfTheTry == [CGRect(x: 10500, y: 2300, width: 640, height: 480)])
    #expect(atTheTry.isEmpty)
    #expect(notesAfterTheTry == 0)
    #expect(world.windows.frame(of: 41) == CGRect(x: 300, y: 200, width: 640, height: 480))
  }

  // Value: protects=of two windows of an owed zoom that closed at the try, the one that moved keeps its real size on record and the one that moved nowhere keeps none;
  // fails_when=the try's commit of windows that all closed decides for all at once: the window on the level is kept as closed, or the window that moved is dropped;
  // why_new=the closing tests of a retry have one window, or windows that all moved; none closes a window that moved beside one that did not; seam=none;
  // no_claim=how a real app places a window on a virtual display (FakeWindows stands in; unit only)
  @Test("Of two windows of an owed zoom that closed at the try, the one that moved keeps its real size on record and the one that sat on the level keeps none")
  func ofTwoWindowsThatClosedAtTheTryOnlyTheOneThatMovedKeepsItsRealSizeOnRecord() {
    // Arrange: Homebrew is at 125%. Notes, for which 125% is remembered, has a window of 600 by 400 on Homebrew's level and
    // one of 800 by 600 on the display, and is refused at the start while the event tap is off. With the tap on, at the next
    // check, the try moves the first window to where it is and the second onto the level, and both close. Notes quits within
    // the grace and is launched again with a window of the second one's size on the level, which its user has put at
    // (350, 200), and one of the first one's size at (300, 600).
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    engine.updateSettings { $0.update("com.example.notes", name: "Notes") { $0.step = 125 } }
    world.launch(notes, window: 21, frame: CGRect(x: 10500, y: 2300, width: 600, height: 400))
    world.launch(notes, window: 22, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.afterMove = {
      // The try's move of the second window is done: both windows close.
      guard world.windows.moves.last?.0 == 22 else { return }
      world.windows.afterMove = nil
      world.windows.windowsByPID[200] = []
    }
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    let notesAfterTheTry = engine.currentJournal.entries.filter { $0.pid == 200 }.map(\.windowNumber)
    world.apps.running.removeAll { $0 == notes }
    _ = engine.handle(.appTerminated(pid: 200))
    let relaunched = AppIdentity(pid: 201, bundleID: "com.example.notes", name: "Notes")
    world.launch(relaunched, window: 41, frame: CGRect(x: 350, y: 200, width: 640, height: 480))
    world.launch(relaunched, window: 42, frame: CGRect(x: 300, y: 600, width: 600, height: 400))

    // Act: the relaunch, the check after it, at which the remembered zoom comes back, and a reset.
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: nothing is told, and only the window that moved is on record. The relaunched window of its size got its real
    // size back, and the one of the other's size keeps its size and place.
    #expect(atTheTry.isEmpty)
    #expect(notesAfterTheTry == [22])
    #expect(world.windows.frame(of: 41)?.size == CGSize(width: 800, height: 600))
    #expect(world.windows.frame(of: 42) == CGRect(x: 300, y: 600, width: 600, height: 400))
  }

  // Value: protects=a window that never moved is not recorded when its answer is lost during a rollback's no-op move;
  // fails_when=the rollback treats "gone after move" as uncertain even though the window was still where it was before the step;
  // why_new=the no-op closing tests answer the move before the window closes, and the unanswered-move tests move the window for real; seam=none;
  // no_claim=how a real app places a window on a virtual display (FakeWindows stands in; unit only)
  @Test("A window closed during a rollback's no-op move keeps no record")
  func aWindowClosedDuringARollbacksNoOpMoveKeepsNoRecord() {
    // Arrange: Homebrew is at 125%. Notes, for which 125% is remembered, has two windows already on Homebrew's level.
    // The retry moves the first nowhere, the second stops answering, and the way back moves the first nowhere again.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    engine.updateSettings { $0.update("com.example.notes", name: "Notes") { $0.step = 125 } }
    world.launch(notes, window: 21, frame: CGRect(x: 10300, y: 2260, width: 400, height: 300))
    world.launch(notes, window: 22, frame: CGRect(x: 10420, y: 2260, width: 400, height: 480))
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.movesThenFails = [22]
    let movesBeforeTheTry = world.windows.moves.count
    world.windows.beforeMove = {
      // The way back starts with the first window: it closes after a move to where it already was.
      guard world.windows.moves.count == movesBeforeTheTry + 2 else { return }
      world.windows.beforeMove = nil
      world.windows.takesThenGone = [21]
    }

    // Act: the retry fails at the second window, and the first closes during the way back.
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the first window never moved, so nothing about it is kept.
    #expect(
      world.windows.moves.dropFirst(movesBeforeTheTry).map { $0.1 } == [
        CGRect(x: 10300, y: 2260, width: 400, height: 300),
        CGRect(x: 10420, y: 2260, width: 400, height: 480),
        CGRect(x: 10300, y: 2260, width: 400, height: 300),
        CGRect(x: 10420, y: 2260, width: 400, height: 480),
      ])
    #expect(engine.currentJournal.entries.contains { $0.pid == 200 && $0.windowNumber == 21 } == false)
  }

  // Value: protects=a window of an owed zoom that took its move and closed during a slow step keeps its real size on record when its app quits within the grace after the commit;
  // fails_when=the grace of a window kept as closed is counted from the step's record written ahead of the moves, and the first check after a slow step drops it before the app ends;
  // why_new=the closing tests keep the clock still inside a step; none lets the step take longer than the grace; seam=none;
  // no_claim=how long a real step takes (FakeClock moved inside the step stands in; unit only)
  @Test("A window of an owed zoom that took its move and closed during a slow step keeps its real size when its app quits within the grace after the commit")
  func theGraceOfAClosedWindowOfAnOwedZoomStartsAtTheCommit() {
    // Arrange: 125% is remembered for Homebrew, which has two windows, and the tool starts while the event tap is off.
    // With the tap on, at the next check, the first window takes its move; then the step has taken four seconds, and both
    // windows are gone before the second one's move.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    let movesBeforeTheTry = world.windows.moves.count
    world.windows.beforeMove = {
      // The first window's move is done: the step has been slow, and both windows close.
      guard world.windows.moves.count == movesBeforeTheTry + 1 else { return }
      world.windows.beforeMove = nil
      world.clock.advance(4)
      world.windows.windowsByPID[100] = []
    }
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let zoomedSize = world.windows.moves.dropFirst(movesBeforeTheTry).first?.1.size

    // Act: the check two seconds after the commit, Homebrew's end a second later, its relaunch with one window of the size
    // the first window had, the check after it, at which the remembered zoom comes back, and a reset.
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let recordsAfterTheCheck = engine.currentJournal.entries.filter { $0.state == .closing }.count
    world.clock.advance(1)
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 350, y: 200, width: 720, height: 505))
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the first window's move gave it 720 by 505; it was still on record as closed two seconds after the commit,
    // and the relaunched window of that size got its real size back.
    #expect(zoomedSize == CGSize(width: 720, height: 505))
    #expect(recordsAfterTheCheck == 1)
    #expect(world.windows.frame(of: 31)?.size == CGSize(width: 900, height: 632))
  }

  // Value: protects=a window whose shift onto the screen got no answer and that closed leaves no record of the frame its move onto the level gave it;
  // fails_when=the shift that went out without an answer keeps the frame of the move before it, and the window is kept as closed with a frame it may not have had;
  // why_new=the shift tests let the shift answer, or refuse it; none loses the answer to the shift of a window that then closes; seam=none;
  // no_claim=what a real app does as it closes a window during a move (FakeWindows hooks stand in; unit only)
  @Test("A window whose shift onto the screen gets no answer and that closes leaves no record of the frame its move onto the level gave it")
  func aWindowWhoseShiftIsNotAnsweredLeavesNoRecordOfItsPlacement() {
    // Arrange: 125% is remembered for Homebrew, whose two windows reach over the right edge of the screen, so that each is
    // shifted back onto it after its move onto the level. The tool starts while the event tap is off. With the tap on, at
    // the next check, the first window's shift reaches it, and then the answer never comes, as the window closes.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 1400, y: 225, width: 800, height: 600))
    world.launch(homebrew, window: 12, frame: CGRect(x: 1500, y: 300, width: 600, height: 400))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.beforeMove = {
      // The two moves onto the level are done: this is the shift of the first window, and its answer will not come.
      guard world.windows.moves.count == 2 else { return }
      world.windows.beforeMove = nil
      world.windows.movesThenFails = [11]
      world.windows.afterMove = {
        world.windows.afterMove = nil
        world.windows.windowsByPID[100]?.removeAll { $0.id == 11 }
      }
    }

    // Act: the check at which the zoom is tried.
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the first window was shifted, and nothing is kept for it: where it was when it closed is not known.
    #expect(world.windows.moves.prefix(3).map(\.window) == [11, 12, 11])
    #expect(engine.currentJournal.entries.filter { $0.windowNumber == 11 }.isEmpty)
  }

  // Value: protects=a window whose move back after an out-of-date hint lands elsewhere and that then closes is on record at the hinted percentage and the frame it holds;
  // fails_when=the failed step of a hint that no longer held is told another percentage, or the move back does not keep where a window that did not get back is;
  // why_new=the hint test of a retry loses the answer to the move back and keeps nothing; none lets that move back answer from elsewhere and close; seam=none;
  // no_claim=what a real app does as it changes the smallest size of a window and closes it (FakeWindows hooks stand in; unit only)
  @Test("A window whose move back after an out-of-date size hint lands elsewhere and that then closes is on record at the hinted percentage")
  func aWindowWhoseMoveBackAfterAnOutOfDateHintLandsElsewhereIsOnRecordAtTheHintedPercentage() {
    // Arrange: a window of 1200 by 800 that would not be smaller than 1152 by 732: 148% for 150%, then a reset. Since then
    // it can be as small as 900 by 600, so the hint no longer holds. 150% is remembered again, and the tool starts while the
    // event tap is off. With the tap on, at the next check, the window takes its move onto the level at 148%, to 900 by 600,
    // and is moved back; as it is, it will no longer be smaller than 1300 by 900, and once it has taken that size it closes.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    world.windows.minimumSizes[11] = CGSize(width: 900, height: 600)
    engine.updateSettings { $0.update("sh.brew.app", name: "Homebrew") { $0.step = 150 } }
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    let movesBeforeTheTry = world.windows.moves.count
    world.windows.beforeMove = {
      // The move onto the level is done: this is the move back.
      guard world.windows.moves.count == movesBeforeTheTry + 1 else { return }
      world.windows.beforeMove = nil
      world.windows.minimumSizes[11] = CGSize(width: 1300, height: 900)
      world.windows.afterMove = {
        world.windows.afterMove = nil
        world.windows.windowsByPID[100] = []
      }
    }

    // Act: the check at which the zoom is tried.
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the window is on record as one that closed, at the hinted 148%, not the 100% before the step, and with the
    // frame it holds after the move back (1300 by 900 at its old corner): the size its app saves as it quits.
    let entries = engine.currentJournal.entries
    #expect(entries.map(\.state) == [.closing])
    #expect(entries.map(\.percent) == [148])
    #expect(entries.compactMap(\.zoomedFrame) == [CGRect(x: 100, y: 100, width: 1300, height: 900)])
  }

  @Test("The only window of an owed zoom that closes while its app stops answering is not left on record as away")
  func anOwedZoomLeavesNoWindowAwayWhenItsWindowClosesWhileTheAppIsSilent() {
    // Arrange: 125% is remembered for Homebrew, which has one window. The tool starts while the event tap is off. With
    // the tap on, at the next check, the window closes and Homebrew stops answering after the window was listed.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.presentation.beforeCover = {
      world.presentation.beforeCover = nil
      world.windows.windowsByPID[100] = []
      world.windows.silentPIDs = [100]
    }

    // Act: the try, then Homebrew answers again, and the checks of the half minute pass.
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    let awayAfterTheTry = engine.snapshot.hasUnresolvedWindows
    world.windows.silentPIDs = []
    for _ in 0..<16 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }

    // Assert: nothing names the closed window as away, and nothing is checked any more once the half minute is over.
    #expect(atTheTry.isEmpty)
    #expect(awayAfterTheTry == false)
    #expect(engine.currentJournal.entries.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  // Value: protects=an owed zoom refused for a lasting reason keeps its closed window on record at its pass's percentage and the size it took, never away, until the grace ends;
  // fails_when=the way back of a refused size is not told it is a retry, or the wrong percentage goes on record, or the size asked for, not the size read back;
  // why_new=the closing tests end the step at its first move; none lets the window take its move and close before the way back of a refused size; seam=none;
  // no_claim=what a real app does as it quits (FakeWindows.afterMove stands in; unit only)
  @Test("An owed zoom that is refused for a lasting reason while its window closes and its app stops answering leaves no window on record as away")
  func anOwedZoomRefusedForALastingReasonLeavesNoClosedWindowAway() {
    // Arrange: 125% is remembered for Homebrew, whose only window nearly fills the display and will not be smaller. The
    // tool starts while the event tap is off. With the tap on, at the next check, the window takes its move onto the level
    // and then closes as Homebrew stops answering.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 0, y: 33, width: 1700, height: 1000))
    world.windows.minimumSizes[11] = CGSize(width: 1700, height: 1000)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.afterMove = {
      world.windows.afterMove = nil
      world.windows.windowsByPID[100] = []
      world.windows.silentPIDs = [100]
    }

    // Act: the check at which the zoom is tried; then Homebrew answers again, and the grace of a closed window passes.
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    let statesAfterTheTry = engine.currentJournal.entries.map(\.state)
    let percentsAfterTheTry = engine.currentJournal.entries.map(\.percent)
    let sizesAfterTheTry = engine.currentJournal.entries.compactMap { $0.zoomedFrame?.size }
    let awayAfterTheTry = engine.snapshot.hasUnresolvedWindows
    world.windows.silentPIDs = []
    for _ in 0..<3 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }

    // Assert: the refusal ends what is owed, names no window that is gone and leaves none on record as away: the window
    // that took its move is on record as one that closed, at the percentage of its pass and with the size it took, which
    // is the one it would not go below and not the one the level asked for (the app saves that size when it quits, and
    // a relaunch finds the record by it); once the grace has passed nothing is on record, no display is kept for it, and
    // nothing is checked any more.
    #expect(atTheTry.isEmpty)
    #expect(awayAfterTheTry == false)
    #expect(statesAfterTheTry == [.closing])
    #expect(percentsAfterTheTry == [125])
    #expect(sizesAfterTheTry == [CGSize(width: 1700, height: 1000)])
    #expect(engine.currentJournal.entries.isEmpty)
    #expect(engine.snapshot.levels.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  // Value: protects=an owed zoom whose refused first pass cannot go back, its window closed and its app silent, keeps nothing on record and names no window as away;
  // fails_when=the move back is not told it is a retry and names a closed window as away, or a move with no answer keeps the frame of the move before it;
  // why_new=the test of a zoom by hand whose first pass cannot go back keeps its window open; no retry meets a window that closed before the move back; seam=none;
  // no_claim=what a real app does as it quits (FakeWindows.afterMove stands in; unit only)
  @Test("An owed zoom whose first pass is refused and whose window closes before it is moved back, its app silent, leaves no window on record as away")
  func anOwedZoomWhoseRefusedFirstPassCannotBeMovedBackLeavesNoClosedWindowAway() {
    // Arrange: 150% is remembered for Homebrew, whose only window will not be smaller than 1152 by 732, so that 148% would
    // fit and the first pass at 150% is moved back. The tool starts while the event tap is off. With the tap on, at the
    // next check, the window takes its move onto the level and then closes as Homebrew stops answering.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 150 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.afterMove = {
      world.windows.afterMove = nil
      world.windows.windowsByPID[100] = []
      world.windows.silentPIDs = [100]
    }

    // Act: the check at which the zoom is tried; then Homebrew answers again, and the grace of a closed window passes.
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    let statesAfterTheTry = engine.currentJournal.entries.map(\.state)
    let percentsAfterTheTry = engine.currentJournal.entries.map(\.percent)
    let sizesAfterTheTry = engine.currentJournal.entries.compactMap { $0.zoomedFrame?.size }
    let awayAfterTheTry = engine.snapshot.hasUnresolvedWindows
    world.windows.silentPIDs = []
    for _ in 0..<3 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }

    // Assert: the failure ends what is owed, names no window that is gone and leaves none on record as away. The move
    // back got no answer, so where the window was when it closed is not known: nothing is kept for it (a frame of the
    // move before could name a size it no longer had), no display is kept for it, and nothing is checked any more.
    #expect(atTheTry.isEmpty)
    #expect(awayAfterTheTry == false)
    #expect(statesAfterTheTry == [])
    #expect(percentsAfterTheTry == [])
    #expect(sizesAfterTheTry == [])
    #expect(engine.currentJournal.entries.isEmpty)
    #expect(engine.snapshot.levels.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  // Value: protects=an owed zoom from an out-of-date hint whose pass cannot go back, its window closed and its app silent, keeps nothing on record and names no window away;
  // fails_when=the move back after an out-of-date hint is not told it is a retry and names a closed window as away, or a move with no answer keeps an earlier frame;
  // why_new=the hint test of a zoom by hand keeps its window open and answering; no retry meets a window that closed before the move back; seam=none;
  // no_claim=what a real app does as it quits (FakeWindows.afterMove stands in; unit only)
  @Test("An owed zoom from a size hint that no longer holds, whose window closes before its pass is moved back and whose app is silent, leaves no window away")
  func anOwedZoomFromAnOutOfDateHintLeavesNoClosedWindowAway() {
    // Arrange: a window of 1200 by 800 that would not be smaller than 1152 by 732: 148% for 150%, then a reset. Since then
    // it can be as small as 900 by 600, which is below the hint and above what the level at 148% asks for, so the hint no
    // longer holds. 150% is remembered again, and the tool starts while the event tap is off. With the tap on, at the next
    // check, the window takes its move onto the level at 148%, to 900 by 600, and then closes as Homebrew stops answering.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    world.windows.minimumSizes[11] = CGSize(width: 900, height: 600)
    engine.updateSettings { $0.update("sh.brew.app", name: "Homebrew") { $0.step = 150 } }
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    // The pass at 148% asks the window for less than its remembered size, which is the size of the level: it closes after that move.
    let movesBefore = world.windows.moves.count
    world.windows.afterMove = {
      guard world.windows.moves.count == movesBefore + 1 else { return }
      world.windows.afterMove = nil
      world.windows.windowsByPID[100] = []
      world.windows.silentPIDs = [100]
    }

    // Act: the check at which the zoom is tried; then Homebrew answers again, and the grace of a closed window passes.
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    let statesAfterTheTry = engine.currentJournal.entries.map(\.state)
    let percentsAfterTheTry = engine.currentJournal.entries.map(\.percent)
    let sizesAfterTheTry = engine.currentJournal.entries.compactMap { $0.zoomedFrame?.size }
    let awayAfterTheTry = engine.snapshot.hasUnresolvedWindows
    world.windows.silentPIDs = []
    for _ in 0..<3 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }

    // Assert: the failure ends what is owed, names no window that is gone and leaves none on record as away. The move
    // back got no answer, so where the window was when it closed is not known: nothing is kept for it (a frame of the
    // move before could name a size it no longer had), no display is kept for it, and nothing is checked any more.
    #expect(atTheTry.isEmpty)
    #expect(awayAfterTheTry == false)
    #expect(statesAfterTheTry == [])
    #expect(percentsAfterTheTry == [])
    #expect(sizesAfterTheTry == [])
    #expect(engine.currentJournal.entries.isEmpty)
    #expect(engine.snapshot.levels.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  // Value: protects=a window that refused the probe of a size hint and closed leaves no record, so a relaunched window of its size keeps its place;
  // fails_when=the probe keeps the frame read back for a window that stayed, and it is kept as closed with its own place and size, which moves another window;
  // why_new=the hint test lets the window take the probe; none lets it refuse the probe and close before another move of the pass; seam=none;
  // no_claim=what a real app does as it refuses a frame and quits (FakeWindows.stuckWindows, afterRefusedMove, silentPIDs stand in; unit only)
  @Test("A window that refused the probe of a size hint in an owed zoom and closed leaves no record that would move another window of its size on relaunch")
  func aWindowThatRefusedTheProbeOfAnOwedZoomAndClosedLeavesNoRecord() {
    // Arrange: a window of 1200 by 800 that would not be smaller than 1152 by 732: 148% for 150%, then a reset. Homebrew has
    // a second window, of 800 by 600. 150% is remembered again, and the tool starts while the event tap is off. With the
    // tap on, at the next check, the pass at 148% asks the first window for less than that size first. The window stays
    // where it is, and closes as Homebrew stops answering: the move of the second window, which comes next, gets no
    // answer. Homebrew quits within the grace and is launched again with one window of the first window's size, which its
    // user has put at (350, 200).
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(150))
    _ = engine.apply(.frontmost, .reset)
    engine.updateSettings { $0.update("sh.brew.app", name: "Homebrew") { $0.step = 150 } }
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.stuckWindows = [11]
    world.windows.afterRefusedMove = {
      world.windows.afterRefusedMove = nil
      world.windows.windowsByPID[100] = []
      world.windows.silentPIDs = [100]
    }
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    let levelsMade = world.displays.created.map(\.percent)
    let entriesAfterTheTry = engine.currentJournal.entries
    let awayAfterTheTry = engine.snapshot.hasUnresolvedWindows
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let recordsAtTheEnd = engine.currentJournal.entries.filter { $0.state == .record }.count
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 350, y: 200, width: 1200, height: 800))

    // Act: the relaunch, the check after it, at which the remembered zoom comes back, and a reset.
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the try was the pass that asks for less first, at 148%, and it ended silently; the window that never moved is
    // not on record, as away or as closed, its app leaves no record, and the relaunched window is back where its user put
    // it, not at the first window's old place.
    #expect(levelsMade == [150, 148, 148])
    #expect(atTheTry.isEmpty)
    #expect(awayAfterTheTry == false)
    #expect(entriesAfterTheTry.isEmpty)
    #expect(recordsAtTheEnd == 0)
    #expect(world.windows.frame(of: 31) == CGRect(x: 350, y: 200, width: 1200, height: 800))
  }

  // Value: protects=a failed try keeps on record only a window that took a move in it: one that an earlier try moved and that is gone before it is moved again keeps nothing;
  // fails_when=the frames a step read back are not cleared when the next step starts, and a window that never moved is kept as closed with the frame an earlier try gave it;
  // why_new=the closing tests move the window in the try that fails, and a move with no answer clears its own window; none has a window that the second try never moves; seam=none;
  // no_claim=what a real app does as it hangs and quits (FakeWindows hooks stand in; unit only)
  @Test("A window that closes before the second try of an owed zoom moves it is not kept on record as closed, though the first try moved it")
  func aWindowThatClosesBeforeTheSecondTryIsNotKeptForTheMoveOfTheFirst() {
    // Arrange: 125% is remembered for Homebrew, which has two windows. The tool starts while the event tap is off. With the
    // tap on, at the first check the windows take their move, the live picture does not come, and they go back. At the
    // next check Homebrew stops answering, and its windows have closed after they were listed and before any move: the
    // first one's move gets no answer, and the second is never moved.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let movesOfTheFirstTry = world.windows.moves.count
    world.presentation.presentError = nil
    world.presentation.beforeCover = {
      world.presentation.beforeCover = nil
      world.windows.windowsByPID[100] = []
      world.windows.silentPIDs = [100]
    }

    // Act: the second try.
    world.clock.advance(2)
    let atTheSecondTry = engine.handle(.tick)

    // Assert: the first try moved the windows and the second never did. Nothing is told, and the windows are on record
    // neither as away nor as closed.
    #expect(movesOfTheFirstTry > 0)
    #expect(world.windows.moves.count == movesOfTheFirstTry)
    #expect(atTheSecondTry.isEmpty)
    #expect(engine.snapshot.hasUnresolvedWindows == false)
    #expect(engine.currentJournal.entries.isEmpty)
  }

  // Value: protects=a failed pass keeps on record only windows that moved in it: windows the first pass moved and put back, gone before the second pass moves them, keep nothing;
  // fails_when=the frames a pass read back live on into the next pass, and a window that never moved in the failing pass is kept as closed with the frame of the first pass;
  // why_new=the closing tests fail in the pass that moved the windows; none moves them in a first pass, puts them back, and fails a second pass at its first move; seam=none;
  // no_claim=what a real app does as it hangs and quits (FakeWindows.beforeMove stands in; unit only)
  @Test("Windows that close before the second pass of an owed zoom moves them are not kept on record as closed, though the first pass moved them")
  func windowsThatCloseBeforeTheSecondPassAreNotKeptForTheMovesOfTheFirst() {
    // Arrange: 150% is remembered for Homebrew, which has two windows; the second will not be smaller than 1152 by 732, so
    // that the first pass at 150% is moved back and a second one is made at 148%. The tool starts while the event tap is
    // off. With the tap on, at the next check, both windows go onto the level at 150% and back. As the second pass begins,
    // Homebrew stops answering, and both windows have closed.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.launch(homebrew, window: 12, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.windows.minimumSizes[12] = CGSize(width: 1152, height: 732)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 150 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    var movesBeforeTheSecondPass: Int?
    world.windows.beforeMove = {
      // The level of the second pass exists, and no window has been moved onto it yet.
      guard world.displays.created.count == 2 else { return }
      world.windows.beforeMove = nil
      movesBeforeTheSecondPass = world.windows.moves.count
      world.windows.windowsByPID[100] = []
      world.windows.silentPIDs = [100]
    }

    // Act: the check at which the zoom is tried.
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)

    // Assert: two passes were made and the second moved nothing. Nothing is told, and no window is on record as away.
    #expect(world.displays.created.map(\.percent) == [150, 148])
    #expect(movesBeforeTheSecondPass == world.windows.moves.count)
    #expect(atTheTry.isEmpty)
    #expect(engine.snapshot.hasUnresolvedWindows == false)
    // Nor as closed: a window that is put back keeps nothing of the pass that moved it.
    #expect(engine.currentJournal.entries.isEmpty)
  }

  // Value: protects=a refused first pass of an owed zoom whose move back meets a closed window and one that refuses once puts the second back and keeps nothing on record;
  // fails_when=the failed step looks for the entry of a window that the move back dropped (a crash), or keeps it, or leaves the window that refused once away;
  // why_new=the closing tests lose every window of the pass; none closes one of two during the move back while the other still has to be put back; seam=none;
  // no_claim=what a real app does as it closes a window (FakeWindows.beforeMove and refuseOnce stand in; unit only)
  @Test("An owed zoom whose refused first pass meets a window that closed and one that refuses once to go back puts that one back and keeps nothing on record")
  func aRefusedFirstPassWithOneWindowClosedAndOneRefusingOnceLeavesNothingOnRecord() {
    // Arrange: 150% is remembered for Homebrew, which has two windows; the second will not be smaller than 1152 by 732, so
    // that 148% would fit and the first pass at 150% is moved back. The tool starts while the event tap is off. With the
    // tap on, at the next check, both windows take their move onto the level. As the move back begins, the first window has
    // closed, and the second refuses once to go back.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    let second = CGRect(x: 100, y: 100, width: 1200, height: 800)
    world.launch(homebrew, window: 12, frame: second)
    world.windows.minimumSizes[12] = CGSize(width: 1152, height: 732)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 150 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.refuseOnce = [second]
    world.windows.beforeMove = {
      // The two moves onto the level are done: the next move is the first of the way back.
      guard world.windows.moves.count == 2 else { return }
      world.windows.beforeMove = nil
      world.windows.windowsByPID[100]?.removeAll { $0.id == 11 }
    }

    // Act: the check at which the zoom is tried.
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)

    // Assert: nothing is told, the second window is back where it was, and nothing is on record, no display is kept and
    // nothing is checked any more.
    #expect(atTheTry.isEmpty)
    #expect(world.windows.frame(of: 12) == second)
    #expect(engine.snapshot.hasUnresolvedWindows == false)
    #expect(engine.currentJournal.entries.isEmpty)
    #expect(engine.snapshot.levels.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  // Value: protects=a window whose move back after a refused size lands elsewhere and that then closes is on record with the frame it holds, whose size its app saves;
  // fails_when=the move back does not keep where a window that did not get back is, and it is on record with the frame of the refused pass, or not at all;
  // why_new=the closing tests put the window back, or fail before the move back; none lands a move back elsewhere and then closes the window; seam=none;
  // no_claim=what a real app does as it changes the smallest size of a window and closes it (FakeWindows hooks stand in; unit only)
  @Test("A window whose move back after a refused size lands elsewhere and that then closes is on record with the size it holds")
  func aWindowWhoseMoveBackLandsElsewhereAndThatClosesIsOnRecordWithTheSizeItHolds() {
    // Arrange: 150% is remembered for Homebrew, whose window will not be smaller than 1152 by 732, so that the first pass
    // at 150% is moved back before a second one is made at 148%. The tool starts while the event tap is off. With the tap
    // on, at the next check, the window takes its move onto the level at 150%. As it is moved back, it will no longer be
    // smaller than 1300 by 900, and once it has taken that size it closes.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 100, y: 100, width: 1200, height: 800))
    world.windows.minimumSizes[11] = CGSize(width: 1152, height: 732)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 150 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.beforeMove = {
      // The move onto the level is done: this is the move back.
      guard world.windows.moves.count == 1 else { return }
      world.windows.beforeMove = nil
      world.windows.minimumSizes[11] = CGSize(width: 1300, height: 900)
      world.windows.afterMove = {
        world.windows.afterMove = nil
        world.windows.windowsByPID[100] = []
      }
    }

    // Act: the check at which the zoom is tried.
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: no second pass was made, and the window is on record as one that closed, at 150% and with the frame it
    // holds after the move back (1300 by 900 at its old corner), not the size it took on the level: that is the size its
    // app saves as it quits within the grace, and a relaunch finds the record by it.
    let entries = engine.currentJournal.entries
    #expect(world.displays.created.map(\.percent) == [150])
    #expect(entries.map(\.state) == [.closing])
    #expect(entries.map(\.percent) == [150])
    #expect(entries.compactMap(\.zoomedFrame) == [CGRect(x: 100, y: 100, width: 1300, height: 900)])
  }

  // Value: protects=a window shifted back onto the screen on its level that closes while an owed zoom fails is on record where the shift put it;
  // fails_when=the shift onto the usable area does not keep where the window is, and it is on record where its move onto the level put it;
  // why_new=the closing tests fail before any shift; none closes a window after its shift while the shift of the next one fails; seam=none;
  // no_claim=what a real app does as it closes a window (FakeWindows.afterMove and movesThenFails stand in; unit only); the size, which a shift keeps
  @Test("A window shifted back onto the screen that closes while an owed zoom fails is on record where the shift put it")
  func aShiftedWindowThatClosesWhileAnOwedZoomFailsIsOnRecordWhereTheShiftPutIt() {
    // Arrange: 125% is remembered for Homebrew, whose two windows reach over the right edge of the screen, so that each is
    // shifted back onto it after its move onto the level. The tool starts while the event tap is off. With the tap on, at
    // the next check, the first window closes once it has taken its shift, and the second takes its shift and then stops
    // answering.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 1400, y: 225, width: 800, height: 600))
    world.launch(homebrew, window: 12, frame: CGRect(x: 1500, y: 300, width: 600, height: 400))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.afterMove = {
      // The two moves onto the level are done: this is the shift of the first window.
      guard world.windows.moves.count == 3 else { return }
      world.windows.afterMove = nil
      world.windows.windowsByPID[100]?.removeAll { $0.id == 11 }
      world.windows.movesThenFails = [12]
    }

    // Act: the check at which the zoom is tried.
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the first window was shifted, and it is on record as one that closed, at 125% and where the shift put it
    // (its move onto the level put it at 11120, 2184, over the edge of the level).
    let first = engine.currentJournal.entries.filter { $0.windowNumber == 11 }
    #expect(world.windows.moves.prefix(3).map(\.window) == [11, 12, 11])
    #expect(first.map(\.state) == [.closing])
    #expect(first.map(\.percent) == [125])
    #expect(first.compactMap(\.zoomedFrame) == [CGRect(x: 10742, y: 2184, width: 640, height: 480)])
  }

  // Value: protects=a window that refused its shift and closed leaves no record, and the window that took its shift is on record where it put it;
  // fails_when=the shift keeps the frame read back for a window that stayed, or notes it for another window, and the record moves a window on relaunch;
  // why_new=the shift test closes a window that took its shift; none lets a window refuse its placement and shift and close as the shift is judged; seam=none;
  // no_claim=what a real app does as it refuses a frame and quits (FakeWindows.stuckWindows, afterRefusedMove stand in; unit only); the size a shift keeps
  @Test("A window that refused its shift onto the screen and closed leaves no record, and the one that took its shift is on record where it put it")
  func aWindowThatRefusedItsShiftAndClosedLeavesNoRecordWhileTheOneThatTookItKeepsItsFrame() {
    // Arrange: 125% is remembered for Homebrew, whose first window reaches over the right edge of the screen, so that it is
    // shifted back onto it after its move onto the level; its second window stays where it is when it is asked to move.
    // The tool starts while the event tap is off. With the tap on, at the next check, the first window takes its move and
    // its shift, and both windows close as the second one refuses its shift. Homebrew quits within the grace and is
    // launched again with one window of the second window's size, which its user has put at (350, 200).
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 1400, y: 225, width: 800, height: 600))
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    world.windows.stuckWindows = [12]
    world.windows.afterRefusedMove = {
      // The two moves onto the level and the shift of the first window are done: this is the shift of the second.
      guard world.windows.moves.count == 4 else { return }
      world.windows.afterRefusedMove = nil
      world.windows.windowsByPID[100] = []
    }
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let entries = engine.currentJournal.entries
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let recordsAtTheEnd = engine.currentJournal.entries.filter { $0.state == .record }.count
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 350, y: 200, width: 800, height: 600))

    // Act: the relaunch, the check after it, at which the remembered zoom comes back, and a reset.
    _ = engine.handle(.appLaunched(relaunched))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    _ = engine.apply(.frontmost, .reset)

    // Assert: the first window is on record as one that closed, at 125% and where its shift put it (not where the refused
    // shift of the second left that window); the second never moved and is on record nowhere; the app leaves one record,
    // and the relaunched window is back where its user put it, not at the second window's old place.
    let first = entries.filter { $0.windowNumber == 11 }
    #expect(world.windows.moves.prefix(4).map(\.window) == [11, 12, 11, 12])
    #expect(first.map(\.state) == [.closing])
    #expect(first.map(\.percent) == [125])
    #expect(first.compactMap(\.zoomedFrame) == [CGRect(x: 10742, y: 2184, width: 640, height: 480)])
    #expect(entries.filter { $0.windowNumber == 12 }.isEmpty)
    #expect(recordsAtTheEnd == 1)
    #expect(world.windows.frame(of: 31) == CGRect(x: 350, y: 200, width: 800, height: 600))
  }

  // Value: protects=a zoom by hand whose only window closes during the step is remembered, and holds for the window that the app opens next;
  // fails_when=the rule of a retry (a zoom holds nothing for a window that comes later) is applied to every zoom, and the zoom that the user asked for fails;
  // why_new=the retry tests close the windows of a zoom that is owed; none closes the window of a zoom that the user asked for, and that branch is never run; seam=none;
  // no_claim=how often a real window closes in the middle of a step (FakeWindows.beforeMove stands in)
  @Test("A zoom by hand whose only window closes during the step is remembered, and holds for the window that the app opens next")
  func aZoomByHandWhoseOnlyWindowClosesDuringTheStepHoldsForALaterWindow() {
    // Arrange: Homebrew has one window, which closes as it is being moved.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    world.windows.beforeMove = {
      world.windows.beforeMove = nil
      world.windows.windowsByPID[100] = []
    }

    // Act: the user zooms Homebrew to 125%. Then Homebrew opens a window, and the next look at it comes.
    let reply = engine.apply(.frontmost, .percent(125))
    world.launch(homebrew, window: 12, title: "Settings", frame: CGRect(x: 300, y: 300, width: 600, height: 400))
    _ = engine.handle(.windowsChanged(pid: 100))

    // Assert: the zoom is not refused, 125% is remembered for Homebrew, and the window that came later is zoomed.
    #expect(World.outcome(reply)?.appliedPercent == 125)
    #expect(world.settings.settings.step(for: "sh.brew.app") == 125)
    #expect(engine.snapshot.zoom(ofPID: 100)?.appliedPercent == 125)
    #expect(engine.currentJournal.entries.map(\.windowNumber) == [12])
  }

  @Test("A remembered zoom that is owed after a wake ends when the zoom at the end of a launch's wait meets a lasting refusal")
  func aLastingRefusalAtTheEndOfALaunchWaitEndsTheOwedZoom() {
    // Arrange: Homebrew quit at 125%, which is remembered, with a window too large to fit at 125% unless it is smaller.
    // The tool starts again while Homebrew runs without a window and the event tap is off. Its window opens with the
    // shrunken size, gets its real size back, and refuses to be smaller. The Mac sleeps for longer than the wait for the
    // launch and wakes with the tap still off.
    let large = CGRect(x: 10, y: 50, width: 1700, height: 1000)
    let world = World()
    world.launch(homebrew, window: 11, frame: large)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.launch(relaunched, window: 31, frame: CGRect(x: 10, y: 50, width: 1360, height: 800))
    world.windows.minimumSizes[31] = large.size
    world.clock.advance(2)
    _ = engine.handle(.windowsChanged(pid: 101))
    _ = engine.handle(.sessionWillPause)
    world.clock.advance(40)
    _ = engine.handle(.sessionResumed)
    world.pointer.running = true

    // Act: Homebrew comes to the front, which ends the wait for its launch; then the user lets the window be smaller,
    // and the next check comes.
    let atTheEnd = engine.handle(.appActivated(pid: 101))
    world.windows.minimumSizes[31] = nil
    world.clock.advance(2)
    let atTheCheck = engine.handle(.tick)

    // Assert: the window keeps its real size at 100%, and nothing is checked for it any more.
    #expect(atTheEnd.isEmpty)
    #expect(atTheCheck.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.frame(of: 31) == large)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A remembered zoom that is owed after a wake is still tried when the zoom at the end of a launch's wait loses its picture")
  func aPassingRefusalAtTheEndOfALaunchWaitLeavesTheOwedZoom() {
    // Arrange: Homebrew quit at 125%, which is remembered. The tool starts again while Homebrew runs without a window and
    // the event tap is off. Its window opens with the shrunken size and gets its real size back. The Mac sleeps for longer
    // than the wait for the launch and wakes with the tap still off. The tap is on again; then Homebrew comes to the front,
    // which ends the wait for its launch, and the live picture of that zoom does not come.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.clock.advance(2)
    _ = engine.handle(.windowsChanged(pid: 101))
    _ = engine.handle(.sessionWillPause)
    world.clock.advance(40)
    _ = engine.handle(.sessionResumed)
    world.pointer.running = true
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    _ = engine.handle(.appActivated(pid: 101))
    world.presentation.presentError = nil

    // Act: the next check.
    world.clock.advance(2)
    let atTheCheck = engine.handle(.tick)

    // Assert: the zoom the app is owed since the wake is applied, and told of once.
    #expect(atTheCheck.filter { if case .rezoomed = $0 { return true } else { return false } }.count == 1)
    #expect(engine.snapshot.zoom(ofPID: 101)?.appliedPercent == 125)
  }

  @Test("A remembered zoom that is owed is not tried at the check where the zoom at the end of a launch's wait was tried: the window goes out and back once")
  func anOwedZoomWaitsForTheCheckAfterALaunchsLastTry() {
    // Arrange: Homebrew quit at 125%, which is remembered. The tool starts again while Homebrew runs without a window and
    // the event tap is off. Its window opens with the shrunken size and gets its real size back. The Mac sleeps for longer
    // than the wait for the launch and wakes with the tap still off. The tap is on again, and live pictures do not come.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.clock.advance(2)
    _ = engine.handle(.windowsChanged(pid: 101))
    _ = engine.handle(.sessionWillPause)
    world.clock.advance(40)
    _ = engine.handle(.sessionResumed)
    world.pointer.running = true
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    let movesBefore = world.windows.moves.count

    // Act: the check that ends the wait for the launch; then the pictures come again, and the next check comes.
    world.clock.advance(2)
    _ = engine.handle(.tick)
    let movesAtTheCheck = world.windows.moves.count - movesBefore
    world.presentation.presentError = nil
    world.clock.advance(2)
    let atTheNextCheck = engine.handle(.tick)

    // Assert: one try at the check that ended the wait, its window out and back once; the zoom the app is owed since the
    // wake is applied at the next check.
    #expect(movesAtTheCheck == 2)
    #expect(atTheNextCheck.filter { if case .rezoomed = $0 { return true } else { return false } }.count == 1)
    #expect(engine.snapshot.zoom(ofPID: 101)?.appliedPercent == 125)
  }

  @Test("A remembered zoom that is owed ends when the clock is set back after a check at which a launch's last try went first")
  func anOwedZoomEndsWhenTheClockGoesBackAfterALaunchsLastTry() {
    // Arrange: Homebrew quit at 125%, which is remembered. The tool starts again while Homebrew runs without a window and
    // the event tap is off. Its window opens with the shrunken size and gets its real size back. The Mac sleeps for longer
    // than the wait for the launch and wakes with the tap still off, which leaves the zoom owed. The tap is on again. At
    // the check that ends the wait for the launch, the launch's last try goes first and its live picture does not come.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.clock.advance(2)
    _ = engine.handle(.windowsChanged(pid: 101))
    _ = engine.handle(.sessionWillPause)
    world.clock.advance(40)
    _ = engine.handle(.sessionResumed)
    world.pointer.running = true
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.presentation.presentError = nil

    // Act: the clock is set back by one second, to a moment after the wake and before that check, and the next check comes.
    world.clock.advance(-1)
    let notices = engine.handle(.tick)

    // Assert: a clock that was set back ends the half minute, as at any check that looked: nothing is zoomed, and the
    // periodic check has nothing left to do for it.
    #expect(notices.isEmpty)
    #expect(engine.snapshot.zoom(ofPID: 101) == nil)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  // Value: protects=a remembered zoom that is owed is not tried again once the zoom at the end of a launch's wait left a window that owes the frame a restore could not give back;
  // fails_when=the check that serves what is owed stops asking what the app's windows owe, and puts the window back first, against the size the user gave it;
  // why_new=the tests of that check end what is owed by its own failed try, or by what the app owed at the start; none by a window that a launch's wait left owing; seam=none;
  // no_claim=how a real window comes to refuse a move back (FakeWindows.movesThenFails stands in)
  @Test("A remembered zoom that is owed is not tried again once a launch's last try left a window that owes the frame a restore could not give back")
  func anOwedZoomStopsWhenALaunchsLastTryLeavesAWindowOwed() {
    // Arrange: Homebrew quit at 125%, which is remembered. The tool starts again while Homebrew runs without a window and
    // the event tap is off. Its window opens with the shrunken size and gets its real size back. The Mac sleeps for longer
    // than the wait for the launch and wakes with the tap still off, which leaves the zoom owed. The tap is on again.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.clock.advance(2)
    _ = engine.handle(.windowsChanged(pid: 101))
    _ = engine.handle(.sessionWillPause)
    world.clock.advance(40)
    _ = engine.handle(.sessionResumed)
    world.pointer.running = true
    // Homebrew comes to the front, which ends the wait for its launch: the live picture of that zoom does not come, and
    // the window, moved back, stops answering right after the move. The user then makes the window larger.
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    var movesSeen = 0
    world.windows.beforeMove = {
      movesSeen += 1
      if movesSeen == 2 { world.windows.movesThenFails = [31] }
    }
    _ = engine.handle(.appActivated(pid: 101))
    world.windows.beforeMove = nil
    world.presentation.presentError = nil
    let usersFrame = CGRect(x: 240, y: 220, width: 1050, height: 704)
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: usersFrame))
    let movesBefore = world.windows.moves.count
    let windowOwedBefore = engine.snapshot.hasUnresolvedWindows

    // Act: the next check.
    world.clock.advance(2)
    let notices = engine.handle(.tick)

    // Assert: the window owed its frame before the check. Nothing moves it against the user's hand; its next zoom by hand
    // puts it back first, as before.
    #expect(windowOwedBefore == true)
    #expect(world.windows.moves.count == movesBefore)
    #expect(world.windows.frame(of: 31) == usersFrame)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(notices.isEmpty)
  }

  @Test("A remembered zoom that is owed is applied to a window opened in time after its windows closed during a try while the app did not answer")
  func anOwedZoomOutlivesWindowsThatClosedWhileTheAppWasSilent() {
    // Arrange: 125% is remembered for Homebrew, which has two windows. The tool starts while the event tap is off. With
    // the tap on, at the next check, both windows close as the second one is being moved, after the first one took its
    // move, and Homebrew does not answer for a moment.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.pointer.running = true
    var movesSeen = 0
    world.windows.beforeMove = {
      movesSeen += 1
      if movesSeen == 2 {
        world.windows.windowsByPID[100] = []
        world.windows.silentPIDs.insert(100)
      }
    }
    world.clock.advance(2)
    let atTheTry = engine.handle(.tick)
    world.windows.beforeMove = nil
    world.windows.silentPIDs = []

    // Act: Homebrew answers again and opens a new window, and the next check comes.
    world.launch(homebrew, window: 13, frame: CGRect(x: 100, y: 100, width: 1000, height: 700))
    world.clock.advance(2)
    let atTheNextCheck = engine.handle(.tick)

    // Assert: nothing was told at the try, no window is on record as away, and the new window is zoomed.
    #expect(atTheTry.isEmpty)
    #expect(atTheNextCheck.filter { if case .rezoomed = $0 { return true } else { return false } }.count == 1)
    #expect(engine.snapshot.zoom(ofPID: 100)?.appliedPercent == 125)
    #expect(!engine.currentJournal.entries.contains { $0.state == .unresolved })
  }

  @Test("A remembered zoom that is owed is not applied after its half minute, also when the try of another app at the same check takes seconds")
  func anOwedZoomEndsOnTimeWhenAnotherAppsTryIsSlow() {
    // Arrange: 125% is remembered for Homebrew and for Notes. The tool starts while the event tap is off. The tap is on
    // again 29 seconds later; the first try at the next check takes three seconds.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(notes, window: 21, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    world.settings.settings.update("com.example.notes", name: "Notes") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    for _ in 0..<14 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }
    world.clock.advance(1)
    world.pointer.running = true
    world.windows.beforeListing = {
      world.windows.beforeListing = nil
      world.clock.advance(3)
    }

    // Act
    let notices = engine.handle(.tick)

    // Assert: the app tried first is zoomed at second 29; the other one, reached at second 32, is not.
    #expect(notices.filter { if case .rezoomed = $0 { return true } else { return false } }.count == 1)
    #expect(engine.snapshot.apps.count == 1)
    #expect(engine.snapshot.needsPeriodicCheck == true)
  }

  @Test("A remembered zoom that is owed ends when Accessibility is taken away, and is not applied when it is given back")
  func anOwedZoomEndsWhenAccessibilityIsTakenAway() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off. Before the next check,
    // Accessibility is taken away: every question about windows is refused.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.permissions.accessibility = false
    world.windows.notPermitted = true
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Act: Accessibility is given back, the tap is on, and the next check comes.
    world.permissions.accessibility = true
    world.windows.notPermitted = false
    world.pointer.running = true
    world.clock.advance(2)
    let notices = engine.handle(.tick)

    // Assert: Homebrew stays at 100%, and nothing is checked for it any more.
    #expect(notices.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A remembered zoom that is refused while the record cannot be read is not tried again: a repaired record does not move a window the user resized")
  func anOwedZoomIsNotTriedWhileTheRecordCannotBeRead() {
    // Arrange: 125% is remembered for Homebrew. The record cannot be read, and moving it aside fails too; it names
    // Homebrew's window as one that a restore could not put back at 900 x 632. The window is back, and the user has made
    // it larger. The tool starts while the event tap is off.
    let resized = CGRect(x: 220, y: 225, width: 1000, height: 700)
    let world = World()
    world.launch(homebrew, window: 11, frame: resized)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    world.journal.journal.entries = [
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: fixtureFrame, realDisplayID: 1,
        realDisplayUUID: "DISPLAY-1", relativeFrame: fixtureFrame, percent: 125, zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505),
        state: .unresolved, stateSince: Date(timeIntervalSince1970: 0))
    ]
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()

    // Act: somebody repairs the record, the tap is on again, and the next check comes.
    world.journal.loadError = nil
    world.pointer.running = true
    world.clock.advance(2)
    let notices = engine.handle(.tick)

    // Assert: the window keeps the size the user gave it, and nothing is zoomed.
    #expect(notices.isEmpty)
    #expect(world.windows.moves.isEmpty)
    #expect(world.windows.frame(of: 11) == resized)
    #expect(engine.snapshot.apps.isEmpty)
  }

  // Value: protects=a zoom refused at the start is held back by its own app's window in a later version's state on record, and by no other app's window;
  // fails_when=such a record stops counting for its app (the retry moves the window back against the user's size), or counts for every app (a free zoom is lost);
  // why_new=the retry tests use states this build writes and one app; none uses a later version's state or a second app's zoom; seam=none;
  // no_claim=what a later version means by its state ("parked" stands in)
  @Test("A remembered zoom that is refused when the tool starts is held back by its own app's window in a state of a later version, and by no other app's")
  func anOwedZoomIsHeldBackByItsOwnAppsWindowsOnly() {
    // Arrange: 125% is remembered for Homebrew and for Notes. The record, which a later version wrote, says "parked" for
    // Homebrew's window, and the user has made the window larger since. The tool starts while the event tap is off.
    let resized = CGRect(x: 220, y: 225, width: 1000, height: 700)
    let world = World()
    world.launch(homebrew, window: 11, frame: resized)
    world.launch(notes, window: 21, frame: CGRect(x: 100, y: 100, width: 800, height: 600))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    world.settings.settings.update("com.example.notes", name: "Notes") { $0.step = 125 }
    world.journal.journal.entries = [
      JournalEntry(
        pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "", realFrame: fixtureFrame, realDisplayID: 1,
        realDisplayUUID: "DISPLAY-1", relativeFrame: fixtureFrame, percent: 125, zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505),
        state: EntryState(rawValue: "parked"), stateSince: Date(timeIntervalSince1970: 0))
    ]
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()

    // Act: the event tap is on, and the next check comes.
    world.pointer.running = true
    world.clock.advance(2)
    let notices = engine.handle(.tick)

    // Assert: Notes has its remembered zoom, told of once. Nobody here knows what "parked" stands for, so Homebrew's window
    // keeps the size the user gave it, and Homebrew is not zoomed.
    #expect(notices.count == 1)
    #expect(engine.snapshot.zoom(ofPID: 200)?.appliedPercent == 125)
    #expect(engine.snapshot.zoom(ofPID: 100) == nil)
    #expect(world.windows.moves.filter { $0.window == 11 }.isEmpty)
    #expect(world.windows.frame(of: 11) == resized)
  }

  @Test("A reset of a relaunched app holds when its launch's zoom was refused for a window that had not taken its real size, and another copy is zoomed")
  func aResetHoldsAfterALaunchsZoomWasRefusedForASize() {
    // Arrange: Homebrew quit at 125% with two windows and is back with the first one. The second opens in the middle of
    // one check, with its shrunken size, and cannot be resized for now. The user then resets Homebrew, and zooms another
    // copy to 150%.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, title: "Second", frame: CGRect(x: 300, y: 300, width: 800, height: 600))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    _ = engine.handle(.appLaunched(relaunched))
    var looks = 0
    world.windows.beforeListing = {
      looks += 1
      if looks == 3 {
        world.launch(relaunched, window: 32, title: "Second", frame: CGRect(x: 300, y: 300, width: 640, height: 480))
        world.windows.stuckWindows = [32]
      }
    }
    _ = engine.handle(.tick)
    world.windows.beforeListing = nil
    _ = engine.apply(.pid(101), .reset)
    world.launch(secondCopy, window: 42, title: "Casks", frame: CGRect(x: 400, y: 225, width: 800, height: 600))
    _ = engine.apply(.pid(102), .percent(150))

    // Act: the window can be resized, and the next check comes.
    world.windows.stuckWindows = []
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the relaunched copy stays at 100%, as the user left it.
    #expect(engine.snapshot.zoom(ofPID: 101) == nil)
    #expect(engine.snapshot.zoom(ofPID: 102)?.appliedPercent == 150)
  }

  @Test("A remembered zoom that a launch's wait applies after a refusal is not applied once more when its picture fails a moment later")
  func aZoomByALaunchsWaitIsNotAppliedAgainWhenItsPictureFails() {
    // Arrange: Homebrew quit at 125%. The tool starts again while Homebrew runs without a window, and waits for it. Half a
    // minute later the Mac wakes while the event tap is off, which refuses the zoom while Homebrew still owes the size on
    // record. The tap is on again, and the window comes back.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    let engine = world.makeEngine()
    _ = engine.reapplyRemembered()
    world.clock.advance(31)
    world.pointer.running = false
    _ = engine.handle(.sessionWillPause)
    _ = engine.handle(.sessionResumed)
    world.pointer.running = true
    world.launch(relaunched, window: 31, frame: fixtureFrame)
    let atTheWindow = engine.handle(.windowsChanged(pid: 101))
    let zoomedByTheWait = engine.snapshot.zoom(ofPID: 101)?.appliedPercent

    // Act: the picture of the level fails, so the window goes back. Then the next check comes.
    _ = engine.handle(.captureFailed(LevelKey(realDisplayID: 1, percent: 125)))
    let atTheCheck = engine.handle(.tick)

    // Assert: told of once, and Homebrew stays at 100%, as after any failed picture.
    #expect(zoomedByTheWait == 125)
    #expect(atTheWindow.count == 1)
    #expect(atTheCheck.filter { if case .rezoomed = $0 { return true } else { return false } }.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.frame(of: 31) == fixtureFrame)
  }

  @Test("The record of a window that does not come back is spent when the wait ends, also while another window of the app is minimized")
  func aRecordIsSpentWhenOnlyAnotherWindowIsMinimized() {
    // Arrange: Homebrew quit at 125%, and runs again when the tool starts again without the window on record. Its only
    // window is another one, minimized, and it stays so for longer than the tool waits.
    let world = worldAfterAQuitAt125(remembering: 100)
    world.windows.windowsByPID[101] = [
      WindowInfo(id: 43, pid: 101, title: "Casks", frame: CGRect(x: 300, y: 225, width: 640, height: 480), isMinimized: true)
    ]
    let engine = world.makeEngine()
    _ = engine.reapplyRemembered()

    // Act
    for _ in 1...16 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }

    // Assert: no window of Homebrew is the one on record, so its record is spent.
    #expect(engine.currentJournal.entries.isEmpty)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A remembered zoom that is refused when the tool starts waits while its window owes its real size, then applies after the size comes back")
  func aRefusalOfAnAppWithRecordsIsRetriedAfterTheRealSizeComesBack() {
    // Arrange: Homebrew quit at 125% with the shrunken size it saved, and runs again when the tool starts again. Its
    // window cannot be resized at that moment, which refuses the correction before the zoom.
    let world = worldAfterAQuitAt125(remembering: 125)
    world.windows.stuckWindows = [41]
    let engine = world.makeEngine()
    _ = engine.reapplyRemembered()
    let checkedAfterTheStart = engine.snapshot.needsPeriodicCheck

    // Act: the window can be resized, and the next check comes.
    world.windows.stuckWindows = []
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the zoom itself is never tried from the shrunken size; the correction is retried first.
    #expect(checkedAfterTheStart == true)
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
    #expect(engine.currentJournal.entries.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A size correction found inside the zoom is retried before the zoom instead of ending the launch's wait")
  func aSizeStillOwedInsideTheZoomDoesNotEndTheLaunchWait() {
    // Arrange: the app is silent when the tool starts, so its correction and zoom wait for a check.
    let world = worldAfterAQuitAt125(remembering: 125)
    world.windows.silentPIDs = [101]
    let engine = world.makeEngine()
    _ = engine.reapplyRemembered()

    // Act: at the first check the correction's listing fails once, but the zoom's own listing succeeds. Its window is
    // stuck, so the zoom itself is the first place that can know the real size is still owed.
    world.windows.silentPIDs = []
    world.windows.stuckWindows = [41]
    world.windows.failNextListings = 1
    world.clock.advance(2)
    _ = engine.handle(.tick)
    // The window moves again, and the next check can correct it before the zoom.
    world.windows.stuckWindows = []
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the early sizeStillOwed answer did not mark the launch as served; the remembered zoom still applies.
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
    #expect(engine.currentJournal.entries.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A relaunched window whose correction is refused when the tool starts gets its real size at a later check even without a remembered zoom")
  func aRefusedCorrectionIsRetriedWithoutARememberedZoom() {
    // Arrange: no zoom is remembered. Homebrew still owes the real size it had when it quit zoomed.
    let world = worldAfterAQuitAt125(remembering: 100)
    world.windows.stuckWindows = [41]
    let engine = world.makeEngine()
    _ = engine.reapplyRemembered()

    // Act
    world.windows.stuckWindows = []
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert
    #expect(world.windows.frame(of: 41)?.size == CGSize(width: 900, height: 632))
    #expect(engine.snapshot.apps.isEmpty)
  }

  @Test("A remembered zoom that is owed ends when the screen is locked, and is tried again when it is unlocked")
  func anOwedZoomEndsWhenTheSessionPauses() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    let checkedAfterTheStart = engine.snapshot.needsPeriodicCheck

    // Act: the screen is locked before the next check.
    _ = engine.handle(.sessionWillPause)
    let checkedWhileLocked = engine.snapshot.needsPeriodicCheck

    // Assert: no periodic check runs for it while the screen is locked. Unlocked, the remembered zoom is tried again.
    #expect(checkedAfterTheStart == true)
    #expect(checkedWhileLocked == false)
    world.pointer.running = true
    _ = engine.handle(.sessionResumed)
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
  }

  // Value: protects=a remembered zoom that is owed does not keep the periodic check running while the displays change, and is tried again when they settle;
  // fails_when=the display change stops ending what is owed (only the locked screen does), and the check runs every two seconds for a zoom nobody can apply;
  // why_new=the lock test ends what is owed with the session's pause; no test ends it with the pause of a display change; seam=none;
  // no_claim=how often a real Mac changes its displays (the events stand in)
  @Test("A remembered zoom that is owed ends when the displays change, and is tried again when they settle")
  func anOwedZoomEndsWhenTheDisplaysChange() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    let checkedAfterTheStart = engine.snapshot.needsPeriodicCheck

    // Act: the displays change before the next check, and settle once the tap is on.
    _ = engine.handle(.displaysChanging)
    let checkedWhileTheyChange = engine.snapshot.needsPeriodicCheck
    world.pointer.running = true
    _ = engine.handle(.displaysSettled)

    // Assert: no periodic check runs for it while the displays change. Settled, with the tap on, the remembered zoom is tried again.
    #expect(checkedAfterTheStart == true)
    #expect(checkedWhileTheyChange == false)
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
  }

  @Test("A remembered zoom that a launch's wait applies when it ends is not applied once more when its picture fails a moment later")
  func aZoomAtTheEndOfTheWaitEndsWhatIsOwed() {
    // Arrange: Homebrew quit at 125%. The tool starts again while Homebrew runs without a window and the event tap is
    // off. Its window comes and takes its real size, but the tap is still off. Half a minute later the displays settle
    // after a change, with the tap still off. Then it is on, and Homebrew is brought to the front.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.clock.advance(29)
    _ = engine.handle(.displaysChanging)
    _ = engine.handle(.displaysSettled)
    world.pointer.running = true
    world.clock.advance(2)
    let atTheEndOfTheWait = engine.handle(.appActivated(pid: 101))
    let zoomedThen = engine.snapshot.zoom(ofPID: 101)?.appliedPercent

    // Act: the picture of the level fails, so the window goes back. Then the next check comes.
    _ = engine.handle(.captureFailed(LevelKey(realDisplayID: 1, percent: 125)))
    world.clock.advance(2)
    let atTheCheck = engine.handle(.tick)

    // Assert: told of once, and Homebrew stays at 100%, as after any failed picture.
    #expect(zoomedThen == 125)
    #expect(atTheEndOfTheWait.filter { if case .rezoomed = $0 { return true } else { return false } }.count == 1)
    #expect(atTheCheck.filter { if case .rezoomed = $0 { return true } else { return false } }.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
  }

  @Test("A launch's wait that zooms an app the tool saw at its start ends the zoom that app was owed")
  func aLaunchThatIsToldLateEndsWhatIsOwed() {
    // Arrange: 125% is remembered for Homebrew. The tool starts while the event tap is off and finds Homebrew running
    // before its launch is told; the launch is told a moment later. The tap is on again.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    _ = engine.handle(.appLaunched(homebrew))
    world.pointer.running = true
    let atTheLaunch = engine.handle(.appActivated(pid: 100))
    let zoomedByTheWait = engine.snapshot.zoom(ofPID: 100)?.appliedPercent

    // Act: the picture of the level fails, so the window goes back. Then the next check comes.
    _ = engine.handle(.captureFailed(LevelKey(realDisplayID: 1, percent: 125)))
    let atTheCheck = engine.handle(.tick)

    // Assert: told of once, and Homebrew stays at 100%, as after any failed picture.
    #expect(zoomedByTheWait == 125)
    #expect(atTheLaunch.count == 1)
    #expect(atTheCheck.filter { if case .rezoomed = $0 { return true } else { return false } }.isEmpty)
    #expect(engine.snapshot.apps.isEmpty)
  }

  @Test("A zoom by hand that loses its picture is not applied later to an app that was owed only its windows' real sizes")
  func aFailedZoomByHandIsNotAppliedLaterToAnAppThatIsOwedItsSizes() {
    // Arrange: Homebrew's zoom was reset. Its window cannot be resized when the tool starts.
    let world = worldAfterAQuitAt125(remembering: 100)
    let engine = world.makeEngine()
    world.windows.stuckWindows = [41]
    _ = engine.reapplyRemembered()

    // Act: the window can be resized, the user zooms Homebrew to 150%, and the live picture does not come. Then it can
    // come, and the next check does.
    world.windows.stuckWindows = []
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    let reply = engine.apply(.pid(101), .percent(150))
    world.presentation.presentError = nil
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the user was told that the zoom failed, and nothing zooms the app behind that answer.
    #expect(World.failure(reply)?.code == .captureFailed)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(world.windows.frame(of: 41)?.size == CGSize(width: 900, height: 632))
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A reset of a copy whose window is minimized holds, also when another copy is zoomed to the same percentage before the window is shown")
  func aResetOfACopyWithAMinimizedWindowHolds() {
    // Arrange: 125% is remembered for Homebrew, of which two copies run. The first does not answer when the tool starts.
    // At the first check it answers, with its window minimized.
    let world = worldAfterAQuitAt125(remembering: 125)
    world.launch(secondCopy, window: 42, title: "Casks", frame: CGRect(x: 300, y: 225, width: 800, height: 600))
    let engine = world.makeEngine()
    world.windows.silentPIDs = [101]
    _ = engine.reapplyRemembered()
    world.windows.silentPIDs = []
    world.windows.replace(WindowInfo(id: 41, pid: 101, title: "Formulae", frame: CGRect(x: 100, y: 100, width: 720, height: 505), isMinimized: true))
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Act: the user resets the first copy, zooms the second to 150% and back to 125%, and shows the window of the first.
    _ = engine.apply(.pid(101), .reset)
    _ = engine.apply(.pid(102), .percent(150))
    _ = engine.apply(.pid(102), .percent(125))
    world.windows.replace(WindowInfo(id: 41, pid: 101, title: "Formulae", frame: CGRect(x: 100, y: 100, width: 720, height: 505)))
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the first copy stays at 100%.
    #expect(engine.snapshot.zoom(ofPID: 101) == nil)
    #expect(engine.snapshot.zoom(ofPID: 102)?.appliedPercent == 125)
  }

  @Test("An app that closes its last window while a size is owed is given up half a minute after the tool's start, and a window it opens later keeps its size")
  func anAppThatClosesItsLastWindowIsGivenUpInTime() {
    // Arrange: Homebrew's zoom was reset. Its window cannot be resized when the tool starts, and is closed 28 seconds later.
    let world = worldAfterAQuitAt125(remembering: 100)
    let engine = world.makeEngine()
    world.windows.stuckWindows = [41]
    _ = engine.reapplyRemembered()
    for _ in 1...14 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }
    world.windows.windowsByPID[101] = []
    for _ in 1...2 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }
    let checkedAfter32Seconds = engine.snapshot.needsPeriodicCheck

    // Act: 40 seconds after the start Homebrew opens a window, and two more checks come.
    world.clock.advance(8)
    let opened = CGRect(x: 500, y: 350, width: 480, height: 320)
    world.windows.windowsByPID[101] = [WindowInfo(id: 43, pid: 101, title: "Formulae", frame: opened)]
    _ = engine.handle(.windowsChanged(pid: 101))
    for _ in 1...2 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }

    // Assert
    #expect(checkedAfter32Seconds == false)
    #expect(world.windows.frame(of: 43) == CGRect(x: 500, y: 350, width: 480, height: 320))
  }

  @Test("A window that refused its real size when the tool started and is minimized by the next check keeps its record, and gets the size back")
  func aMinimizedWindowThatRefusedItsSizeAtTheStartKeepsItsRecord() {
    // Arrange: Homebrew quit at 125%, and runs again with the shrunken size it saved when the tool starts again. Its
    // window cannot be resized, and the user minimizes it before the next check.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let shrunken = CGRect(x: 220, y: 225, width: 720, height: 505)
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: shrunken)
    world.windows.stuckWindows = [31]
    let engine = world.makeEngine()
    _ = engine.reapplyRemembered()
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: shrunken, isMinimized: true))

    // Act: the checks of more than half a minute. Then the window is back on screen and takes sizes again, and the
    // user zooms Homebrew.
    for _ in 1...20 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }
    let realSizesOnRecord = world.journal.journal.entries.filter { $0.state == .record }.map(\.realFrame.size)
    world.windows.stuckWindows = []
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: shrunken))
    _ = engine.handle(.tick)
    _ = engine.handle(.tick)
    _ = engine.apply(.pid(101), .percent(125))

    // Assert: nobody could ask the window for its size while it was minimized, so its record stayed. Zoomed, the
    // window has its real size on record, not the shrunken one.
    #expect(realSizesOnRecord == [CGSize(width: 900, height: 632)])
    #expect(engine.snapshot.zoom(ofPID: 101)?.appliedPercent == 125)
    #expect(world.journal.journal.entries.filter { $0.state != .record }.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A relaunched window that refused its real size and is minimized when the wait ends keeps its record, and gets the size back")
  func aMinimizedWindowThatRefusedItsSizeAtALaunchKeepsItsRecord() {
    // Arrange: Homebrew quit at 125% and is launched again with the shrunken size. Its window cannot be resized, and
    // the user minimizes it before the wait for the launch ends.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let shrunken = CGRect(x: 220, y: 225, width: 720, height: 505)
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: shrunken)
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: shrunken, isMinimized: true))

    // Act: the wait ends. Then the window is back on screen and takes sizes again, and the user zooms Homebrew.
    for _ in 1...20 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }
    let realSizesOnRecord = world.journal.journal.entries.filter { $0.state == .record }.map(\.realFrame.size)
    world.windows.stuckWindows = []
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: shrunken))
    _ = engine.apply(.pid(101), .percent(125))

    // Assert
    // The record was still there, so the zoom starts from the real size.
    #expect(engine.snapshot.zoom(ofPID: 101)?.appliedPercent == 125)
    #expect(realSizesOnRecord == [CGSize(width: 900, height: 632)])
    #expect(world.journal.journal.entries.filter { $0.state != .record }.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A relaunched window that is full screen keeps its recovery record when zoom is refused")
  func aFullScreenWindowThatRefusedItsSizeKeepsItsRecordWhenZoomIsRefused() {
    // Arrange: Homebrew quit at 125% and is launched again with the shrunken size. Its window cannot be resized,
    // and the user puts it into full screen before the wait for the launch ends.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let shrunken = CGRect(x: 220, y: 225, width: 720, height: 505)
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: shrunken)
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), isFullScreen: true))

    // Act: the wait ends, and the user zooms while the window is still in full screen.
    for _ in 1...20 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }
    let movesBefore = world.windows.moves.count
    let refused = engine.apply(.pid(101), .percent(125))
    let movesAfterTheRefusal = world.windows.moves.count
    let realSizesAfterTheRefusal = world.journal.journal.entries.filter { $0.state == .record }.map(\.realFrame.size)
    world.windows.stuckWindows = []
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: shrunken))
    _ = engine.apply(.pid(101), .percent(125))

    // Assert: full screen refuses the zoom without spending the record, so leaving full screen zooms from the real size.
    #expect(World.failure(refused)?.code == .windowInFullScreen)
    #expect(movesAfterTheRefusal == movesBefore)
    #expect(realSizesAfterTheRefusal == [CGSize(width: 900, height: 632)])
    #expect(engine.snapshot.zoom(ofPID: 101)?.appliedPercent == 125)
    #expect(world.journal.journal.entries.filter { $0.state != .record }.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A restart keeps the record of a full-screen window that refused its size")
  func aRestartKeepsTheRecordOfAFullScreenWindowThatRefusedItsSize() {
    // Arrange: the first run of the tool already bound the returning window to its
    // record. The window then enters full screen, and the agent restarts.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let shrunken = CGRect(x: 220, y: 225, width: 720, height: 505)
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: shrunken)
    world.windows.stuckWindows = [31]
    _ = first.handle(.appLaunched(relaunched))
    _ = first.handle(.tick)
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: CGRect(x: 0, y: 0, width: 1728, height: 1117), isFullScreen: true))
    let restarted = world.makeEngine()
    _ = restarted.reapplyRemembered()

    // Act: the launch wait ends after the restart.
    for _ in 1...20 {
      world.clock.advance(2)
      _ = restarted.handle(.tick)
    }

    // Assert: the record already names this very process and window, so losing the
    // in-memory binding must not erase the only copy of its real size.
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.windowNumber) == [31])
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A minimized window that owes its size does not preserve another window's unclaimed record")
  func aMinimizedWindowDoesNotPreserveAnUnclaimedRecord() {
    // Arrange: Homebrew quit at 125% with two windows. Only the first comes back, refuses its real
    // size, and is minimized; the second window never comes back before the wait ends.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, title: "Casks", frame: CGRect(x: 300, y: 225, width: 800, height: 600))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    let shrunken = CGRect(x: 220, y: 225, width: 720, height: 505)
    world.launch(relaunched, window: 31, frame: shrunken)
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: shrunken, isMinimized: true))

    // Act: the wait for the launch ends.
    for _ in 1...20 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }

    // Assert: the bound minimized window keeps its own record; the record no window claimed is spent.
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A launch wait that cannot list the app when it ends keeps the records it cannot judge")
  func aLaunchWaitThatCannotListAtItsEndKeepsRecords() {
    // Arrange: Homebrew quit at 125% with two windows. The first comes back, refuses its real size, and is bound
    // to its record. The second comes back just before the wait ends, before any check can correct it.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, title: "Casks", frame: CGRect(x: 300, y: 225, width: 800, height: 600))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    world.launch(relaunched, window: 32, title: "Casks", frame: CGRect(x: 300, y: 225, width: 640, height: 480))
    world.windows.silentPIDs = [101]
    _ = engine.handle(.windowsChanged(pid: 101))

    // Act: the half minute ends, and the app answers neither the correction look nor the expiry look.
    world.clock.advance(31)
    _ = engine.handle(.tick)

    // Assert: nobody could tell which windows were there, so neither record is spent.
    #expect(
      world.journal.journal.entries.filter { $0.state == .record }.map(\.realFrame.size) == [
        CGSize(width: 900, height: 632),
        CGSize(width: 800, height: 600),
      ])
  }

  @Test("A minimized window that owes its size keeps its record when another window is zoomed")
  func aMinimizedWindowThatOwesItsSizeKeepsItsRecordWhenAnotherWindowIsZoomed() {
    // Arrange: Homebrew quit at 125% and comes back with the shrunken size. Its window refuses the real
    // size, so its record is bound to it; the user then minimizes it and the launch wait ends.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let shrunken = CGRect(x: 220, y: 225, width: 720, height: 505)
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: shrunken)
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: shrunken, isMinimized: true))
    world.clock.advance(31)
    _ = engine.handle(.tick)
    world.launch(relaunched, window: 32, title: "Casks", frame: CGRect(x: 300, y: 225, width: 640, height: 480))

    // Act: the user zooms the visible window while the minimized one still owes its size.
    let firstReply = engine.apply(.pid(101), .percent(125))
    let recordsAfterTheZoom = world.journal.journal.entries.filter { $0.state == .record }.map(\.realFrame.size)
    world.windows.stuckWindows = []
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: shrunken))
    let secondReply = engine.apply(.pid(101), .percent(125))

    // Assert: the first zoom is refused until the owed size is safe; once the window can answer,
    // its real size is the one the zoom starts from.
    #expect(World.failure(firstReply)?.code == .sizeStillOwed)
    #expect(recordsAfterTheZoom == [CGSize(width: 900, height: 632)])
    #expect(World.outcome(secondReply)?.appliedPercent == 125)
    #expect(world.journal.journal.entries.contains { $0.windowNumber == 31 && $0.realFrame.size == CGSize(width: 900, height: 632) })
  }

  @Test("A window that owes its size on another desktop keeps its record when another window is zoomed")
  func aWindowThatOwesItsSizeOnAnotherDesktopKeepsItsRecordWhenAnotherWindowIsZoomed() {
    // Arrange: Homebrew quit at 125% and comes back with the shrunken size. Its window refuses the real
    // size, so its record is bound to it; the user then moves it to another desktop and the launch wait ends.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let shrunken = CGRect(x: 220, y: 225, width: 720, height: 505)
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: shrunken)
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    world.windows.windowsByPID[101] = []
    world.windows.elsewhere = [31]
    world.clock.advance(31)
    _ = engine.handle(.tick)
    world.launch(relaunched, window: 32, title: "Casks", frame: CGRect(x: 300, y: 225, width: 640, height: 480))

    // Act: the user zooms the visible window while the one on another desktop still owes its size.
    let firstReply = engine.apply(.pid(101), .percent(125))
    let recordsAfterTheZoom = world.journal.journal.entries.filter { $0.state == .record }.map(\.realFrame.size)
    world.windows.stuckWindows = []
    world.windows.elsewhere = []
    world.launch(relaunched, window: 31, frame: shrunken)
    let secondReply = engine.apply(.pid(101), .percent(125))

    // Assert: the first zoom is refused until the owed size is safe; once the window is back,
    // its real size is the one the zoom starts from.
    #expect(World.failure(firstReply)?.code == .sizeStillOwed)
    #expect(recordsAfterTheZoom == [CGSize(width: 900, height: 632)])
    #expect(World.outcome(secondReply)?.appliedPercent == 125)
    #expect(world.journal.journal.entries.contains { $0.windowNumber == 31 && $0.realFrame.size == CGSize(width: 900, height: 632) })
  }

  @Test("A minimized window that owes its size keeps its record when the tool restarts before the wait ends")
  func aMinimizedWindowThatOwesItsSizeKeepsItsRecordAfterARestart() {
    // Arrange: the first engine binds the relaunched window's record to it. The user minimizes the
    // window, and the tool starts again with no memory of that binding.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let shrunken = CGRect(x: 220, y: 225, width: 720, height: 505)
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: shrunken)
    world.windows.stuckWindows = [31]
    _ = first.handle(.appLaunched(relaunched))
    _ = first.handle(.tick)
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: shrunken, isMinimized: true))
    let restarted = world.makeEngine()
    _ = restarted.reapplyRemembered()

    // Act: the wait ends in the restarted engine.
    world.clock.advance(31)
    _ = restarted.handle(.tick)

    // Assert: the record was not spent only because the in-memory binding was gone.
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A relaunched window that refused its real size and is on another desktop when the wait ends keeps its record, and gets the size back")
  func aWindowOnAnotherDesktopThatRefusedItsSizeKeepsItsRecord() {
    // Arrange: Homebrew quit at 125% and is launched again with the shrunken size. Its window cannot be resized, and
    // the user moves it to another desktop, where Accessibility does not list it, before the wait ends.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let shrunken = CGRect(x: 220, y: 225, width: 720, height: 505)
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: shrunken)
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    world.windows.windowsByPID[101] = []
    world.windows.elsewhere = [31]

    // Act: the wait ends. Then the window is back on this desktop and takes sizes again, and the user zooms Homebrew.
    for _ in 1...20 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }
    let realSizesOnRecord = world.journal.journal.entries.filter { $0.state == .record }.map(\.realFrame.size)
    world.windows.stuckWindows = []
    world.windows.elsewhere = []
    world.launch(relaunched, window: 31, frame: shrunken)
    _ = engine.apply(.pid(101), .percent(125))

    // Assert: the window server still had the window, so its record stayed. Zoomed, it has its real size on record.
    #expect(engine.snapshot.zoom(ofPID: 101)?.appliedPercent == 125)
    #expect(realSizesOnRecord == [CGSize(width: 900, height: 632)])
    #expect(world.journal.journal.entries.filter { $0.state != .record }.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A bound window that is still on another desktop keeps its record when the tool restarts")
  func aBoundWindowOnAnotherDesktopKeepsItsRecordWhenTheToolRestarts() {
    // Arrange: the relaunched window refuses its real size, so its record is bound;
    // the user moves it to another desktop, and the tool starts again before the wait ends.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.stuckWindows = [31]
    _ = first.handle(.appLaunched(relaunched))
    _ = first.handle(.tick)
    world.windows.windowsByPID[101] = []
    world.windows.elsewhere = [31]
    let restarted = world.makeEngine()
    _ = restarted.reapplyRemembered()

    // Act: the launch wait ends in the new run, where the in-memory binding is gone.
    world.clock.advance(31)
    _ = restarted.handle(.tick)

    // Assert: the window server still has the window, so its real size is not thrown away.
    #expect(world.journal.journal.entries.contains { $0.state == .record && $0.realFrame.size == CGSize(width: 900, height: 632) })
  }

  @Test("A window listed for the first time at the launch deadline gets its real size back")
  func aWindowListedAtTheLaunchDeadlineGetsItsRealSize() {
    // Arrange: two windows are zoomed and quit. One comes back first and refuses its real size, so its record is bound;
    // the second appears only in the fresh listing made as the launch wait expires.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, frame: CGRect(x: 300, y: 200, width: 800, height: 600))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    world.windows.replace(
      WindowInfo(id: 31, pid: 101, title: "Main", frame: CGRect(x: 220, y: 225, width: 720, height: 505), isMinimized: true))
    var listingsAtTheDeadline = 0
    world.windows.beforeListing = {
      listingsAtTheDeadline += 1
      if listingsAtTheDeadline == 2 {
        world.windows.windowsByPID[101, default: []].append(
          WindowInfo(id: 32, pid: 101, title: "Second", frame: CGRect(x: 350, y: 250, width: 640, height: 480)))
      }
    }

    // Act: the first look at this check sees only the bound window; the expiry look sees the second one too.
    world.clock.advance(31)
    _ = engine.handle(.tick)

    // Assert: the second window is evidence that it came back, not a reason to spend its record untouched.
    #expect(world.windows.frame(of: 32)?.size == CGSize(width: 800, height: 600))
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A launch wait that ends after the desktop changes does not spend records on a stale listing")
  func aLaunchWaitThatEndsAfterTheDesktopChangesDoesNotSpendRecordsOnAStaleListing() {
    // Arrange: Homebrew quit at 125% with two windows. The first comes back, refuses its real size, and is
    // minimized in the listing the engine remembers. The user then changes desktops and Homebrew stops answering.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(homebrew, window: 12, title: "Casks", frame: CGRect(x: 300, y: 225, width: 800, height: 600))
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    world.windows.replace(
      WindowInfo(id: 31, pid: 101, title: "Main", frame: CGRect(x: 220, y: 225, width: 720, height: 505), isMinimized: true))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.windows.windowsByPID[101] = []
    world.windows.elsewhere = [31]

    // Act: the desktop changes, and the app answers no fresh listing before the wait ends.
    _ = engine.handle(.desktopChanged)
    world.windows.silentPIDs = [101]
    world.clock.advance(31)
    _ = engine.handle(.tick)

    // Assert: the listing came from the desktop before the change, so neither record is spent on it.
    #expect(
      world.journal.journal.entries.filter { $0.state == .record }.map(\.realFrame.size) == [
        CGSize(width: 900, height: 632),
        CGSize(width: 800, height: 600),
      ])
  }

  @Test("The record of a relaunched window that refused its real size is dropped when the window closed before the wait ends")
  func aClosedWindowThatRefusedItsSizeLosesItsRecord() {
    // Arrange: as above, but the window closes before the wait ends.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let shrunken = CGRect(x: 220, y: 225, width: 720, height: 505)
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: shrunken)
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    world.windows.windowsByPID[101] = []

    // Act: the wait ends.
    for _ in 1...20 {
      world.clock.advance(2)
      _ = engine.handle(.tick)
    }

    // Assert: no window is left that the size could be given back to.
    #expect(world.journal.journal.entries.isEmpty)
  }

  @Test("A relaunched window that refused its real size and is minimized keeps its record when its app does not answer at the end of the wait")
  func aMinimizedWindowOfASilentAppKeepsItsRecord() {
    // Arrange: Homebrew quit at 125% and is launched again with the shrunken size. Its window cannot be resized, and
    // the user minimizes it. Then Homebrew stops answering.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let shrunken = CGRect(x: 220, y: 225, width: 720, height: 505)
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: shrunken)
    world.windows.stuckWindows = [31]
    _ = engine.handle(.appLaunched(relaunched))
    _ = engine.handle(.tick)
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: shrunken, isMinimized: true))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.windows.silentPIDs = [101]

    // Act: the wait ends.
    world.clock.advance(31)
    _ = engine.handle(.tick)

    // Assert: nobody knows whether the window is still there, so the size it is owed stays on record.
    #expect(world.journal.journal.entries.filter { $0.state == .record }.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  // Value: protects=the record of a window whose return cannot be ruled out is kept when the app does not answer at the end of the wait;
  // fails_when=a record that no listed window claimed is spent on the evidence of a stale listing;
  // why_new=applications can create windows without sending a change notice; seam=none;
  // no_claim=why a real app stops answering (FakeWindows.silentPIDs stands in)
  @Test("The record of a window whose return cannot be ruled out is kept when its app does not answer at the end of the wait")
  func aRecordWhoseWindowMayHaveReturnedIsKeptWhenTheAppIsSilentAtTheEndOfTheWait() {
    // Arrange: Homebrew quit at 125%, and its remembered zoom was reset since. It is launched again, and its only window is
    // another one than the window on record. The app answers at the first check, and then stops answering.
    let world = worldAfterAQuitAt125(remembering: 100)
    world.windows.windowsByPID[101] = [WindowInfo(id: 43, pid: 101, title: "Casks", frame: CGRect(x: 300, y: 225, width: 800, height: 600))]
    let engine = world.makeEngine()
    _ = engine.handle(.appLaunched(AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")))
    _ = engine.handle(.tick)
    let recordsWhileWaiting = world.journal.journal.entries.map(\.state)
    world.windows.silentPIDs = [101]

    // Act: the wait ends.
    world.clock.advance(31)
    _ = engine.handle(.tick)

    // Assert: the listing is stale now, so it is no evidence that the window never came back.
    #expect(recordsWhileWaiting == [.record])
    #expect(world.journal.journal.entries.map(\.state) == [.record])
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("When a level's capture stops, its apps are put back and the failure is reported as MS3002")
  func aStoppedCaptureRestoresTheLevel() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))

    // Act
    let notices = engine.handle(.captureFailed(LevelKey(realDisplayID: 1, percent: 125)))

    // Assert
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(notices.count == 1)
    if case .failure(let failure)? = notices.first {
      #expect(failure.code == .captureFailed)
    } else {
      Issue.record("expected a failure notice")
    }
  }

  @Test("When a level's capture stops and a window cannot be put back, the failure names that window instead of saying the windows are back")
  func aStoppedCaptureNamesTheWindowThatIsStillAway() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, title: "Formulae", frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.stuckWindows = [11]

    // Act
    let notices = engine.handle(.captureFailed(LevelKey(realDisplayID: 1, percent: 125)))

    // Assert
    if case .failure(let failure)? = notices.first {
      #expect(
        failure.restore
          == RestoreReport(restored: 0, missing: [RestoreReport.Missing(appName: "Homebrew", bundleID: "sh.brew.app", title: "Formulae")]))
    } else {
      Issue.record("expected a failure notice")
    }
  }

  @Test("While a launched app with a remembered zoom has no window yet, the periodic check runs, and the app is zoomed once its window is there")
  func aLaunchedAppIsWaitedFor() {
    // Arrange: an earlier run remembered 125% for Homebrew; nothing is zoomed now.
    let world = World()
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    world.apps.running = [homebrew]
    let engine = world.makeEngine()
    let beforeTheLaunch = engine.snapshot.needsPeriodicCheck

    // Act
    _ = engine.handle(.appLaunched(homebrew))
    let whileWaiting = engine.snapshot.needsPeriodicCheck
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = engine.handle(.tick)

    // Assert: without the check nothing would look again until the user switched apps.
    #expect(beforeTheLaunch == false)
    #expect(whileWaiting == true)
    #expect(world.windows.frame(of: 11) == CGRect(x: 10176, y: 2184, width: 720, height: 505))
  }

  @Test("When the tool starts while an app with shrunken windows does not answer, the app's record is kept for the next look")
  func aSilentAppKeepsItsRecords() {
    // Arrange: Homebrew quit at 125% and is running again with the shrunken size it saved.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.windows.silentPIDs = [101]
    // The tool starts again: a new engine, which has the record from the journal only.
    let restarted = world.makeEngine()

    // Act: the first look gets no answer; the second one does.
    _ = restarted.reapplyRemembered()
    let recordsAfterTheSilence = world.journal.journal.entries.filter { $0.state == .record }.count
    world.windows.silentPIDs = []
    let movesBefore = world.windows.moves.count
    _ = restarted.reapplyRemembered()

    // Assert: the window gets its real size back before it is zoomed again.
    #expect(recordsAfterTheSilence == 1)
    #expect(world.windows.moves.dropFirst(movesBefore).first?.window == 31)
    #expect(world.windows.moves.dropFirst(movesBefore).first?.frame == fixtureFrame)
  }

  @Test("Displays that settle while the session is still paused zoom nothing; the remembered zoom comes back when the session does")
  func settledDisplaysDoNotEndASessionPause() {
    // Arrange: Homebrew's 125% is remembered. The session is switched away, and the displays change and settle meanwhile.
    let world = World()
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 125 }
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.handle(.sessionWillPause)
    _ = engine.handle(.displaysChanging)

    // Act
    _ = engine.handle(.displaysSettled)
    let frameWhilePaused = world.windows.frame(of: 11)
    _ = engine.handle(.sessionResumed)

    // Assert
    #expect(frameWhilePaused == fixtureFrame)
    #expect(engine.snapshot.apps.map(\.appliedPercent) == [125])
  }

  @Test("An app that does not answer when its level's picture fails is no longer zoomed: a window it opens later stays where it is")
  func anAppThatDoesNotAnswerAtACaptureFailureIsNotZoomedAnyMore() {
    // Arrange: Homebrew at 125% stops answering, and then the capture of its level ends.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.silentPIDs = [100]
    _ = engine.handle(.captureFailed(LevelKey(realDisplayID: 1, percent: 125)))
    world.windows.silentPIDs = []
    world.launch(homebrew, window: 12, title: "Settings", frame: CGRect(x: 300, y: 300, width: 600, height: 400))

    // Act
    _ = engine.handle(.tick)

    // Assert: taken in, it would sit on a level whose picture is gone.
    #expect(world.windows.frame(of: 12) == CGRect(x: 300, y: 300, width: 600, height: 400))
    #expect(engine.snapshot.apps.isEmpty)
  }
}

@Suite("Rapid key presses")
struct EngineHeldRevealTests {
  @Test("When the step after a held one fails, the picture of the held step is shown")
  func aFailedStepShowsTheHeldPicture() {
    // Arrange: 110% is in place with its picture held back for the next press,
    // and no display can be made for 125%.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    engine.shouldHoldReveal = { _ in true }
    _ = engine.apply(.frontmost, .zoomIn)
    world.displays.failingPercents = [125]

    // Act
    let reply = engine.apply(.frontmost, .zoomIn)

    // Assert
    #expect(World.failure(reply)?.code == .virtualDisplayUnavailable)
    #expect(world.presentation.presented.map(\.key) == [LevelKey(realDisplayID: 1, percent: 110)])
    #expect(engine.hasHeldReveal(pid: 100) == false)
    #expect(engine.snapshot.zoom(ofPID: 100)?.appliedPercent == 110)
  }

  @Test("An app that quits while its picture is held back leaves no place on screen where clicks are swallowed")
  func aQuitEndsTheHoldOnClicks() {
    // Arrange: Homebrew's step is done, and its picture waits for further key presses.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    engine.shouldHoldReveal = { _ in true }
    _ = engine.apply(.frontmost, .percent(125))
    let heldBack = engine.snapshot.covered

    // Act: the app quits.
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = engine.handle(.appTerminated(pid: 100))

    // Assert: its stills are gone, and nothing is held back where they were.
    #expect(heldBack == [fixtureFrame])
    #expect(engine.snapshot.covered == [])
    #expect(engine.hasHeldReveal(pid: 100) == false)
    #expect(world.presentation.uncovers == 1)
  }

  @Test("A picture that fails while a step is held back leaves no place on screen where clicks are swallowed")
  func aFailedPictureEndsTheHoldOnClicks() {
    // Arrange: Homebrew's step is done, and its picture waits for further key presses.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    engine.shouldHoldReveal = { _ in true }
    _ = engine.apply(.frontmost, .percent(125))
    let heldBack = engine.snapshot.covered

    // Act: the level's capture ends by itself.
    _ = engine.handle(.captureFailed(LevelKey(realDisplayID: 1, percent: 125)))

    // Assert: the window is back, its stills are gone, and nothing is held back where they were.
    #expect(heldBack == [fixtureFrame])
    #expect(world.windows.frame(of: 11) == fixtureFrame)
    #expect(engine.snapshot.covered == [])
    #expect(engine.hasHeldReveal(pid: 100) == false)
    #expect(world.presentation.uncovers == 1)
  }

  @Test("A step of one app does not end the hold on clicks over another app's stills")
  func anotherAppsStepLeavesTheHoldInPlace() {
    // Arrange: Homebrew's step is done and its picture is held back for more key presses.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    world.launch(notes, window: 21, frame: CGRect(x: 300, y: 300, width: 700, height: 500))
    let engine = world.makeEngine()
    engine.shouldHoldReveal = { pid in pid == 100 }
    _ = engine.apply(.pid(100), .percent(125))

    // Act: a step of Notes runs from its stills to its picture.
    _ = engine.apply(.pid(200), .percent(125))

    // Assert: clicks on Homebrew's still are held back as before.
    #expect(engine.snapshot.covered == [fixtureFrame])
    #expect(engine.hasHeldReveal(pid: 100) == true)
  }

  @Test("While more presses are waiting, the in-between picture is not shown and clicks stay held")
  func theRevealIsHeldWhilePressesWait() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    engine.shouldHoldReveal = { _ in true }

    // Act
    _ = engine.apply(.frontmost, .zoomIn)

    // Assert
    #expect(world.presentation.presented.isEmpty)
    #expect(engine.snapshot.covered == [fixtureFrame])
    #expect(engine.hasHeldReveal(pid: 100) == true)
  }

  @Test("When the waiting presses change nothing, the held picture is shown and clicks are let through again")
  func aHeldRevealCanBeCompleted() {
    // Arrange
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    engine.shouldHoldReveal = { _ in true }
    _ = engine.apply(.frontmost, .zoomIn)

    // Act
    let failure = engine.completeHeldReveal(pid: 100)

    // Assert
    #expect(failure == nil)
    #expect(world.presentation.presented.count == 1)
    #expect(engine.snapshot.covered.isEmpty)
    #expect(engine.hasHeldReveal(pid: 100) == false)
  }

  @Test("Five rapid zoom-in presses from 100% end at 175% as one merged step")
  func rapidPressesMerge() {
    // Arrange: the first press ran and left the app at 110%; four more arrived meanwhile.
    var merger = IntentMerger()
    for _ in 0..<4 { merger.push(.zoomIn, for: 100) }

    // Act
    let merged = merger.merged(for: 100, appliedPercent: 110)

    // Assert
    #expect(merged == .percent(175))
    #expect(merger.hasPending(for: 100) == false)
  }

  @Test("A zoom in followed by a zoom out cancel out")
  func oppositePressesCancel() {
    // Arrange
    var merger = IntentMerger()
    merger.push(.zoomIn, for: 100)
    merger.push(.zoomOut, for: 100)

    // Act
    let merged = merger.merged(for: 100, appliedPercent: 110)

    // Assert
    #expect(merged == nil)
  }

  @Test("A single waiting press keeps its own meaning")
  func aLonePressIsNotRewritten() {
    // Arrange
    var merger = IntentMerger()
    merger.push(.zoomIn, for: 100)

    // Act
    let merged = merger.merged(for: 100, appliedPercent: 148)

    // Assert
    #expect(merged == .zoomIn)
  }

  @Test("Presses that add up to one step in are tried as a step in, also at a fitted maximum where the percentage is already on record")
  func pressesThatAddUpToOneStepInAreAStepIn() {
    // Arrange: 150% was asked for and fitted to 148%. In, out and in again arrive while a step runs.
    var merger = IntentMerger()
    merger.push(.zoomIn, for: 100)
    merger.push(.zoomOut, for: 100)
    merger.push(.zoomIn, for: 100)

    // Act
    let merged = merger.merged(for: 100, appliedPercent: 148)

    // Assert: `.percent(150)` would be taken for a repeat of what the app has, and nothing would be tried.
    #expect(merged == .zoomIn)
  }

  @Test("A launch whose zoom left a window away is not tried again after the user resized that window")
  func aLaunchsZoomStopsWhenItLeavesAWindowOwed() {
    // Arrange: Homebrew quit at 125%, which is remembered. The tool starts again while Homebrew runs without a
    // window. Its window opens with the shrunken size and gets its real size back. At the next check the launch's
    // zoom moves it out, no live picture comes, and the window stops answering right after its move back.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let first = world.makeEngine()
    _ = first.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    _ = first.handle(.appTerminated(pid: 100))
    let relaunched = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.apps.running = [relaunched]
    world.apps.front = relaunched
    let engine = world.makeEngine()
    world.pointer.running = false
    _ = engine.reapplyRemembered()
    world.launch(relaunched, window: 31, frame: CGRect(x: 220, y: 225, width: 720, height: 505))
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.pointer.running = true
    world.presentation.presentError = PresentationError.captureFailed("no live frame")
    var movesSeen = 0
    world.windows.beforeMove = {
      movesSeen += 1
      if movesSeen == 2 { world.windows.movesThenFails = [31] }
    }
    world.clock.advance(2)
    _ = engine.handle(.tick)
    world.windows.beforeMove = nil
    world.presentation.presentError = nil
    let usersFrame = CGRect(x: 240, y: 220, width: 1050, height: 704)
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: usersFrame))
    let movesBefore = world.windows.moves.count
    let windowOwedBefore = engine.snapshot.hasUnresolvedWindows

    // Act: the next check.
    world.clock.advance(2)
    let notices = engine.handle(.tick)

    // Assert: the window owed its frame before the check. Nothing moves it against the user's hand.
    #expect(windowOwedBefore == true)
    #expect(world.windows.moves.count == movesBefore)
    #expect(world.windows.frame(of: 31) == usersFrame)
    #expect(engine.snapshot.apps.isEmpty)
    #expect(notices.isEmpty)
  }

  @Test("A repaired record is not lent to a copy that was already running when its process ended")
  func aRepairedRecordIsNotLentToASibling() {
    // Arrange: Homebrew's first copy is zoomed to 125%. A second copy already runs with a window that happens
    // to have the shrunken size. The journal then becomes unreadable, the tool starts again, and the first copy ends.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    let sibling = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(sibling, window: 21, frame: CGRect(x: 40, y: 60, width: 720, height: 505))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 100 }
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    let engine = world.makeEngine()
    world.windows.windowsByPID[100] = []
    world.apps.running.removeAll { $0.pid == 100 }
    _ = engine.handle(.appTerminated(pid: 100))

    // Act: the journal is repaired, the late launch notice of the copy that ran all along arrives, and a check comes.
    world.journal.loadError = nil
    _ = engine.restoreAll(reason: .userRequest)
    _ = engine.handle(.appLaunched(sibling))
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the copy keeps the frame its user sees; the record waits for the app that really comes back.
    #expect(world.windows.frame(of: 21) == CGRect(x: 40, y: 60, width: 720, height: 505))
    #expect(engine.currentJournal.entries.filter { $0.state == .record }.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A damaged journal keeps a copy's ownership when another app reuses the ended process number")
  func aDamagedJournalKeepsOwnershipAcrossProcessNumberReuse() {
    // Arrange: a sibling already runs when the zoomed copy ends while the journal is damaged. An unrelated
    // app then reuses that process number and ends before the record is repaired.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    let sibling = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(sibling, window: 21, frame: CGRect(x: 40, y: 60, width: 720, height: 505))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 100 }
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    let engine = world.makeEngine()
    world.windows.windowsByPID[100] = []
    world.apps.running.removeAll { $0.pid == 100 }
    _ = engine.handle(.appTerminated(pid: 100))
    let reused = AppIdentity(pid: 100, bundleID: "com.example.notes", name: "Notes")
    world.apps.running.append(reused)
    _ = engine.handle(.appLaunched(reused))
    world.apps.running.removeAll { $0.pid == 100 }
    _ = engine.handle(.appTerminated(pid: 100))

    // Act: the journal is repaired, the sibling's late launch notice arrives, and a check comes.
    world.journal.loadError = nil
    _ = engine.restoreAll(reason: .userRequest)
    _ = engine.handle(.appLaunched(sibling))
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the reused process number does not make the long-running sibling the successor.
    #expect(world.windows.frame(of: 21) == CGRect(x: 40, y: 60, width: 720, height: 505))
    #expect(engine.currentJournal.entries.filter { $0.state == .record }.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A repaired record does not keep a level nobody uses")
  func aRepairedRecordKeepsNoEmptyLevel() {
    // Arrange: Homebrew quit while zoomed, but its end was never told. The journal is damaged at the next start.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    let engine = world.makeEngine()

    // Act: the journal is repaired and taken over.
    world.journal.loadError = nil
    _ = engine.restoreAll(reason: .userRequest)

    // Assert: the zoomed process is a record, and the virtual display of the run that ended is gone.
    #expect(engine.currentJournal.entries.map(\.state) == [.record])
    #expect(engine.currentJournal.levels.isEmpty)
    #expect(world.displays.removed == [1001])
  }

  @Test("A repaired record keeps its ownership when an older record reused its process number for another app")
  func aRepairedRecordKeepsItsOwnershipAcrossAReusedProcessNumber() {
    // Arrange: Homebrew was zoomed as process 100. The journal also has an older record in which process
    // number 100 belonged to Notes, and it comes first. The active Homebrew entry is the one the repair must own.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    let staleNotesRecord = JournalEntry(
      pid: 100, bundleID: "com.example.notes", appName: "Notes", windowNumber: 99, title: "",
      realFrame: CGRect(x: 500, y: 300, width: 800, height: 600), realDisplayID: 1, realDisplayUUID: "DISPLAY-1",
      relativeFrame: CGRect(x: 500, y: 267, width: 800, height: 600), percent: 125,
      zoomedFrame: CGRect(x: 10176, y: 2184, width: 640, height: 480), state: .record, stateSince: Date(timeIntervalSince1970: 0))
    world.journal.journal.entries.insert(staleNotesRecord, at: 0)
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    let firstCopy = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    let secondCopy = AppIdentity(pid: 102, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(firstCopy, window: 31, frame: CGRect(x: 40, y: 60, width: 800, height: 600))
    world.launch(secondCopy, window: 32, frame: CGRect(x: 80, y: 90, width: 800, height: 600))
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    world.journal.quarantinedTo = nil
    let engine = world.makeEngine()

    // Act: the journal is repaired, and one of the two copies is zoomed although none of its windows matches the record.
    world.journal.loadError = nil
    _ = engine.restoreAll(reason: .userRequest)
    _ = engine.apply(.pid(101), .percent(125))

    // Assert: both copies may have been beside the end, so the unclaimed record is not spent by either one.
    #expect(world.journal.journal.entries.contains { $0.state == .record && $0.bundleID == "sh.brew.app" && $0.windowNumber == 11 })
  }

  @Test("A reused process number does not retire a live app's active window with a stale entry")
  func aReusedProcessNumberDoesNotRetireALiveAppsActiveWindow() {
    // Arrange: process 100 is Homebrew now. The journal also holds an unresolved entry of Notes,
    // whose older use of process 100 ended. Only the stale entry is selected for an unresolved retry.
    let world = World()
    let zoomed = CGRect(x: 10176, y: 2184, width: 720, height: 505)
    world.launch(homebrew, window: 11, frame: zoomed)
    let activeHomebrew = JournalEntry(
      pid: 100, bundleID: "sh.brew.app", appName: "Homebrew", windowNumber: 11, title: "Main",
      realFrame: fixtureFrame, realDisplayID: 1, realDisplayUUID: "DISPLAY-1",
      relativeFrame: CGRect(x: 220, y: 192, width: 900, height: 632), percent: 125,
      zoomedFrame: zoomed, state: .active, stateSince: Date(timeIntervalSince1970: 1_800_000_000),
      realDisplayBounds: testDisplay.bounds)
    let staleNotes = JournalEntry(
      pid: 100, bundleID: "com.example.notes", appName: "Notes", windowNumber: 99, title: "",
      realFrame: CGRect(x: 500, y: 300, width: 800, height: 600), realDisplayID: 1, realDisplayUUID: "DISPLAY-1",
      relativeFrame: CGRect(x: 500, y: 267, width: 800, height: 600), percent: 125,
      zoomedFrame: CGRect(x: 10176, y: 2184, width: 640, height: 480), state: .unresolved,
      stateSince: Date(timeIntervalSince1970: 1_800_000_000), realDisplayBounds: testDisplay.bounds)
    world.journal.journal.entries = [staleNotes, activeHomebrew]
    let engine = world.makeEngine()

    // Act
    _ = engine.retryUnresolved()

    // Assert: the ended Notes process is retired, but the live Homebrew window stays active evidence.
    #expect(!engine.currentJournal.entries.contains { $0.windowNumber == 99 && $0.state != .record })
    #expect(engine.currentJournal.entries.contains { $0.windowNumber == 11 && $0.bundleID == "sh.brew.app" && $0.state == .active })
    #expect(world.windows.frame(of: 11) == zoomed)
  }

  @Test("A repaired record keeps a level whose display still holds a window evacuation cannot reach")
  func aRepairedRecordKeepsAnOccupiedLevel() {
    // Arrange: Homebrew quit while zoomed, but its end was never told. The journal is damaged at the next start,
    // and a window that is not in the record still sits on the level's display on another desktop.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    let engine = world.makeEngine()
    let key = LevelKey(realDisplayID: 1, percent: 125)
    world.displays.evacuationLeft[key] = 1

    // Act: the journal is repaired and taken over.
    world.journal.loadError = nil
    _ = engine.restoreAll(reason: .userRequest)

    // Assert: the zoomed process is a record, but the display is not removed beneath the window on it.
    #expect(engine.currentJournal.entries.map(\.state) == [.record])
    #expect(engine.currentJournal.levels.isEmpty == false)
    #expect(world.displays.removed.isEmpty)
  }

  @Test("A level kept for a foreign window stops its live picture")
  func aLevelKeptForAForeignWindowStopsItsLivePicture() {
    // Arrange: a foreign window keeps the level's display, although no zoomed window is left on record.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    let engine = world.makeEngine()
    let key = LevelKey(realDisplayID: 1, percent: 125)
    world.displays.evacuationLeft[key] = 1

    // Act: the journal is repaired and every window on record becomes a record.
    world.journal.loadError = nil
    _ = engine.restoreAll(reason: .userRequest)

    // Assert: the display stays for the foreign window, but capturing its level stops with the last zoomed member.
    #expect(world.displays.removed.isEmpty)
    #expect(engine.currentJournal.levels.isEmpty == false)
    #expect(world.presentation.dismissed.contains(key))
  }

  @Test("A level kept for a foreign window is removed once that window can leave")
  func aLevelKeptForAForeignWindowIsTriedAgain() {
    // Arrange: a repaired record leaves no window outstanding, but a foreign window keeps its level's display.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    let engine = world.makeEngine()
    let key = LevelKey(realDisplayID: 1, percent: 125)
    world.displays.evacuationLeft[key] = 1
    world.journal.loadError = nil
    _ = engine.restoreAll(reason: .userRequest)
    let checkWasNeeded = engine.snapshot.needsPeriodicCheck

    // Act: the foreign window can leave later, and a periodic check comes.
    world.displays.evacuationLeft[key] = 0
    world.clock.advance(2)
    _ = engine.handle(.tick)

    // Assert: the empty display does not stay behind for good.
    #expect(checkWasNeeded)
    #expect(engine.currentJournal.levels.isEmpty)
    #expect(world.displays.removed.isEmpty == false)
    #expect(engine.snapshot.needsPeriodicCheck == false)
  }

  @Test("A restore includes recovery evidence imported while an ended process is cleaned up")
  func aRestoreIncludesEvidenceImportedDuringCleanup() {
    // Arrange: one active entry belongs to a process that is gone. Cleaning it up writes the journal,
    // and that write imports an active entry for another app that is still running.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running.removeAll { $0.pid == 100 }
    let running = AppIdentity(pid: 101, bundleID: "com.example.notes", name: "Notes")
    let zoomedFrame = CGRect(x: 10176, y: 2184, width: 720, height: 505)
    let realFrame = CGRect(x: 500, y: 300, width: 900, height: 632)
    world.launch(running, window: 21, title: "Imported", frame: zoomedFrame)
    let imported = JournalEntry(
      pid: 101, bundleID: running.bundleID, appName: running.name, windowNumber: 21, title: "",
      realFrame: realFrame, realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: realFrame,
      percent: 125, zoomedFrame: zoomedFrame, state: .active, stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    world.journal.replacementEvidence = Journal(entries: [imported])
    let movesBefore = world.windows.moves.count

    // Act
    let report = engine.restoreAll(reason: .userRequest)

    // Assert: the imported window is part of this restore, not invisible to its success report.
    #expect(report.restored == 1)
    #expect(report.missing.isEmpty)
    #expect(world.windows.moves.dropFirst(movesBefore).map(\.window) == [21])
    #expect(world.windows.frame(of: 21) == realFrame)
  }

  @Test("A restore does not apply an older record for a window it already put back")
  func aRestoreDoesNotApplyAnOlderRecordForAWindowItAlreadyPutBack() {
    // Arrange: the live journal names the window's current real frame. A replacement
    // folder still holds an older record of that same window, which the final write imports.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    guard var older = world.journal.journal.entries.first(where: { $0.windowNumber == 11 }) else {
      Issue.record("the zoom wrote no journal entry")
      return
    }
    older.realFrame = CGRect(x: 500, y: 300, width: 900, height: 632)
    world.journal.replacementEvidence = Journal(entries: [older], levels: world.journal.journal.levels)
    let movesBefore = world.windows.moves.count

    // Act
    let report = engine.restoreAll(reason: .userRequest)

    // Assert: the older duplicate is recovery evidence already superseded by this restore.
    #expect(report.restored == 1)
    #expect(world.windows.windowsByPID[100]?.first?.frame == fixtureFrame)
    #expect(world.windows.moves.dropFirst(movesBefore).map(\.frame) == [fixtureFrame])
  }

  @Test("A restore does not use one process number's entries for another app's windows")
  func aRestoreDoesNotUseOneProcessNumbersEntriesForAnotherAppsWindows() {
    // Arrange: the process number was reused. One entry belongs to the running app;
    // the other belongs to the older process and merely names a window number the new app also uses.
    let world = World()
    world.launch(homebrew, window: 10, title: "Current", frame: CGRect(x: 10176, y: 2184, width: 720, height: 505))
    world.launch(homebrew, window: 11, title: "Other", frame: CGRect(x: 400, y: 300, width: 800, height: 600))
    func entry(window: WindowID, bundleID: String, realFrame: CGRect) -> JournalEntry {
      JournalEntry(
        pid: 100, bundleID: bundleID, appName: "Homebrew", windowNumber: window, title: "", realFrame: realFrame,
        realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: realFrame,
        percent: 125, zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505),
        state: .active, stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    }
    let current = entry(window: 10, bundleID: "sh.brew.app", realFrame: fixtureFrame)
    let older = entry(window: 11, bundleID: "sh.old.app", realFrame: CGRect(x: 500, y: 300, width: 900, height: 632))
    world.journal.journal = Journal(entries: [current, older])
    let engine = world.makeEngine()
    let movesBefore = world.windows.moves.count

    // Act
    let report = engine.restoreAll(reason: .userRequest)

    // Assert: the older process's entry must not move the reused process's window.
    #expect(report.restored == 1)
    #expect(world.windows.moves.dropFirst(movesBefore).map(\.window) == [10])
    #expect(world.windows.windowsByPID[100]?.first { $0.id == 11 }?.frame == CGRect(x: 400, y: 300, width: 800, height: 600))
  }

  @Test("A restore keeps another app's record that shares the running window's numbers")
  func aRestoreKeepsAnotherAppsRecordThatSharesTheRunningWindowsNumbers() {
    // Arrange: the process number and window number were reused. The running app's
    // entry comes first; the older app's entry names the same numbers.
    let world = World()
    world.launch(homebrew, window: 11, frame: CGRect(x: 10176, y: 2184, width: 720, height: 505))
    func entry(bundleID: String, realFrame: CGRect) -> JournalEntry {
      JournalEntry(
        pid: 100, bundleID: bundleID, appName: "Homebrew", windowNumber: 11, title: "", realFrame: realFrame,
        realDisplayID: 1, realDisplayUUID: "DISPLAY-1", relativeFrame: realFrame,
        percent: 125, zoomedFrame: CGRect(x: 10176, y: 2184, width: 720, height: 505),
        state: .active, stateSince: Date(timeIntervalSince1970: 1_800_000_000))
    }
    let current = entry(bundleID: "sh.brew.app", realFrame: fixtureFrame)
    let older = entry(bundleID: "sh.old.app", realFrame: CGRect(x: 500, y: 300, width: 900, height: 632))
    world.journal.journal = Journal(entries: [current, older])
    let engine = world.makeEngine()

    // Act
    let report = engine.restoreAll(reason: .userRequest)

    // Assert: restoring the running app's window must not erase the older app's evidence.
    #expect(report.restored == 1)
    #expect(engine.currentJournal.entries.count == 1)
    #expect(engine.currentJournal.entries.first?.bundleID == "sh.old.app")
    #expect(engine.currentJournal.entries.first?.state == .record)
  }

  @Test("A foreign window evacuated during a restore counts as restored")
  func aForeignWindowEvacuatedDuringARestoreCountsAsRestored() {
    // Arrange: a foreign window first keeps the level's display, then becomes reachable.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    let engine = world.makeEngine()
    let key = LevelKey(realDisplayID: 1, percent: 125)
    world.displays.evacuationLeft[key] = 1
    world.journal.loadError = nil
    _ = engine.restoreAll(reason: .userRequest)

    // Act: the next user-requested restore can move that foreign window back and remove the empty level.
    world.displays.evacuationLeft[key] = 0
    world.displays.evacuationMoved[key] = 1
    let report = engine.restoreAll(reason: .userRequest)

    // Assert: the restore did not move a window only to answer that nothing was restored.
    #expect(report.restored == 1)
    #expect(engine.currentJournal.levels.isEmpty)
  }

  @Test("A repaired record is not spent by a copy that was already running when it was taken over")
  func aRepairedRecordIsNotSpentByARunningCopy() {
    // Arrange: as above, but another Homebrew process is already running with only a minimized window.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    _ = world.makeEngine().apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running.removeAll { $0.pid == 100 }
    let runningCopy = AppIdentity(pid: 101, bundleID: "sh.brew.app", name: "Homebrew")
    world.launch(runningCopy, window: 31, frame: CGRect(x: 220, y: 225, width: 560, height: 400))
    world.launch(AppIdentity(pid: 102, bundleID: "sh.brew.app", name: "Homebrew"), window: 32, frame: CGRect(x: 300, y: 225, width: 800, height: 600))
    world.windows.replace(WindowInfo(id: 31, pid: 101, title: "Main", frame: CGRect(x: 220, y: 225, width: 560, height: 400), isMinimized: true))
    world.settings.settings.update("sh.brew.app", name: "Homebrew") { $0.step = 100 }
    world.journal.loadError = JournalError.unreadable(path: "/state/journal.json")
    let engine = world.makeEngine()

    // Act: the journal is repaired, and the running copy is zoomed by hand.
    world.journal.loadError = nil
    _ = engine.restoreAll(reason: .userRequest)
    _ = engine.apply(.pid(101), .percent(125))

    // Assert: nobody saw the minimized window claim the record, so the copy cannot spend it.
    #expect(engine.currentJournal.entries.filter { $0.state == .record }.map(\.realFrame.size) == [CGSize(width: 900, height: 632)])
  }

  @Test("A foreign window that cannot leave is tried again at every periodic check")
  func aForeignWindowThatCannotLeaveIsRetriedAtEveryCheck() {
    // Arrange: a zoomed app's window closes, and a foreign window on the level's
    // display does not answer — the level can neither lose the window nor go away.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.windows.windowsByPID[100] = []
    world.apps.running = []
    let key = LevelKey(realDisplayID: 1, percent: 125)
    world.displays.evacuationLeft[key] = 1
    _ = engine.handle(.appTerminated(pid: 100))
    #expect(engine.currentJournal.levels.map(\.key) == [key], "the stuck window keeps its level")
    world.displays.evacuated = []

    // Act: two periodic checks pass; the window answers at the second one.
    _ = engine.handle(.tick)
    world.displays.evacuationLeft[key] = 0
    _ = engine.handle(.tick)

    // Assert: both checks asked again, and once the window could leave, the level went away.
    #expect(world.displays.evacuated == [key, key], "every periodic check retries the evacuation")
    #expect(engine.currentJournal.levels.isEmpty)
    #expect(world.displays.removed.count == 1)
  }

  @Test("A reset ends the level's pointer session before any window is moved")
  func aResetLeavesTheLevelBeforeMovingWindows() {
    // Arrange: an app zoomed to 125%, as when a reset arrives in the middle of a drag.
    let world = World()
    world.launch(homebrew, window: 11, frame: fixtureFrame)
    let engine = world.makeEngine()
    _ = engine.apply(.frontmost, .percent(125))
    world.order.events = []

    // Act: every window is asked back.
    _ = engine.restoreAll(reason: .userRequest)

    // Assert: the level's pointer session ended before the first move, so a
    // drag in progress is let go of before its window is read and moved (#28).
    #expect(world.order.events.first == "leave")
    #expect(world.order.events.contains("move"))
  }

}
