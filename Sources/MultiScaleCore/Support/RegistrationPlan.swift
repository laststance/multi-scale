import Foundation

/// Which window notifications an observer is still without, and when they
/// may be asked for again — as a pure decision.
///
/// Registering a notification with an app can fail for a momentary reason:
/// the app is busy, or its answer is slow in the exact moment the observer
/// is made. What went unanswered must be asked again — while the app stays
/// zoomed nothing else ever would, and a move or resize the tool never
/// hears of leaves the zoomed window's record behind for as long as the
/// zoom lasts. But an answer that never comes must not be asked for ever
/// again: what the app does not support is out of the list the moment it
/// says so. One of the agent-and-interface findings of #30.
public struct RegistrationPlan: Equatable, Sendable {
  /// What asking for one notification came to.
  public enum Outcome: Equatable, Sendable {
    /// The notification is registered (or already was): it will arrive.
    case taken
    /// The app will never send it: asking again changes nothing.
    case unsupported
    /// The app did not answer: momentary or not, nobody knows — ask again.
    case unanswered
  }

  /// The notifications still unanswered.
  public private(set) var missing: Set<String> = []
  /// When the missing ones were last asked for, on the caller's clock.
  public private(set) var lastTry: TimeInterval = -.infinity
  /// Never ask again sooner than this after the last try.
  public let pause: TimeInterval

  public init(pause: TimeInterval = 10) {
    self.pause = pause
  }

  /// Records what asking for one notification came to. What is answered,
  /// or what the app will never send, leaves the list; only the rest stays.
  public mutating func record(_ name: String, outcome: Outcome, at now: TimeInterval) {
    lastTry = now
    switch outcome {
    case .taken, .unsupported:
      missing.remove(name)
    case .unanswered:
      missing.insert(name)
    }
  }

  /// Whether the missing ones may be asked for again at `now`: there is
  /// something missing, and the pause since the last try has passed.
  public func mayRetry(at now: TimeInterval) -> Bool {
    !missing.isEmpty && now - lastTry >= pause
  }

  /// Everything is forgotten: the observer is gone, or the app is. Kept
  /// bookkeeping must never outlive what it is about.
  public mutating func forget() {
    missing = []
    lastTry = -.infinity
  }
}
