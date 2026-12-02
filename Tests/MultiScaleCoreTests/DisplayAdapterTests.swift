import Foundation
import MultiScaleCore
import Testing

@testable import MultiScaleApp

@Suite("Displays of another copy")
struct DisplayAdapterTests {
  @Test("A virtual display number reused by another copy is left alone")
  func aReusedVirtualDisplayNumberIsLeftAlone() {
    // Arrange: the journal names display 77, but neither this run's slots nor this keeper holds it.
    let slotIDs: Set<UInt32> = [41, 42]
    let keeperDisplayIDs: [UInt32] = [42, 43]

    // Act
    let ownership = DisplayAdapter.evacuationOwnership(displayID: 77, slotIDs: slotIDs, keeperDisplayIDs: keeperDisplayIDs, onlineDisplayIDs: [41, 42, 77])

    // Assert: touching it could move another copy's windows.
    #expect(ownership == .foreignDisplay)
  }

  @Test("A virtual display held by this copy's keeper may be evacuated")
  func aDisplayHeldByThisKeeperMayBeEvacuated() {
    // Arrange: the display is not a slot of this process, but the keeper of this state folder holds it.
    let slotIDs: Set<UInt32> = [41]
    let keeperDisplayIDs: [UInt32] = [77]

    // Act
    let ownership = DisplayAdapter.evacuationOwnership(displayID: 77, slotIDs: slotIDs, keeperDisplayIDs: keeperDisplayIDs, onlineDisplayIDs: [41, 42, 77])

    // Assert
    #expect(ownership == .ownDisplay)
  }

  @Test("A display whose owner nobody can name is not evacuated")
  func aDisplayOfUnknownOwnershipIsLeftAlone() {
    // Arrange: the keeper gave no list.
    let slotIDs: Set<UInt32> = [41]

    // Act
    let ownership = DisplayAdapter.evacuationOwnership(displayID: 77, slotIDs: slotIDs, keeperDisplayIDs: nil, onlineDisplayIDs: [41, 77])

    // Assert
    #expect(ownership == .unknown)
  }

  @Test("A display confirmed offline is gone even when its owner is unknown")
  func aDisplayConfirmedOfflineIsGoneWhenItsOwnerIsUnknown() {
    // Arrange: the keeper cannot answer, but macOS confirms that the journaled display no longer exists.
    let slotIDs: Set<UInt32> = []

    // Act
    let ownership = DisplayAdapter.evacuationOwnership(displayID: 77, slotIDs: slotIDs, keeperDisplayIDs: nil, onlineDisplayIDs: [1, 2])

    // Assert: nothing can remain on a display that is gone, so its dead level must not block a fresh one.
    #expect(ownership == .displayGone)
  }

  @Test("A cached display slot is not ownership evidence without its keeper")
  func aCachedDisplaySlotIsNotOwnershipEvidenceWithoutItsKeeper() {
    // Arrange: the process remembers display 77 as its slot, but the keeper that owned it is gone.
    let slotIDs: Set<UInt32> = [77]

    // Act
    let ownership = DisplayAdapter.evacuationOwnership(displayID: 77, slotIDs: slotIDs, keeperDisplayIDs: nil, onlineDisplayIDs: [77])

    // Assert: the number may now belong to another copy, so nobody may move its windows.
    #expect(ownership == .unknown)
  }

  @Test("A cached display slot is owned only while its keeper confirms it")
  func aCachedDisplaySlotIsOwnedOnlyWhileItsKeeperConfirmsIt() {
    // Arrange: the process remembers display 77, and its live keeper still holds it.
    let slotIDs: Set<UInt32> = [77]

    // Act
    let ownership = DisplayAdapter.evacuationOwnership(displayID: 77, slotIDs: slotIDs, keeperDisplayIDs: [77], onlineDisplayIDs: [77])

    // Assert
    #expect(ownership == .ownDisplay)
  }

  @Test("A cached display slot is foreign when its keeper no longer holds it")
  func aCachedDisplaySlotIsForeignWhenItsKeeperNoLongerHoldsIt() {
    // Arrange: the number is still online, but this copy's keeper holds no displays.
    let slotIDs: Set<UInt32> = [77]

    // Act
    let ownership = DisplayAdapter.evacuationOwnership(displayID: 77, slotIDs: slotIDs, keeperDisplayIDs: [], onlineDisplayIDs: [77])

    // Assert: another copy may own the reused number now.
    #expect(ownership == .foreignDisplay)
  }

  @Test("A leftover evacuation touches only displays the keeper confirms")
  func aLeftoverEvacuationTouchesOnlyDisplaysTheKeeperConfirms() {
    // Arrange: the process remembers two slots, but only one is still held by this copy's keeper.
    // Act
    let targets = DisplayAdapter.evacuationTargets(displayIDs: [77, 78], keeperDisplayIDs: [78], onlineDisplayIDs: [77, 78])

    // Assert: display 77 may have been reassigned to another copy and is left alone.
    #expect(targets == [78])
  }

  @Test("A leftover evacuation with unknown ownership does not happen")
  func aLeftoverEvacuationWithUnknownOwnershipDoesNotHappen() {
    // Arrange: the keeper cannot say whether the reused display numbers are still this copy's.
    // Act
    let targets = DisplayAdapter.evacuationTargets(displayIDs: [77], keeperDisplayIDs: nil, onlineDisplayIDs: [77])

    // Assert
    #expect(targets == nil)
  }

  @Test("A leftover evacuation omits slots whose displays are gone")
  func aLeftoverEvacuationOmitsSlotsWhoseDisplaysAreGone() {
    // Arrange: the keeper is gone too, but macOS confirms that the cached display no longer exists.
    // Act
    let targets = DisplayAdapter.evacuationTargets(displayIDs: [77], keeperDisplayIDs: nil, onlineDisplayIDs: [41])

    // Assert: there is nothing to move on a display that is gone.
    #expect(targets == [])
  }

  @Test("A failed keeper query leaves historical display ownership unknown")
  func aFailedKeeperQueryLeavesHistoricalDisplayOwnershipUnknown() {
    // Arrange: the keeper gave no list, while macOS still has the display.
    let size = CGSize(width: 1382, height: 897)

    // Act
    let ownership = DisplayAdapter.historicalLevelOwnership(
      displayID: 1001, size: size, keeperDisplays: nil, onlineDisplayIDs: [1001], liveBounds: size)

    // Assert: a failed query is not proof that another copy owns the display.
    #expect(ownership == .unknown)
  }

  @Test("A failed online-display query leaves historical display ownership unknown")
  func aFailedOnlineDisplayQueryLeavesHistoricalDisplayOwnershipUnknown() {
    // Arrange: the keeper confirms the display and its size, but macOS gave no online list.
    let size = CGSize(width: 1382, height: 897)

    // Act
    let ownership = DisplayAdapter.historicalLevelOwnership(
      displayID: 1001, size: size,
      keeperDisplays: [HeldDisplay(id: 1001, serial: 1, width: 1382, height: 897)],
      onlineDisplayIDs: nil, liveBounds: size)

    // Assert: retaining the display is safer than removing it without evacuation evidence.
    #expect(ownership == .unknown)
  }

  @Test("A rearranged display does not evacuate windows from the old coordinates")
  func aRearrangedDisplayDoesNotEvacuateWindowsFromTheOldCoordinates() {
    // Arrange: the journal's virtual display was at x=10000, but the live display
    // of the same size is now at x=20000. A physical monitor can occupy the old place.
    let geometry = LevelGeometry(
      percent: 125, realBounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
      realUsable: CGRect(x: 0, y: 32, width: 1728, height: 1047),
      virtualBounds: CGRect(x: 10000, y: 2000, width: 1382, height: 897),
      virtualUsable: CGRect(x: 10000, y: 2030, width: 1382, height: 867))
    let level = LevelRecord(realDisplayID: 1, percent: 125, virtualDisplayID: 1001, geometry: geometry)
    let physicalStray = ServerWindow(id: 10, layer: 0, owner: 100, frame: CGRect(x: 10100, y: 2100, width: 300, height: 200))
    let virtualStray = ServerWindow(id: 11, layer: 0, owner: 100, frame: CGRect(x: 20100, y: 2100, width: 300, height: 200))
    var moved: [UInt32] = []

    // Act
    let result = DisplayAdapter.foreignEvacuationResult(
      visibleWindows: [physicalStray, virtualStray], level: level,
      liveBounds: CGRect(x: 20000, y: 2000, width: 1382, height: 897),
      moveBack: { window, _, _ in
        moved.append(window)
        return true
      },
      evacuate: { (moved: [], left: 0) })

    // Assert: membership follows the live display, not the historical origin.
    #expect(result?.moved == 1)
    #expect(moved == [11])
  }

  @Test("A visible window covering the whole display is asked to move before the display is called empty")
  func aVisibleWindowCoveringTheWholeDisplayIsAskedToMove() {
    // Arrange: a borderless document window exactly covers the virtual display.
    let geometry = LevelGeometry(
      percent: 125, realBounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
      realUsable: CGRect(x: 0, y: 32, width: 1728, height: 1047),
      virtualBounds: CGRect(x: 10000, y: 2000, width: 1382, height: 897),
      virtualUsable: CGRect(x: 10000, y: 2030, width: 1382, height: 867))
    let level = LevelRecord(realDisplayID: 1, percent: 125, virtualDisplayID: 1001, geometry: geometry)
    let covering = ServerWindow(id: 11, layer: 0, owner: 100, frame: geometry.virtualBounds)
    var asked: [UInt32] = []

    // Act
    let result = DisplayAdapter.foreignEvacuationResult(
      visibleWindows: [covering], level: level, liveBounds: geometry.virtualBounds,
      moveBack: { window, pid, _ in
        asked.append(window)
        return window == 11 && pid == 100
      },
      evacuate: { (moved: [], left: 0) })

    // Assert: moveBack itself asks the app whether this is its window, so size is no reason to skip it.
    #expect(asked == [11])
    #expect(result?.moved == 1)
  }

  @Test("A window covering its whole display remains an evacuation candidate")
  func aWindowCoveringItsWholeDisplayRemainsAnEvacuationCandidate() {
    // Arrange: one borderless document exactly covers the virtual display.
    let home = CGRect(x: 10000, y: 2000, width: 1382, height: 897)
    let covering = ServerWindow(id: 11, layer: 0, owner: 100, frame: home)
    let ordinary = ServerWindow(id: 12, layer: 0, owner: 100, frame: CGRect(x: 10100, y: 2100, width: 300, height: 200))
    let menuStrip = ServerWindow(id: 13, layer: 0, owner: 100, frame: CGRect(x: 10000, y: 2000, width: 1382, height: 24))

    // Act
    let candidates = DisplayAdapter.evacuationCandidates(windows: [covering, ordinary, menuStrip], homes: [home], excludingOwner: 999)

    // Assert: size does not discard the document; the menu-bar strip still stays out.
    #expect(candidates.map { $0.window.id } == [11, 12])
    #expect(candidates.first?.coversHome == true)
  }

  @Test("A full-display window counts as left only after its app confirms ownership")
  func aFullDisplayWindowCountsAsLeftOnlyAfterItsAppConfirmsOwnership() {
    // Arrange: the window server shows a display-sized window, but only the app's listing proves it is a user window.
    let home = CGRect(x: 10000, y: 2000, width: 1382, height: 897)
    let covering = DisplayAdapter.EvacuationCandidate(
      window: ServerWindow(id: 11, layer: 0, owner: 100, frame: home), home: home, coversHome: true)
    let ordinary = DisplayAdapter.EvacuationCandidate(
      window: ServerWindow(id: 12, layer: 0, owner: 100, frame: CGRect(x: 10100, y: 2100, width: 300, height: 200)),
      home: home, coversHome: false)

    // Act / Assert
    #expect(DisplayAdapter.evacuationWindowsLeft([covering], shown: [11], listed: []) == 0)
    #expect(DisplayAdapter.evacuationWindowsLeft([covering], shown: [], listed: [11]) == 1)
    #expect(DisplayAdapter.evacuationWindowsLeft([ordinary], shown: [12], listed: []) == 1)
    #expect(DisplayAdapter.evacuationWindowsLeft([ordinary], shown: [], listed: []) == 0)
  }

  @Test("A window moved home before the final evacuation pass counts as restored")
  func aWindowMovedHomeBeforeTheFinalEvacuationPassCountsAsRestored() {
    // Arrange: one visible stray sits on the level. Its move succeeds, and the later all-desktop pass finds nothing else.
    let geometry = LevelGeometry(
      percent: 125, realBounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
      realUsable: CGRect(x: 0, y: 32, width: 1728, height: 1047),
      virtualBounds: CGRect(x: 10000, y: 2000, width: 1382, height: 897),
      virtualUsable: CGRect(x: 10000, y: 2030, width: 1382, height: 867))
    let level = LevelRecord(realDisplayID: 1, percent: 125, virtualDisplayID: 1001, geometry: geometry)
    let stray = ServerWindow(id: 11, layer: 0, owner: 100, frame: CGRect(x: 10100, y: 2100, width: 300, height: 200))

    // Act
    let result = DisplayAdapter.foreignEvacuationResult(
      visibleWindows: [stray], level: level, liveBounds: geometry.virtualBounds,
      moveBack: { window, pid, _ in window == 11 && pid == 100 },
      evacuate: { (moved: [], left: 0) })

    // Assert: the restore did move one window even though the second pass had nothing left to move.
    #expect(result?.moved == 1)
    #expect(result?.left == 0)
  }

  @Test("A window counted in both evacuation passes is one restored window")
  func aWindowCountedInBothEvacuationPassesIsOneRestoredWindow() {
    // Arrange: the visible move is accepted, but the later pass meets the same window before it has left.
    let geometry = LevelGeometry(
      percent: 125, realBounds: CGRect(x: 0, y: 0, width: 1728, height: 1117),
      realUsable: CGRect(x: 0, y: 32, width: 1728, height: 1047),
      virtualBounds: CGRect(x: 10000, y: 2000, width: 1382, height: 897),
      virtualUsable: CGRect(x: 10000, y: 2030, width: 1382, height: 867))
    let level = LevelRecord(realDisplayID: 1, percent: 125, virtualDisplayID: 1001, geometry: geometry)
    let stray = ServerWindow(id: 11, layer: 0, owner: 100, frame: CGRect(x: 10100, y: 2100, width: 300, height: 200))

    // Act
    let result = DisplayAdapter.foreignEvacuationResult(
      visibleWindows: [stray], level: level, liveBounds: geometry.virtualBounds,
      moveBack: { _, _, _ in true },
      evacuate: { (moved: [11], left: 0) })

    // Assert: both passes agree about one window; they do not make it two.
    #expect(result?.moved == 1)
    #expect(result?.left == 0)
  }

}
