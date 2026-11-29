/// The reasons the session is away, and whether it is back.
///
/// Zoom stops when the Mac goes to sleep, when the screen is locked and when
/// another user's session takes over, and each of the three ends on its own:
/// a Mac that wakes with its screen still locked is not back with its user.
/// Kept as one flag, the first "it is over" would switch zoom on again while
/// another reason still holds.
///
/// Used by the agent's observer of the session, on the main thread.
///
/// ```swift
/// pauses.began(.sleep)
/// pauses.began(.lockedScreen)
/// pauses.ended(.sleep)         // false: the screen is still locked
/// pauses.ended(.lockedScreen)  // true: the user is back
/// ```
public struct SessionPauses: Equatable, Sendable {
  /// Why the session is away.
  public enum Reason: Hashable, Sendable {
    case sleep
    case lockedScreen
    case otherSession
    /// The Mac is shutting down. Nothing ends this.
    case poweringOff
  }

  private var reasons: Set<Reason> = []

  public init() {}

  /// Whether any reason holds.
  public var isPaused: Bool { !reasons.isEmpty }

  /// A reason began.
  public mutating func began(_ reason: Reason) {
    reasons.insert(reason)
  }

  /// A reason ended.
  ///
  /// - Returns: Whether the session is back: this was the last reason that held.
  public mutating func ended(_ reason: Reason) -> Bool {
    guard reasons.remove(reason) != nil else { return false }
    return reasons.isEmpty
  }
}
