import Foundation

/// The places a server has for requests that are being answered at once.
///
/// The agent answers each request on a thread of its own, with a socket of
/// its own, until the answer is written. A client that asks again and again
/// while the engine is busy (the command line gives up after 60 seconds and
/// can be started anew) would be given more and more of them. With a fixed
/// number of places the next one is told that the agent is busy instead.
/// Used by the agent's control server; safe to call from any thread.
///
/// ```swift
/// let slots = RequestSlots(limit: 32)
/// guard slots.enter() else { return busy }
/// defer { slots.leave() }
/// ```
public final class RequestSlots: @unchecked Sendable {
  private let lock = NSLock()
  private let limit: Int
  private var taken = 0

  /// - Parameter limit: How many requests may be under way at once.
  public init(limit: Int) {
    self.limit = limit
  }

  /// Takes a place.
  ///
  /// - Returns: `false` when every place is taken; then no place was taken,
  ///   and ``leave()`` must not be called.
  public func enter() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    guard taken < limit else { return false }
    taken += 1
    return true
  }

  /// Gives a place back, when the request was answered or given up on.
  public func leave() {
    lock.lock()
    taken = max(0, taken - 1)
    lock.unlock()
  }
}
