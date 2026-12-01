import Foundation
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

}
