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

  /// Reads at most one per this many seconds.
  public let interval: TimeInterval
  /// When the last read happened, on the caller's clock.
  public private(set) var lastRead: TimeInterval
  /// Whether a retry is outstanding.
  public private(set) var retryPending = false

  public init(interval: TimeInterval = 1.0 / 30, lastRead: TimeInterval = -.infinity) {
    self.interval = interval
    self.lastRead = lastRead
  }

  /// Decides what a want of a fresh image comes to at `now`.
  public mutating func wantRead(at now: TimeInterval) -> Act {
    if now - lastRead >= interval {
      lastRead = now
      return .read
    }
    if retryPending { return .owed }
    retryPending = true
    return .retry(after: interval - (now - lastRead))
  }

  /// The retry fired. Whether the image must really be read: a want that was
  /// answered since makes the retry moot.
  public mutating func retryFired(at now: TimeInterval) -> Bool {
    retryPending = false
    guard now - lastRead >= interval else { return false }
    lastRead = now
    return true
  }
}
