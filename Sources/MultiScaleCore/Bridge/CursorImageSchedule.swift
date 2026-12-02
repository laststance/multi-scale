import Foundation

/// The schedule of the drawn cursor's image reads, as a pure decision.
///
/// Reading the system cursor costs enough that it is done at most thirty
/// times a second. A read that the throttle turns down must not be lost:
/// the cursor can change with the last movement of a series, and nothing
/// would ever ask again — an arrow over text until the pointer moves. So a
/// turned-down read is owed, and exactly one retry is ever pending.
public struct CursorImageSchedule: Equatable, Sendable {
  /// What a want of a read comes to.
  public enum Act: Equatable, Sendable {
    /// Read the image now.
    case read
    /// The read is owed: ask again after this many seconds. Only one retry
    /// is ever outstanding — a want while one is pending changes nothing.
    case retry(after: TimeInterval)
    /// A retry is already pending; the read is owed to it.
    case owed
  }

  /// What a fired retry comes to.
  public enum RetryAct: Equatable, Sendable {
    /// Read the image now.
    case read
    /// A read was answered since the want was owed: nothing is left to do.
    case moot
    /// The retry fired before the interval had passed — floating-point
    /// rounding of its deadline lands it there — and the read is still
    /// owed: arm it again after this many seconds. Without this the owed
    /// read would be lost for ever, an arrow over text until the pointer
    /// moves (the drawn-cursor finding of #30).
    case rearm(after: TimeInterval)
  }

  /// Reads at most one per this many seconds.
  public let interval: TimeInterval
  /// When the last read happened, on the caller's clock.
  public private(set) var lastRead: TimeInterval
  /// Whether a retry is outstanding.
  public private(set) var retryPending = false
  /// When the first still-unread want was throttled, on the caller's clock:
  /// a read since then has answered everything owed, one before it nothing.
  public private(set) var owedSince: TimeInterval?

  public init(interval: TimeInterval = 1.0 / 30, lastRead: TimeInterval = -.infinity) {
    self.interval = interval
    self.lastRead = lastRead
  }

  /// Decides what a want of a fresh image comes to at `now`.
  public mutating func wantRead(at now: TimeInterval) -> Act {
    if now - lastRead >= interval {
      lastRead = now
      owedSince = nil
      return .read
    }
    if retryPending { return .owed }
    retryPending = true
    owedSince = now
    return .retry(after: interval - (now - lastRead))
  }

  /// The retry fired. What it comes to, by what is still owed: a want that
  /// was answered since makes the retry moot, and a fire before the interval
  /// has passed does not drop the owed read but arms the retry again.
  public mutating func retryFired(at now: TimeInterval) -> RetryAct {
    retryPending = false
    guard let owed = owedSince, lastRead < owed else {
      owedSince = nil
      return .moot
    }
    guard now - lastRead >= interval else {
      retryPending = true
      return .rearm(after: interval - (now - lastRead))
    }
    lastRead = now
    owedSince = nil
    return .read
  }
}
