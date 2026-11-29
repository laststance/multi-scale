/// Keeps the looks at something that changes often down to one at a time.
///
/// A window that is dragged reports a change many times a second, and each
/// look costs the engine a listing of the app's windows. Looks that are asked
/// for faster than the engine works would pile up in front of everything
/// else it has to do: a reset, a restore, a quit. So for each source one look
/// is on its way at a time, and a change that comes while the engine is at
/// it asks for exactly one more, afterwards: the last frame is never missed.
///
/// Used by the agent's observer of window moves and resizes, on the main thread.
///
/// ```swift
/// if looks.changed(pid) { startTheWait(pid) }
/// // when the wait is over:
/// looks.started(pid)
/// // when the engine is done:
/// if looks.finished(pid) { startTheWait(pid) }
/// ```
public struct PendingLooks<Source: Hashable> {
  private enum Stage {
    /// The wait before the look runs. A change now is seen by that look.
    case waiting
    /// The engine is at the look.
    case running
    /// The engine is at the look, and something changed since it started.
    case runningAndChanged
  }

  private var stages: [Source: Stage] = [:]

  public init() {}

  /// Something changed at a source.
  ///
  /// - Returns: Whether the caller starts the wait for a look now. `false`
  ///   when a look is on its way already: it sees this change, or one more
  ///   look follows it.
  public mutating func changed(_ source: Source) -> Bool {
    switch stages[source] {
    case nil:
      stages[source] = .waiting
      return true
    case .waiting?, .runningAndChanged?:
      return false
    case .running?:
      // The look that runs may have read the windows already.
      stages[source] = .runningAndChanged
      return false
    }
  }

  /// The wait is over, and the look was handed to the engine.
  public mutating func started(_ source: Source) {
    guard stages[source] != nil else { return }
    stages[source] = .running
  }

  /// The engine is done with the look.
  ///
  /// - Returns: Whether the caller starts the wait for one more look,
  ///   because something changed while the engine was at this one.
  public mutating func finished(_ source: Source) -> Bool {
    switch stages[source] {
    case .runningAndChanged?:
      // One more look, however many changes came in the meantime.
      stages[source] = .waiting
      return true
    case .running?:
      stages[source] = nil
      return false
    case .waiting?, nil:
      // No look of this source is with the engine: the one that ended was
      // started before the source was forgotten. The wait that runs now, for
      // a source that is watched again, is left alone. Cleared here, the
      // next change would start a second look beside it.
      return false
    }
  }

  /// Forgets a source that is no longer watched. A look of it that is still
  /// with the engine ends without a successor.
  public mutating func forget(_ source: Source) {
    stages[source] = nil
  }
}
