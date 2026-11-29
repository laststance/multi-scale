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

  /// Whether the session waits for a locked screen to open.
  ///
  /// The word of an unlock travels between processes and can be lost. When
  /// no other reason ends afterwards, nothing would ask the screen again and
  /// zoom would stay off for the rest of the session. While this holds, the
  /// observer asks the screen itself every few seconds.
  public var waitsForUnlock: Bool { reasons.contains(.lockedScreen) }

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

  /// A reason ended, and the session says whether its screen is locked.
  ///
  /// The word of a lock or an unlock travels between processes: it can come
  /// late, or not at all. So whenever a reason ends, the screen itself is
  /// asked. A Mac that wakes behind a locked screen stays paused although
  /// nobody has said "locked" yet, and a screen that is open ends that
  /// reason although nobody has said "unlocked".
  ///
  /// - Parameters:
  ///   - reason: The reason that ended.
  ///   - screenIsLocked: Whether the screen is locked right now.
  /// - Returns: Whether the session is back.
  public mutating func ended(_ reason: Reason, screenIsLocked: Bool) -> Bool {
    let wasPaused = isPaused
    reasons.remove(reason)
    // An unlock that was just told is taken at its word.
    if screenIsLocked, reason != .lockedScreen { reasons.insert(.lockedScreen) }
    if !screenIsLocked { reasons.remove(.lockedScreen) }
    return wasPaused && reasons.isEmpty
  }
}
