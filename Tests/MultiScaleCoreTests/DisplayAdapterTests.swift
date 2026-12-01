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
    let ownership = DisplayAdapter.evacuationOwnership(displayID: 77, slotIDs: slotIDs, keeperDisplayIDs: keeperDisplayIDs)

    // Assert: touching it could move another copy's windows.
    #expect(ownership == .foreignDisplay)
  }

  @Test("A virtual display held by this copy's keeper may be evacuated")
  func aDisplayHeldByThisKeeperMayBeEvacuated() {
    // Arrange: the display is not a slot of this process, but the keeper of this state folder holds it.
    let slotIDs: Set<UInt32> = [41]
    let keeperDisplayIDs: [UInt32] = [77]

    // Act
    let ownership = DisplayAdapter.evacuationOwnership(displayID: 77, slotIDs: slotIDs, keeperDisplayIDs: keeperDisplayIDs)

    // Assert
    #expect(ownership == .ownDisplay)
  }

  @Test("A display whose owner nobody can name is not evacuated")
  func aDisplayOfUnknownOwnershipIsLeftAlone() {
    // Arrange: the keeper gave no list.
    let slotIDs: Set<UInt32> = [41]

    // Act
    let ownership = DisplayAdapter.evacuationOwnership(displayID: 77, slotIDs: slotIDs, keeperDisplayIDs: nil)

    // Assert
    #expect(ownership == .unknown)
  }
}
