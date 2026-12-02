import Foundation
import Testing

@testable import MultiScaleCore

@Suite("The drawn cursor's image schedule")
struct CursorImageScheduleTests {
  @Test("A cursor change with the last movement of a series is never lost: a retry is owed")
  func aThrottledReadIsOwedARetry() {
    // Arrange: the image was read just now, and the cursor changes 10 ms later —
    // within the throttle interval, the way an arrow becomes an I-beam at a boundary
    // where the pointer then stops.
    var schedule = CursorImageSchedule(interval: 1.0 / 30)
    let firstAct = schedule.wantRead(at: 1.0)
    #expect(firstAct == .read)

    // Act: the want that would be lost without a trailing retry.
    let act = schedule.wantRead(at: 1.010)

    // Assert: not read now, but owed — one retry after the remaining 23.3 ms.
    guard case .retry(let after) = act else {
      Issue.record("the want was \(act), not a retry")
      return
    }
    #expect(abs(after - (1.0 / 30 - 0.010)) < 0.0001)
  }

  @Test("Only one retry is ever pending: repeated wants change nothing")
  func onlyOneRetryIsPending() {
    // Arrange
    var schedule = CursorImageSchedule(interval: 1.0 / 30)
    _ = schedule.wantRead(at: 1.0)
    _ = schedule.wantRead(at: 1.010)

    // Act + Assert
    let act015 = schedule.wantRead(at: 1.015)
    #expect(act015 == .owed)
    #expect(schedule.retryPending)
  }

  @Test("The retry reads when it fires, so the image is never stale beyond the interval")
  func theRetryReadsWhenItFires() {
    // Arrange
    var schedule = CursorImageSchedule(interval: 1.0 / 30)
    _ = schedule.wantRead(at: 1.0)
    _ = schedule.wantRead(at: 1.010)

    // Act: the retry fires after its delay — the interval has passed since the read.
    let reads = schedule.retryFired(at: 1.010 + (1.0 / 30 - 0.010) + 0.001)

    // Assert
    #expect(reads)
    #expect(!schedule.retryPending)
    // And a want right after is throttled again: the retry really counted as a read.
    let act045 = schedule.wantRead(at: 1.045)
    #expect(act045 != .read)
  }

  @Test("A retry is moot when a read was answered since it was owed")
  func aRetryAfterAFreshReadIsMoot() {
    // Arrange: a retry is owed, but a later want found the interval over and read.
    var schedule = CursorImageSchedule(interval: 1.0 / 30)
    _ = schedule.wantRead(at: 1.0)
    _ = schedule.wantRead(at: 1.010)
    let act040 = schedule.wantRead(at: 1.040)
    #expect(act040 == .read)

    // Act: the pending retry fires now — nothing is left for it.
    let firedRead = schedule.retryFired(at: 1.041)
    #expect(!firedRead)
    #expect(!schedule.retryPending)
  }

  @Test("With no image yet there is no throttle: the first read happens at once")
  func theFirstReadIsImmediate() {
    // Arrange
    var schedule = CursorImageSchedule(interval: 1.0 / 30, lastRead: -.infinity)

    // Act + Assert: however close to the last read the clock says, the first read reads.
    let firstWant = schedule.wantRead(at: 0.001)
    #expect(firstWant == .read)
  }
}
