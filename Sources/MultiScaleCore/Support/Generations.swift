/// Generation numbers for answers that come back out of order.
///
/// A question asked twice can be answered in the wrong order: the first ask
/// is slow, the second fast, and the stale answer lands last. Whoever asks
/// keeps one of these per kind of question; an answer is written only when
/// its token is still the question's current generation, so a late answer
/// can never overwrite a newer one.
public struct Generations<Key: Hashable & Sendable>: Sendable {
  private var current: [Key: Int] = [:]

  public init() {}

  /// Starts a new question. The token of its answer; every earlier token of
  /// the same key is stale from now on.
  public mutating func start(_ key: Key) -> Int {
    let next = (current[key] ?? 0) + 1
    current[key] = next
    return next
  }

  /// Whether an answer with this token may still be written: it is the
  /// question's latest.
  public func isCurrent(_ key: Key, token: Int) -> Bool {
    current[key] == token
  }
}
