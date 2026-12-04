import CoreGraphics
import Foundation

/// The pure decisions of a restore: which window a journal entry means, where
/// it goes back to, and whether it arrived.
///
/// ``ZoomEngine`` does the moving. Keeping the decisions here lets unit tests
/// cover the cases that are hard to stage live: a display that is gone, two
/// windows with the same title, an app that was relaunched.
public enum RestorePlanner {
  /// Frames within one point of each other count as equal. Apps round
  /// frames, and the mapping between displays rounds to whole points.
  public static let tolerance: CGFloat = 1

  /// Whether two sizes are equal within the tolerance.
  public static func sizesMatch(_ a: CGSize, _ b: CGSize) -> Bool {
    abs(a.width - b.width) <= tolerance && abs(a.height - b.height) <= tolerance
  }

  /// Whether two frames are equal within the tolerance.
  public static func framesMatch(_ a: CGRect, _ b: CGRect) -> Bool {
    sizesMatch(a.size, b.size) && abs(a.minX - b.minX) <= tolerance && abs(a.minY - b.minY) <= tolerance
  }

  /// Whether a size can be the outcome of an unanswered move whose answer was
  /// lost. The asked size is one end on each axis; the size before the move is
  /// the other.
  private static func isPossibleSize(_ actual: CGSize, ofUnansweredMoveTo requested: CGSize, limit: CGSize) -> Bool {
    // A damaged journal may decode a nonfinite number; it must not trap the range check or stop the other records.
    guard actual.width.isFinite, actual.height.isFinite, requested.width.isFinite, requested.height.isFinite, limit.width.isFinite, limit.height.isFinite else {
      return false
    }
    let width = min(requested.width, limit.width) - tolerance...max(requested.width, limit.width) + tolerance
    let height = min(requested.height, limit.height) - tolerance...max(requested.height, limit.height) + tolerance
    return width.contains(actual.width) && height.contains(actual.height)
  }

  /// Whether a window still has the size its record expects, allowing for the
  /// bounded uncertainty of a move whose answer never came.
  static func sizeMatchesRecord(_ size: CGSize, record: JournalEntry) -> Bool {
    guard let zoomed = record.zoomedFrame else { return false }
    if sizesMatch(size, zoomed.size) { return true }
    guard let limit = record.zoomedFrameUncertaintyLimit else { return false }
    return isPossibleSize(size, ofUnansweredMoveTo: zoomed.size, limit: limit)
  }

  /// Finds the window a journal entry names.
  ///
  /// The window number decides. The title and then the shrunken size are
  /// fallbacks for when the number could not be read, and only when they
  /// point at exactly one window.
  ///
  /// - Parameters:
  ///   - entry: The journal entry.
  ///   - windows: The app's windows on the current desktop.
  ///   - claimed: Windows already matched to other entries.
  /// - Returns: The window, or `nil` when none or several fit.
  public static func match(_ entry: JournalEntry, in windows: [WindowInfo], claimed: Set<WindowID> = []) -> WindowInfo? {
    let free = windows.filter { !claimed.contains($0.id) || $0.id == 0 }
    if entry.windowNumber != 0, let byNumber = free.first(where: { $0.id == entry.windowNumber }) {
      return byNumber
    }
    // The number did not help: only windows whose number is unknown remain candidates.
    let unnumbered = free.filter { $0.id == 0 }
    let byTitle = unnumbered.filter { !entry.title.isEmpty && $0.title == entry.title }
    if byTitle.count == 1 { return byTitle[0] }
    if let zoomed = entry.zoomedFrame {
      let pool = byTitle.isEmpty ? unnumbered : byTitle
      let bySize = pool.filter { sizesMatch($0.frame.size, zoomed.size) }
      if bySize.count == 1 { return bySize[0] }
    }
    return nil
  }

  /// Where a window should be put back, and whether that place is exact.
  ///
  /// - Parameters:
  ///   - entry: The journal entry.
  ///   - currentFrame: The window's frame right now.
  ///   - geometry: The level the entry was zoomed on, when it is still known.
  ///   - displays: The real displays that exist now.
  /// - Returns: The frame to set. `exact` is `false` when the window's
  ///   display is gone and the frame is a fallback on another display.
  public static func target(
    for entry: JournalEntry, currentFrame: CGRect, geometry: LevelGeometry?, displays: [RealDisplay]
  ) -> (frame: CGRect, exact: Bool) {
    var frame = entry.realFrame
    // A window the user moved or resized while zoomed goes back to where its
    // picture is now, not to where it was before the zoom.
    if let geometry, let zoomed = entry.zoomedFrame, geometry.virtualBounds.contains(center(of: currentFrame)),
      !framesMatch(currentFrame, zoomed)
    {
      frame = geometry.toReal(currentFrame)
    }

    let home =
      displays.first { !entry.realDisplayUUID.isEmpty && $0.uuid == entry.realDisplayUUID }
      ?? displays.first { $0.id == entry.realDisplayID && entry.realDisplayUUID.isEmpty }
    if let home {
      // The display is there, and where it was when the frame was recorded
      // (or the entry is too old to say): the frame is still true.
      guard let recorded = entry.realDisplayBounds, recorded != home.bounds else { return (frame, true) }
      // The same display, but moved in the arrangement or in another mode:
      // it keeps its UUID, and every frame on it has moved with it. The
      // frame is in the coordinates of the old place, so it is moved too.
      let moved = frame.offsetBy(dx: home.bounds.minX - recorded.minX, dy: home.bounds.minY - recorded.minY)
      return (kept(moved, inside: home.usable), false)
    }

    // The display the window lived on is gone: use the display it is on now,
    // else the main one, at the same place relative to the usable area.
    guard
      let fallback = displays.first(where: { $0.bounds.contains(center(of: currentFrame)) })
        ?? displays.first(where: \.isMain) ?? displays.first
    else { return (frame, true) }
    let usable = fallback.usable
    let moved = CGRect(
      x: usable.minX + entry.relativeFrame.minX, y: usable.minY + entry.relativeFrame.minY,
      width: frame.width, height: frame.height)
    return (kept(moved, inside: usable), false)
  }

  /// A frame pulled onto a display's usable area, as far as its size allows:
  /// its top-left corner, with the title bar, is on the display in any case.
  static func kept(_ frame: CGRect, inside usable: CGRect) -> CGRect {
    var moved = frame
    if moved.maxX > usable.maxX { moved.origin.x = usable.maxX - moved.width }
    if moved.maxY > usable.maxY { moved.origin.y = usable.maxY - moved.height }
    if moved.minX < usable.minX { moved.origin.x = usable.minX }
    if moved.minY < usable.minY { moved.origin.y = usable.minY }
    return moved
  }

  /// Whether a window is back where the restore wanted it.
  ///
  /// - Parameters:
  ///   - actual: The frame read back after the move.
  ///   - target: The frame that was set.
  ///   - exact: Whether the position must match. For a fallback place it is
  ///     enough that the size matches and the window is on a real display.
  ///   - displays: The real displays that exist now.
  public static func isRestored(actual: CGRect, target: CGRect, exact: Bool, displays: [RealDisplay]) -> Bool {
    guard sizesMatch(actual.size, target.size) else { return false }
    if exact { return framesMatch(actual, target) }
    // At the place it was sent to: that is where its corner, with the title
    // bar, is on the display. A window larger than its display has its
    // centre off it there, and is still in place.
    return framesMatch(actual, target) || displays.contains { $0.bounds.contains(center(of: actual)) }
  }

  /// One window of a relaunched app and the frame it should get back.
  public struct Correction: Equatable, Sendable {
    public let window: WindowInfo
    /// The record the correction comes from. It is spent once it was used.
    public let record: JournalEntry
    /// The real size, always restored.
    public let size: CGSize
    /// The real position, restored only when the match is unique.
    public let origin: CGPoint?
  }

  /// Corrections for an app that quit while zoomed and was launched again.
  ///
  /// The app saved its shrunken frames when it quit. A window matches a
  /// record when it still has the record's shrunken size. The title decides
  /// between records of one size: a record first takes the windows that
  /// carry its title. A record that found none, and one that was left over
  /// when its look-alikes took every window of that title, takes a window of
  /// its size under another title. A title is a hint and not a key: a
  /// browser's window is called after its page and a terminal's after its
  /// command, and either can come back under another name. A record that
  /// waited for its title for ever would leave its window shrunken, and the
  /// window would be zoomed from that size and shrink once more.
  ///
  /// The size is corrected for every match. The position is corrected only
  /// when exactly one window and one record match each other, because two
  /// windows called "Untitled" cannot be told apart (decision R28).
  ///
  /// A record whose window refused the size, or took only a part of it, is
  /// bound to that window by the engine: from then on it carries the process
  /// and the number of that window of this run, and the size the window was
  /// left with. Such a record is tried again on its own window and on no
  /// other, before anything is matched by title or size: by then another
  /// window can have that size, and the record would restore the wrong one.
  /// It is tried only while the window still has the size it was left with.
  /// A window that somebody gave another size since is taken as it is.
  ///
  /// Records that the app left at more than one of its ends are matched
  /// newest end first: the app's windows come back as the process that
  /// ended last saved them.
  ///
  /// - Parameters:
  ///   - records: The journal entries left by the app that quit.
  ///   - windows: The relaunched app's windows.
  ///   - isBound: Whether a record is bound to a window of this run. Left
  ///     out, a record that carries the process number of one of the windows
  ///     is. A process can get the number its predecessor had, and a record
  ///     of that predecessor is not bound to anything: whoever knows which
  ///     records were bound says so here.
  public static func relaunchCorrections(
    records: [JournalEntry], windows: [WindowInfo], isBound: ((JournalEntry) -> Bool)? = nil
  ) -> [Correction] {
    var corrections: [Correction] = []
    var used: Set<Int> = []
    /// Windows a newer end of the app could not choose between two uncertain
    /// records. They are unavailable to older, weaker records too.
    var ambiguouslyClaimed: Set<Int> = []

    // Records that are bound to a window of this run come first, each on its
    // own window. The others name a window of the run before, by a process
    // that is gone, and are matched below.
    var unbound: [JournalEntry] = []
    for record in records {
      guard isBound?(record) ?? windows.contains(where: { $0.pid == record.pid }) else {
        unbound.append(record)
        continue
      }
      // Its window is not listed: nothing to do for this record, and no
      // other window is its to take.
      guard let index = windows.firstIndex(where: { $0.pid == record.pid && $0.id == record.windowNumber }) else { continue }
      // The window is this record's alone, whatever size it has by now: a
      // record of the run before that happens to have that size must not
      // take it, and undo what the user did with it.
      used.insert(index)
      // Another size than the one it was left with: somebody resized it,
      // and it is taken as it is.
      guard sizeMatchesRecord(windows[index].frame.size, record: record) else { continue }
      corrections.append(Correction(window: windows[index], record: record, size: record.realFrame.size, origin: nil))
    }

    // Records of more than one end of the app can look alike: a process
    // that was only lent a size leaves the older record on file, and adds
    // its own when it quits while zoomed. The windows come back as the
    // process that ended last saved them, so the records of that end are
    // matched first: the older record would give the window a size it had
    // one run earlier. The records of one end became records at one moment
    // (``JournalEntry/stateSince``), and keep their order.
    func sameEnd(_ one: JournalEntry, _ other: JournalEntry) -> Bool {
      if let first = one.endOrdinal, let second = other.endOrdinal { return first == second }
      return one.stateSince == other.stateSince
    }
    func isNewerEnd(_ one: JournalEntry, than other: JournalEntry) -> Bool {
      if sameEnd(one, other) { return false }
      if let first = one.endOrdinal, let second = other.endOrdinal { return first > second }
      return one.stateSince > other.stateSince
    }
    let newestEndFirst = unbound.enumerated().sorted { one, other in
      if sameEnd(one.element, other.element) { return one.offset < other.offset }
      if isNewerEnd(one.element, than: other.element) { return true }
      if isNewerEnd(other.element, than: one.element) { return false }
      return one.offset < other.offset
    }.map(\.element)

    // A record whose forward move was never answered cannot honestly join an
    // exact-size group. It may match one window inside its possible size
    // range; with two plausible windows there is no safe choice.
    let exactEnd = newestEndFirst.filter { $0.zoomedFrameUncertaintyLimit == nil }
    let uncertainEnd = newestEndFirst.filter { $0.zoomedFrameUncertaintyLimit != nil }
    for record in newestEndFirst where record.zoomedFrameUncertaintyLimit != nil {
      guard let zoomed = record.zoomedFrame, let limit = record.zoomedFrameUncertaintyLimit else { continue }
      // An exact record of the same end of the app is stronger evidence: a
      // window that has its size is never lent to an uncertain one first.
      func exactRecordCouldClaim(_ index: Int) -> Bool {
        exactEnd.contains { candidate in
          // An exact record left by the same or a newer end of the app is stronger evidence.
          guard sameEnd(candidate, record) || isNewerEnd(candidate, than: record), let known = candidate.zoomedFrame else { return false }
          return sizesMatch(windows[index].frame.size, known.size)
        }
      }
      let possible = windows.indices.filter {
        !used.contains($0) && !ambiguouslyClaimed.contains($0) && !exactRecordCouldClaim($0)
          && isPossibleSize(windows[$0].frame.size, ofUnansweredMoveTo: zoomed.size, limit: limit)
      }
      // The asked size is only one end of what the unanswered move may have produced: it is not stronger than an interior match.
      let chosen = possible.count == 1 ? possible.first : nil
      if let chosen {
        // One window in two overlapping ranges does not belong to either record:
        // journal order must not decide which original size it gets back.
        let rivals = uncertainEnd.filter { candidate in
          guard sameEnd(candidate, record), let candidateZoomed = candidate.zoomedFrame,
            let candidateLimit = candidate.zoomedFrameUncertaintyLimit
          else { return false }
          return isPossibleSize(windows[chosen].frame.size, ofUnansweredMoveTo: candidateZoomed.size, limit: candidateLimit)
        }
        guard rivals.count == 1 else {
          // The newest end that knows this window cannot tell which of its
          // records owns it. An older end must not decide in their place.
          ambiguouslyClaimed.insert(chosen)
          continue
        }
        used.insert(chosen)
        corrections.append(Correction(window: windows[chosen], record: record, size: record.realFrame.size, origin: nil))
      }
    }

    // Records that look alike (same title, same shrunken size) form a group.
    // A record that was read from the journal file has no title (titles are
    // kept in memory only): such records are told apart by their size alone,
    // and match a window of that size whatever its title.
    func matchExactRecords(of oneEnd: [JournalEntry]) {
      var groups: [[JournalEntry]] = []
      for record in oneEnd {
        guard let zoomed = record.zoomedFrame else { continue }
        if let index = groups.firstIndex(where: {
          $0[0].title == record.title && sizesMatch($0[0].zoomedFrame!.size, zoomed.size)
        }) {
          groups[index].append(record)
        } else {
          groups.append([record])
        }
      }

      // Whether a window has a group's shrunken size, within the tolerance.
      func hasSize(_ index: Int, of group: [JournalEntry]) -> Bool {
        sizesMatch(windows[index].frame.size, group[0].zoomedFrame!.size)
      }
      // Pairs a group's records with windows, in order. With look-alikes only
      // the size is safe to restore. Records whose sizes differ by less than
      // the tolerance are look-alikes too, although they are two groups: a
      // window between them has the size of both. `rivals` are the groups
      // that could claim the same window in this round.
      func pair(_ group: [JournalEntry], with candidates: [Int], among rivals: [[JournalEntry]], placing: Bool = true) {
        // A look-alike left by another end cannot decide the size, but still
        // makes the place unsafe: nobody knows which run's window this is.
        let claimedAcrossEnds = candidates.contains { candidate in
          exactEnd.contains { other in
            !sameEnd(other, group[0]) && other.zoomedFrame.map { sizesMatch(windows[candidate].frame.size, $0.size) } == true
          }
        }
        let unique = placing && !claimedAcrossEnds && group.count == 1 && candidates.count == 1 && rivals.filter { hasSize(candidates[0], of: $0) }.count == 1
        for (record, index) in zip(group, candidates) {
          used.insert(index)
          corrections.append(
            Correction(
              window: windows[index], record: record, size: record.realFrame.size, origin: unique ? record.realFrame.origin : nil))
        }
      }

      // First every group with a title takes the windows that carry it. A
      // record without a title (one that was read from the journal file) waits
      // for the second round: by its size alone it would take a window whose
      // title names another record, and both would get the wrong frame.
      var untitled: [[JournalEntry]] = []
      // What is left of a group that found windows for some of its records
      // only. Nobody can say which of the look-alikes these are: they get a
      // window's size back in the second round, and no place.
      var leftovers: [[JournalEntry]] = []
      for group in groups {
        guard !group[0].title.isEmpty else {
          untitled.append(group)
          continue
        }
        let candidates = windows.indices.filter { !used.contains($0) && windows[$0].title == group[0].title && hasSize($0, of: group) }
        if candidates.isEmpty {
          untitled.append(group)
        } else {
          pair(group, with: candidates, among: groups.filter { $0[0].title == group[0].title })
          // A window of that title is missing: it may be back under another name.
          if group.count > candidates.count { leftovers.append(Array(group.dropFirst(candidates.count))) }
        }
      }
      // Then a group without a title, or whose title nobody carries, takes the
      // windows of its size that are left. Its place comes back only when no
      // other such group has that size: two of them could not be told apart.
      for group in untitled {
        let candidates = windows.indices.filter { !used.contains($0) && hasSize($0, of: group) }
        pair(group, with: candidates, among: untitled + leftovers)
      }
      for group in leftovers {
        let candidates = windows.indices.filter { !used.contains($0) && hasSize($0, of: group) }
        pair(group, with: candidates, among: untitled + leftovers, placing: false)
      }
    }

    // One end's title and size rounds both finish before an older end may
    // match anything. `exactEnd` is already newest end first, and records of
    // one end became records at one moment.
    var ends: [JournalEntry] = []
    for record in exactEnd where !ends.contains(where: { sameEnd($0, record) }) {
      ends.append(record)
    }
    for end in ends {
      matchExactRecords(of: exactEnd.filter { sameEnd($0, end) })
    }
    return corrections
  }

  /// The centre of a frame.
  public static func center(of frame: CGRect) -> CGPoint {
    CGPoint(x: frame.midX, y: frame.midY)
  }
}
