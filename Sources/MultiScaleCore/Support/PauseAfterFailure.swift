import Foundation

/// Leaves something that failed alone for a while before it is tried again.
///
/// The pause counts from the end of the try that failed, not from its
/// beginning: a try that takes four seconds to fail would otherwise leave one
/// second of a pause of five.
///
/// Used by the event tap, which is asked for at every refresh of the interface
/// and before every zoom, and each try of which starts a thread and waits for it.
///
/// ```swift
/// switch pause.attempt(now: { ProcessInfo.processInfo.systemUptime }, start) {
/// case .tooSoon: break
/// case .succeeded: started = true
/// case .failed(let isFirst): if isFirst { Log.error("it could not be started") }
/// }
/// ```
public struct PauseAfterFailure {
  /// What became of a try.
  public enum Outcome: Equatable, Sendable {
    /// The try before failed a moment ago: this one was not made.
    case tooSoon
    case succeeded
    /// It failed. `isFirst` for the first of a row of failures, so that the row is told once.
    case failed(isFirst: Bool)
  }

  /// How long a try that failed is left alone, in seconds.
  private let pause: TimeInterval
  /// When the last try ended in a failure; `nil` when it did not, or none was made.
  private var failedAt: TimeInterval?

  /// - Parameter pause: How long a try that failed is left alone, in seconds.
  public init(_ pause: TimeInterval) {
    self.pause = pause
  }

  /// Makes a try, unless the one before it failed a moment ago.
  ///
  /// - Parameters:
  ///   - now: The time, in seconds that only grow (the system's uptime). Asked before the try and after one that failed.
  ///   - work: The try. Returns whether it succeeded.
  public mutating func attempt(now: () -> TimeInterval, _ work: () -> Bool) -> Outcome {
    if let failedAt, now() - failedAt < pause { return .tooSoon }
    if work() {
      failedAt = nil
      return .succeeded
    }
    let isFirst = failedAt == nil
    failedAt = now()
    return .failed(isFirst: isFirst)
  }
}
