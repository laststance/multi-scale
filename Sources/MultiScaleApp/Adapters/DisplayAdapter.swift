import AppKit
import ApplicationServices
import CPrivateAPI
import CoreGraphics
import MultiScaleCore

/// Real displays, and the virtual display of each level.
///
/// The virtual displays are created and held by the keeper process
/// (decision R20). This type asks the keeper for them and then *measures*
/// what macOS actually made: nothing about a virtual display is assumed,
/// because its menu bar height is only known once it exists.
///
/// The displays are kept as **slots**: one per free corner of the real
/// displays, created when the agent starts and all removed together once
/// nothing has been zoomed for a while. Each slot is speculatively sized for
/// a zoom step; a level takes the matching idle slot or resizes another one.
/// This keeps the *set* of displays unchanged for as
/// long as anything is zoomed, which was learned the hard way: macOS reacts
/// to a change of the set by moving displays and windows back to places it
/// remembers, also windows that sit on a different virtual display.
final class DisplayAdapter: DisplayPort {
  /// One virtual display at one corner of a real display.
  private struct Slot {
    let id: UInt32
    let corner: ScreenCorner
    /// The real display whose corner the slot hangs from.
    let hostBounds: CGRect
    /// The largest size the display can ever get: it was created with it.
    let limit: CGSize
    /// The size a level gave the slot. `nil` while no level uses it: an idle
    /// slot keeps whatever size macOS gave it.
    var levelSize: CGSize?
    /// A place macOS insisted on instead of the corner.
    var acceptedOrigin: CGPoint?
    /// The level this process gave the slot. A stale journal key never frees
    /// a slot that now carries another percentage.
    var levelKey: LevelKey?
    /// The percentage this idle slot was speculatively sized for, if known.
    /// The slot is still idle: this is a performance hint, not ownership.
    var preparedPercent: Int?
    /// The real display whose usable size the speculative size was made for.
    var preparedDisplayID: UInt32?

    var inUse: Bool { levelSize != nil }

    /// Where the display belongs: diagonally at its corner, for the size it has.
    var origin: CGPoint {
      acceptedOrigin ?? DisplayPlacement.origin(for: levelSize ?? CGDisplayBounds(id).size, at: corner, of: hostBounds)
    }
  }

  private let keeper: KeeperClient
  /// The menu bar height of the tool's virtual displays, once measured.
  private var measuredMenuBarHeight: CGFloat?
  private var slots: [Slot] = []
  /// The last percentage each real display asked for, for the direction of travel.
  private var lastPercentByDisplay: [UInt32: Int] = [:]
  /// Guards `slots`: the engine queue uses them, and so does the timer that
  /// removes idle slots.
  private let lock = NSLock()
  private var removal: DispatchWorkItem?
  /// Counts the timers for the idle removal. A timer that was started
  /// before the last cancel may already be waiting for the lock: it finds
  /// its number outdated and does nothing.
  private var removalNumber = 0
  /// Measured places of levels whose displays macOS moved. Set by the runtime;
  /// called on the engine queue, where every use of this adapter already runs.
  var onLevelGeometry: (([LevelGeometryMeasurement]) -> Void)?

  /// How long idle slots are kept after the last level went away. Long enough
  /// that zooming again soon does not pay for creating them a second time.
  static let idleSlotLifetime: TimeInterval = 120

  init(keeper: KeeperClient) {
    self.keeper = keeper
  }

  // MARK: Prepared slots

  /// Creates the display slots before the first zoom asks for them.
  ///
  /// Slot creation is most of the first zoom's latency. Doing it once after
  /// the agent has started moves that cost away from the key press; the idle
  /// removal still applies when nobody zooms. Called on a background queue.
  func prewarmSlots() {
    lock.lock()
    defer { lock.unlock() }
    guard slots.isEmpty else { return }
    guard let display = realDisplays().first(where: { $0.isMain }) ?? realDisplays().first else { return }
    do {
      try keeper.connect(role: .agent, startIfNeeded: true)
      // Unknown earlier displays can hang from the same corners. As at the
      // first zoom, no new set is made until those are let go.
      guard let earlier = Self.letGoOfDisplays(heldBy: keeper), earlier.removed else {
        Log.error("display slots were not prepared: displays an earlier run left are still in the way")
        return
      }
      try createSlots(for: display)
      removeSlotsLaterIfIdle()
    } catch {
      Log.error("display slots were not prepared: \(error)")
    }
  }

  // MARK: Real displays

  func realDisplays() -> [RealDisplay] {
    onMain {
      let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
      return NSScreen.screens.compactMap { screen -> RealDisplay? in
        guard let id = Self.displayID(of: screen), Self.isReal(id) else { return nil }
        return RealDisplay(
          id: id, uuid: Self.uuid(of: id), bounds: CGDisplayBounds(id),
          usable: Self.topLeft(screen.visibleFrame, primaryHeight: primaryHeight),
          refreshRate: Double(screen.maximumFramesPerSecond), isMain: id == CGMainDisplayID())
      }
    }
  }

  // MARK: Levels

  func levelCapacity(on display: RealDisplay) -> Int {
    lock.lock()
    defer { lock.unlock() }
    guard !slots.isEmpty else { return places(for: display).count }
    let reals = realDisplays().map(\.bounds)
    let serving = slots.filter { serves($0, display, among: reals) }.count
    // None of them: the next level makes a new set, at this display's own free corners.
    return serving > 0 ? serving : places(for: display).count
  }

  /// Whether a slot can carry the levels of a display: the largest of them
  /// has room at the slot's corner beside every real display.
  ///
  /// The slots hang from the corners that were free for the display that was
  /// zoomed first, and they serve every display. But a level of a larger
  /// display is larger, and from a corner between two real displays it would
  /// reach over one of them (see ``DisplayPlacement/hasRoom(for:at:of:realDisplays:)``).
  /// Judged for the largest level, like the corners themselves, so that a
  /// slot serves a display at every percentage or at none.
  private func serves(_ slot: Slot, _ display: RealDisplay, among reals: [CGRect]) -> Bool {
    let largest = LevelGeometry.virtualUsableSize(forRealUsable: display.usable.size, percent: ZoomSteps.all[1])
    return DisplayPlacement.hasRoom(
      for: CGSize(width: largest.width, height: largest.height + 40), at: slot.corner, of: slot.hostBounds, realDisplays: reals)
  }

  func createLevel(on display: RealDisplay, percent: Int) throws -> (virtualDisplayID: UInt32, geometry: LevelGeometry) {
    lock.lock()
    defer { lock.unlock() }
    cancelRemoval()
    var levelMade = false
    // However this ends without a level (no keeper, no display, a size macOS
    // refuses): when every slot is idle, the timer that removes them, which
    // was stopped just now, has to run again. Without it the displays would
    // stay for the whole session with nothing on them.
    defer { if !levelMade { removeSlotsLaterIfIdle() } }
    let reals = realDisplays().map(\.bounds)

    do {
      try keeper.connect(role: .agent, startIfNeeded: true)
      // A keeper that ended took its displays with it. Slots that name a
      // display that no longer exists are forgotten, and new ones are made.
      // A list that could not be read says nothing: the slots are kept.
      if let online = Self.onlineDisplayIDs().map(Set.init), slots.contains(where: { !online.contains($0.id) }) {
        Log.error("the display slots are gone (the keeper ended); making new ones")
        slots = []
        measuredMenuBarHeight = nil
      }
      // The slots were made for the real displays of that moment, and none
      // of them can become larger than the largest of those. A level on a
      // display that came later and is larger needs a new set. So does a
      // display whose levels have no room at any of the corners the slots
      // hang from. A new set is possible as long as no slot is in use.
      if let limit = slots.first?.limit {
        let tooSmall = display.bounds.width > limit.width || display.bounds.height > limit.height
        let noRoom = !slots.contains { serves($0, display, among: reals) }
        if tooSmall || noRoom {
          guard slots.allSatisfy({ !$0.inUse }) else {
            throw DisplayPortError.blocked(
              tooSmall ? Strings.Failures.slotsTooSmall : Strings.Failures.slotsHaveNoRoom, fix: Strings.Failures.resetZoomedAppsFix)
          }
          // An idle slot can still hold a window of another app, as at the
          // idle removal: the set goes only when nothing sits on it.
          guard bringStraysHome()?.left == 0 else {
            throw DisplayPortError.blocked(Strings.Failures.slotsStillHoldAWindow, fix: Strings.Failures.zoomAgainSoonFix)
          }
          try keeper.request(.removeAllDisplays)
          Log.info(
            "removed \(slots.count) display slots that "
              + "\(tooSmall ? "were too small" : "had no room") for a display of \(Int(display.bounds.width))x\(Int(display.bounds.height))")
          slots = []
          measuredMenuBarHeight = nil
        }
      }
      if slots.isEmpty {
        // The keeper can hold displays this adapter knows nothing of: a set
        // an earlier run left with a window on it, or one whose making was
        // answered too late for this process to hear of it. A new set would
        // hang from the same corners. They are let go first, and while that
        // cannot be done, no new set is made.
        guard let earlier = Self.letGoOfDisplays(heldBy: keeper), earlier.removed else {
          throw DisplayPortError.blocked(Strings.Failures.earlierDisplaysInTheWay, fix: Strings.Failures.earlierDisplaysFix)
        }
        try createSlots(for: display)
      }
    } catch let error as DisplayPortError {
      throw error
    } catch {
      throw DisplayPortError.unavailable("\(error)")
    }
    // An idle slot at a corner where this display's levels have room. A slot
    // already sized for this level comes first; the others are resized as before.
    guard
      let index = slots.firstIndex(where: {
        !$0.inUse && serves($0, display, among: reals) && $0.preparedPercent == percent && $0.preparedDisplayID == display.id
      }) ?? slots.firstIndex(where: { !$0.inUse && serves($0, display, among: reals) })
    else { throw DisplayPortError.noFreeCorner }
    let slot = slots[index]
    defer {
      // A level that could not be made leaves the slot idle again. (This runs
      // before the look at "every slot is idle" above.)
      if !levelMade { slots[index].levelSize = nil }
    }

    let usable = LevelGeometry.virtualUsableSize(forRealUsable: display.usable.size, percent: percent)
    let refreshRate = display.refreshRate > 0 ? display.refreshRate : 60
    // The menu bar height is a guess until the first display was measured.
    var size = CGSize(width: usable.width, height: usable.height + (measuredMenuBarHeight ?? 30))
    var resized = false
    var measured: (bounds: CGRect, usable: CGRect)?
    if slot.preparedPercent == percent, slot.preparedDisplayID == display.id, let current = measureNow(slot.id),
      abs(current.bounds.width - size.width) < 1, abs(current.bounds.height - size.height) < 1,
      CGDisplayBounds(slot.id).origin == (slot.acceptedOrigin ?? DisplayPlacement.origin(for: size, at: slot.corner, of: slot.hostBounds))
    {
      // The speculative resize already paid the display reconfiguration while
      // the agent was idle. Ownership starts here; the slot itself does not change.
      measured = current
      slots[index].levelSize = size
      slots[index].acceptedOrigin = nil
    } else {
      guard let made = resize(index, to: size, refreshRate: refreshRate) else {
        throw DisplayPortError.unavailable(Strings.Failures.levelDisplayDidNotAppear(percent))
      }
      measured = made
      resized = true
    }
    guard var measured else { throw DisplayPortError.unavailable(Strings.Failures.levelDisplayDidNotAppear(percent)) }
    slots[index].preparedPercent = percent
    slots[index].preparedDisplayID = display.id

    // The display has its own menu bar (or none). When the guess was wrong,
    // give the display the height that makes its usable area the wanted one.
    let actualMenuBar = measured.bounds.height - measured.usable.height
    measuredMenuBarHeight = actualMenuBar
    if abs(measured.usable.height - usable.height) >= 1 {
      let corrected = CGSize(width: usable.width, height: usable.height + actualMenuBar)
      if let again = resize(index, to: corrected, refreshRate: refreshRate) {
        measured = again
        size = corrected
        resized = true
      } else {
        // macOS refused the correction. The display has the size it was
        // measured with, and the slot says so again.
        slots[index].levelSize = size
      }
    }
    // Any change can make macOS move displays to places it remembers. A
    // prepared slot already went through that settle while the agent was idle.
    if resized { settle() }
    // The level is built on what is measured after that, and on nothing
    // older: a place that was read before the displays settled can be the
    // place of a moment ago, and the picture and the pointer would work
    // with it. A display that cannot be measured now gives no level.
    if resized {
      guard let settled = measure(slot.id, expecting: size) else {
        throw DisplayPortError.unavailable(Strings.Failures.levelDisplayDidNotAppear(percent))
      }
      measured = settled
    }
    levelMade = true
    slots[index].levelKey = LevelKey(realDisplayID: display.id, percent: percent)

    let geometry = LevelGeometry(
      percent: percent, realBounds: display.bounds, realUsable: display.usable, virtualBounds: measured.bounds,
      virtualUsable: measured.usable)
    Log.info(
      "level \(percent)% on display \(display.id): slot \(slot.corner.rawValue), virtual display \(slot.id) \(Int(measured.bounds.width))x\(Int(measured.bounds.height)) at (\(Int(measured.bounds.minX)),\(Int(measured.bounds.minY))), usable \(Int(measured.usable.width))x\(Int(measured.usable.height))"
    )
    let before = lastPercentByDisplay[display.id]
    lastPercentByDisplay[display.id] = percent
    let ahead = before.map { percent < $0 ? ZoomSteps.previous(below: percent) : ZoomSteps.next(above: percent) } ?? ZoomSteps.next(above: percent)
    if let ahead, ahead > ZoomSteps.base { prepareLevelLater(on: display, percent: ahead, from: percent) }
    return (slot.id, geometry)
  }

  func removeLevel(_ level: LevelRecord) -> Bool {
    lock.lock()
    defer { lock.unlock() }
    let id = level.virtualDisplayID
    if let index = slots.firstIndex(where: { $0.id == id }) {
      // A virtual-display number can be reused. Only the level that currently
      // owns the slot may free it; a stale record for another percentage is
      // geometry for restore, not ownership of this display.
      guard slots[index].levelKey == level.key else { return true }
      // The display itself stays. Only when every slot is idle for a while do
      // all of them go, together. The slot this process still holds is memory
      // enough — the record may go.
      slots[index].levelSize = nil
      slots[index].acceptedOrigin = nil
      slots[index].levelKey = nil
      Log.info("freed the \(slots[index].corner.rawValue) slot (virtual display \(id))")
      removeSlotsLaterIfIdle()
      return true
    }
    // Not a slot of this process: a display left by an earlier run. The
    // keeper that answers now, the online list, and the recorded size all have
    // to agree before the number may be removed. Unknown is not agreement.
    switch ownsHistoricalLevel(level) {
    case .foreign:
      // Demonstrably not this installation's display: nothing is owed here.
      return true
    case .unknown:
      // Nothing was proven either way — the record stays so a later pass asks again.
      return false
    case .own:
      // Only the keeper's answer separates a removed display from a leaked
      // one. A request that never landed removes nothing, whatever the error.
      guard let reply = try? keeper.request(.removeDisplay(id: id)), case .ok = reply else { return false }
      return true
    }
  }

  /// Whether the keeper that answers now still holds the display a journal
  /// names, and whether it is the size that level had. A failed query is
  /// unknown, never proof that the display is somebody else's.
  private func ownsHistoricalLevel(_ level: LevelRecord) -> HistoricalLevelOwnership {
    let heldByKeeper: [HeldDisplay]?
    if case .displays(let all) = try? keeper.request(.listDisplays) { heldByKeeper = all } else { heldByKeeper = nil }
    let size = level.geometry.virtualBounds.size
    return Self.historicalLevelOwnership(
      displayID: level.virtualDisplayID, size: size, keeperDisplays: heldByKeeper,
      onlineDisplayIDs: Self.onlineDisplayIDs().map(Set.init), liveBounds: CGDisplayBounds(level.virtualDisplayID).size)
  }

  /// Stops the timer for the idle removal, also one that has fired and
  /// waits for the lock. The caller holds the lock.
  private func cancelRemoval() {
    removal?.cancel()
    removal = nil
    removalNumber += 1
  }

  /// Starts the timer that removes the slots, when none of them is in use.
  /// The caller holds the lock.
  private func removeSlotsLaterIfIdle() {
    guard !slots.isEmpty, slots.allSatisfy({ !$0.inUse }) else { return }
    cancelRemoval()
    let number = removalNumber
    let work = DispatchWorkItem { [weak self] in self?.removeIdleSlots(timer: number) }
    removal = work
    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + Self.idleSlotLifetime, execute: work)
  }

  /// What became of the tool's displays at a quit.
  enum Release: Equatable {
    /// They are gone, or there were none.
    case gone
    /// Nothing sits on them, and the keeper did not confirm that they are
    /// gone: it may still hold them.
    case empty
    /// They are kept: this many windows are still on them.
    case occupied(Int)
    /// They are kept: nobody could say what is on them.
    case unknown
  }

  /// Lets go of every display the keeper holds, once nothing sits on them.
  /// Called when the agent quits, after every window on record was restored.
  ///
  /// Every display, not only this run's slots: a display an earlier run left
  /// with a window on it is still held, and that window is on no record.
  ///
  /// - Returns: What became of them. Unless they are gone, the caller does
  ///   not tell the keeper goodbye, so that the keeper's restore-only mode
  ///   looks at them once more, and says so in its answer to the quit.
  func removeAllSlots() -> Release {
    releaseEveryDisplay().release
  }

  /// ``removeAllSlots()``, with how many windows that were on no record
  /// came back from the displays on the way.
  private func releaseEveryDisplay() -> (release: Release, moved: Int) {
    lock.lock()
    defer { lock.unlock() }
    cancelRemoval()
    var result = Self.letGoOfDisplays(heldBy: keeper)
    if result == nil {
      // Nobody answered. Without a keeper nothing holds a display.
      guard keeper.keeperIsRunning else {
        slots = []
        return (.gone, 0)
      }
      // A keeper runs, and this agent has no connection to it: it was lost,
      // or never made because the keeper did not answer at the start. That
      // is not "the keeper holds nothing": it is asked once more, over a
      // new connection.
      try? keeper.connect(role: .agent, startIfNeeded: false)
      result = Self.letGoOfDisplays(heldBy: keeper)
    }
    guard let result else {
      Log.error("nobody could say what is on the tool's displays; they are kept for the keeper's restore")
      return (.unknown, 0)
    }
    if result.moved > 0 { Log.info("brought \(result.moved) windows back from the tool's displays before removing them") }
    guard result.left == 0 else {
      Log.error("\(result.left) windows are still on the tool's displays; the displays are kept for the keeper's restore")
      return (.occupied(result.left), result.moved)
    }
    slots = []
    // An empty count alone is not "gone": the keeper has to have said so.
    // Told goodbye while it still holds them, it would hold them with
    // nobody left to ask for their removal.
    guard result.removed else {
      Log.error("the keeper did not confirm that the displays are gone; it is left to look at them itself")
      return (.empty, result.moved)
    }
    return (.gone, result.moved)
  }

  /// Brings windows that still sit on one of this agent's displays onto the
  /// real one, just before those displays go. The caller holds the lock.
  ///
  /// No window of a zoomed app is there any more at this point. What can be
  /// left is a window of another app that macOS put there, and that did not
  /// answer when its level went away. A display that goes with a window on
  /// it sends that window to the first desktop, at a place macOS picks.
  ///
  /// - Returns: How many windows came back and how many are still on the
  ///   displays afterwards, or `nil` when the window server did not say:
  ///   then nothing may go.
  private func bringStraysHome() -> (moved: Int, left: Int)? {
    guard
      let targets = Self.evacuationTargets(
        displayIDs: slots.map(\.id), keeperDisplayIDs: Self.displays(heldBy: keeper), onlineDisplayIDs: Self.onlineDisplayIDs().map(Set.init))
    else {
      Log.error("the keeper could not confirm who owns the cached displays; their windows are left alone")
      return nil
    }
    guard let result = Self.evacuate(targets) else {
      Log.error("the windows on the tool's displays could not be listed")
      return nil
    }
    // Said without "before they are removed": a restore the user asked for
    // brings them back too, and leaves the idle slots where they are.
    if result.moved > 0 { Log.info("brought \(result.moved) windows of other apps back from the tool's displays") }
    if result.left > 0 { Log.error("\(result.left) windows could not be brought back from the tool's displays") }
    return result
  }

  /// For a restore the user asked for: looks at the displays that carry no
  /// level, and brings back what still sits on them.
  ///
  /// Without slots of this run, those are displays the keeper still holds
  /// from an earlier run, with a window that could not be brought off them
  /// at the start: zoom does not begin beside them, and its refusal sends
  /// the user to `multi-scale restore`. They are let go here.
  ///
  /// With slots of this run, a window of another app can sit on an idle one:
  /// it did not answer when its level went. A zoom that needs a new set of
  /// slots is refused for as long as it is there, and the HUD of that
  /// refusal names "Restore all windows", so that is where the window is
  /// tried again. The slots themselves stay: they go by the idle removal.
  ///
  /// - Returns: `.gone` or `.empty` when nothing is on such a display any
  ///   more; otherwise how many windows are, or that nobody could say. And
  ///   how many windows came back on the way: they were on no record, and
  ///   a restore that brought one back must not answer "nothing to restore".
  func letGoOfLeftoverDisplays() -> (release: Release, moved: Int) {
    lock.lock()
    guard !slots.isEmpty else {
      lock.unlock()
      return releaseEveryDisplay()
    }
    defer { lock.unlock() }
    // The caller comes here only when no window on record is left. A slot can
    // still be in use then because its level was kept for a foreign window:
    // looking away from it would call that window's display empty.
    guard let strays = bringStraysHome() else { return (.unknown, 0) }
    return (strays.left == 0 ? .empty : .occupied(strays.left), strays.moved)
  }

  /// The displays the keeper of this state folder holds, or `nil` when the
  /// keeper did not say: "it holds none" and "nobody knows" are two things,
  /// and after the second nothing may be removed.
  ///
  /// These, and no others, are this instance's: another agent that runs from
  /// another state folder (a development build beside an installed one) has
  /// a keeper and displays of its own, with its windows on them.
  static func displays(heldBy keeper: KeeperClient) -> [CGDirectDisplayID]? {
    guard case .displays(let held)? = try? keeper.request(.listDisplays) else { return nil }
    return held.map(\.id)
  }

  /// Lets go of the displays a keeper holds, once nothing sits on them.
  ///
  /// The displays are the lasting sign that windows may still be away. A
  /// keeper holds them until somebody removes them, across restarts of the
  /// tool and also when the record of moved windows was lost. So whoever is
  /// about to let them go looks at them first, whatever the record says:
  /// windows that are still there come onto the real display, and the
  /// displays go only when none is left. Called by the agent at its start
  /// and by restore-only mode, when the record names no window any more.
  ///
  /// - Returns: How many windows were brought back, how many are still on
  ///   the displays, and whether the displays are gone: none is left on them
  ///   and the keeper confirmed their removal, or it held none. `nil` when
  ///   nobody could say: the keeper did not tell what it holds, or the
  ///   window server did not list its windows. Then nothing was removed.
  static func letGoOfDisplays(heldBy keeper: KeeperClient) -> (moved: Int, left: Int, removed: Bool)? {
    guard let held = displays(heldBy: keeper) else { return nil }
    guard !held.isEmpty else { return (0, 0, true) }
    guard let result = evacuate(held) else { return nil }
    // Nothing is left on them: they go, and the keeper's answer says whether they went.
    let removed = result.left == 0 && (try? keeper.request(.removeAllDisplays)) != nil
    return (result.moved, result.left, removed)
  }

  /// Whether a historical level's display is confirmed as this copy's.
  enum HistoricalLevelOwnership: Equatable {
    case own
    case foreign
    case unknown
  }

  /// Combines the keeper's answer, the online-display list, the journal's size
  /// and the live size without turning a failed query into foreign ownership.
  static func historicalLevelOwnership(
    displayID: UInt32, size: CGSize, keeperDisplays: [HeldDisplay]?, onlineDisplayIDs: Set<UInt32>?, liveBounds: CGSize
  ) -> HistoricalLevelOwnership {
    // Confirmed offline is not this copy's live display. A missing list, however,
    // says nothing and is handled below as unknown.
    if let onlineDisplayIDs, !onlineDisplayIDs.contains(displayID) { return .foreign }
    guard let keeperDisplays else { return .unknown }
    guard let held = keeperDisplays.first(where: { $0.id == displayID }),
      abs(Double(held.width) - size.width) < 1 && abs(Double(held.height) - size.height) < 1
    else { return .foreign }
    guard onlineDisplayIDs != nil else { return .unknown }
    guard abs(liveBounds.width - size.width) < 1 && abs(liveBounds.height - size.height) < 1 else { return .foreign }
    return .own
  }

  /// Whose display an evacuation would touch. A virtual-display number can be
  /// reused by another copy of the tool after the display it first named went.
  enum EvacuationOwnership: Equatable {
    case ownDisplay
    case foreignDisplay
    case displayGone
    case unknown
  }

  /// Decides whose display a journal entry names, without trusting the number
  /// alone. A slot cache only remembers what this process once made: after its
  /// keeper dies another copy can receive the same number, so the keeper that
  /// is answering now has to confirm ownership. A display confirmed offline is
  /// gone whatever the keeper can say.
  static func evacuationOwnership(displayID: UInt32, slotIDs: Set<UInt32>, keeperDisplayIDs: [UInt32]?, onlineDisplayIDs: Set<UInt32>?) -> EvacuationOwnership {
    if let onlineDisplayIDs, !onlineDisplayIDs.contains(displayID) { return .displayGone }
    guard let keeperDisplayIDs else { return .unknown }
    return keeperDisplayIDs.contains(displayID) ? .ownDisplay : .foreignDisplay
  }

  /// The displays an evacuation may touch, or `nil` when one of them may be somebody else's.
  ///
  /// A cached slot number is only a hint. The keeper that answers now has to
  /// confirm that it still holds the display; foreign and confirmed-offline
  /// displays are left out, while unknown ownership makes the whole pass unsafe.
  static func evacuationTargets(displayIDs: [UInt32], keeperDisplayIDs: [UInt32]?, onlineDisplayIDs: Set<UInt32>?) -> [UInt32]? {
    var targets: [UInt32] = []
    let cached = Set(displayIDs)
    for displayID in displayIDs {
      switch evacuationOwnership(displayID: displayID, slotIDs: cached, keeperDisplayIDs: keeperDisplayIDs, onlineDisplayIDs: onlineDisplayIDs) {
      case .ownDisplay:
        targets.append(displayID)
      case .foreignDisplay, .displayGone:
        continue
      case .unknown:
        return nil
      }
    }
    return targets
  }

  func evacuateForeignWindows(from level: LevelRecord) -> (moved: Int, left: Int)? {
    lock.lock()
    let slotIDs = Set(slots.map(\.id))
    let cachedOwner = slots.first(where: { $0.id == level.virtualDisplayID })?.levelKey
    lock.unlock()
    if cachedOwner != nil, cachedOwner != level.key { return (moved: 0, left: 0) }
    let ownership = Self.evacuationOwnership(
      displayID: level.virtualDisplayID, slotIDs: slotIDs, keeperDisplayIDs: Self.displays(heldBy: keeper),
      onlineDisplayIDs: Self.onlineDisplayIDs().map(Set.init))
    switch ownership {
    case .ownDisplay:
      break
    case .foreignDisplay, .displayGone:
      // The original display is gone and its number is somebody else's now.
      // Nothing on that display is this record's to move.
      return (moved: 0, left: 0)
    case .unknown:
      return nil
    }
    if cachedOwner == nil {
      switch ownsHistoricalLevel(level) {
      case .own:
        break
      case .foreign:
        return (moved: 0, left: 0)
      case .unknown:
        return nil
      }
    }
    // Windows on another Space are not in the on-screen list. The all-desktop
    // evacuation used at quit moves what it can reach and counts what remains.
    return Self.foreignEvacuationResult(
      visibleWindows: WindowServer.onScreenWindows(), level: level,
      liveBounds: CGDisplayBounds(level.virtualDisplayID),
      moveBack: { window, pid, geometry in Self.moveBack(window: window, pid: pid, geometry: geometry) },
      evacuate: { Self.evacuateDetailed([level.virtualDisplayID]) })
  }

  /// Evacuates the visible strays of one level, then those on another desktop.
  ///
  /// The first pass can reach only what is on screen. The second pass is the
  /// all-desktop evacuation used at quit, whose answer also says how many
  /// windows are left.
  static func foreignEvacuationResult(
    visibleWindows: [ServerWindow], level: LevelRecord, liveBounds: CGRect?,
    moveBack: (CGWindowID, pid_t, LevelGeometry) -> Bool,
    evacuate: () -> (moved: Set<CGWindowID>, left: Int)?
  ) -> (moved: Int, left: Int)? {
    guard let liveBounds, let geometry = liveLevelGeometry(recorded: level.geometry, liveBounds: liveBounds) else { return nil }
    let bounds = geometry.virtualBounds
    var moved: Set<CGWindowID> = []
    for window in visibleWindows {
      // Only windows that sit on this display now. Even one covering all of it
      // is asked: moveBack verifies through its app whether this is a user window.
      guard window.layer == 0, bounds.contains(CGPoint(x: window.frame.midX, y: window.frame.midY)) else { continue }
      if moveBack(window.id, window.owner, geometry) { moved.insert(window.id) }
    }
    guard let rest = evacuate() else { return nil }
    moved.formUnion(rest.moved)
    return (moved.count, rest.left)
  }

  /// The journal's coordinate mapping moved to where the display is now.
  ///
  /// The recorded origin is historical evidence only. A rearranged display of
  /// the same size keeps its scale, but both membership and the way back to
  /// the real display have to use its live origin.
  static func liveLevelGeometry(recorded: LevelGeometry, liveBounds: CGRect) -> LevelGeometry? {
    let size = recorded.virtualBounds.size
    guard abs(liveBounds.width - size.width) < 1 && abs(liveBounds.height - size.height) < 1 else { return nil }
    let deltaX = liveBounds.minX - recorded.virtualBounds.minX
    let deltaY = liveBounds.minY - recorded.virtualBounds.minY
    let usable = recorded.virtualUsable.offsetBy(dx: deltaX, dy: deltaY)
    return LevelGeometry(
      percent: recorded.percent, realBounds: recorded.realBounds, realUsable: recorded.realUsable,
      virtualBounds: liveBounds, virtualUsable: usable)
  }

  // MARK: Slots

  /// The corners virtual displays may hang from, judged for the largest
  /// level a display can have.
  private func places(for display: RealDisplay) -> [DisplayPlacement.Place] {
    let real = realDisplays()
    let largest = LevelGeometry.virtualUsableSize(forRealUsable: display.usable.size, percent: ZoomSteps.all[1])
    return DisplayPlacement.freePlaces(
      for: CGSize(width: largest.width, height: largest.height + 40), home: display.bounds, realDisplays: real.map(\.bounds),
      heldVirtual: [], avoiding: Self.hotCorners())
  }

  /// Creates one small display at every free corner. The caller holds the lock.
  ///
  /// - Throws: ``DisplayPortError`` when no display could be made at all.
  private func createSlots(for display: RealDisplay) throws {
    // Size each idle slot for one ordinary step. The sizes are speculative:
    // a level of another percentage or display still resizes the slot it takes.
    // A much smaller display is not kept at the size asked for: macOS shows
    // 640x400 as 1280x800, which then overlaps the real display.
    let percentages = ZoomSteps.all.filter { $0 > ZoomSteps.base }
    let smallest = LevelGeometry.virtualUsableSize(forRealUsable: display.usable.size, percent: ZoomSteps.maximum)
    let fallback = CGSize(width: smallest.width, height: smallest.height + (measuredMenuBarHeight ?? 30))
    let found = places(for: display)
    guard !found.isEmpty else { throw DisplayPortError.unavailable(Strings.Failures.noCornerFree) }
    // The slots serve every real display, so their limit is the largest of
    // them, not the display that happens to be zoomed first.
    let reals = realDisplays().map(\.bounds.size) + [display.bounds.size]
    let limit = CGSize(
      width: (reals.map(\.width).max() ?? display.bounds.width).rounded(.up),
      height: (reals.map(\.height).max() ?? display.bounds.height).rounded(.up))
    let specs = found.enumerated().map { index, place -> DisplaySpec in
      let percent = index < percentages.count ? percentages[index] : nil
      let size =
        percent.map {
          let usable = LevelGeometry.virtualUsableSize(forRealUsable: display.usable.size, percent: $0)
          return CGSize(width: usable.width, height: usable.height + (measuredMenuBarHeight ?? 30))
        } ?? fallback
      let origin = DisplayPlacement.origin(for: size, at: place.corner, of: place.hostBounds)
      return DisplaySpec(
        width: Int(size.width), height: Int(size.height), refreshRate: display.refreshRate > 0 ? display.refreshRate : 60,
        originX: Double(origin.x), originY: Double(origin.y),
        serial: DisplayPlacement.serial(corner: place.corner, host: place.host), name: "multi-scale \(place.corner.rawValue)",
        // No level is ever larger than the real display it belongs to.
        maxWidth: Int(limit.width), maxHeight: Int(limit.height))
    }
    // All slots in one request: one configuration change instead of one per display.
    guard case .displays(let held) = try keeper.request(.createDisplays(specs)) else {
      throw DisplayPortError.unavailable(Strings.Failures.keeperGaveNoDisplays)
    }
    for heldDisplay in held {
      guard let index = specs.firstIndex(where: { $0.serial == heldDisplay.serial }) else { continue }
      let percent = index < percentages.count ? percentages[index] : nil
      slots.append(
        Slot(
          id: heldDisplay.id, corner: found[index].corner, hostBounds: found[index].hostBounds, limit: limit, preparedPercent: percent,
          preparedDisplayID: percent == nil ? nil : display.id))
    }
    guard !slots.isEmpty else { throw DisplayPortError.unavailable(Strings.Failures.noDisplayCreated) }
    // Wait for every slot to exist as a screen. Its size is not checked:
    // macOS brings a display back in the mode it last had, and an idle
    // slot's place simply follows the size it really has.
    for slot in slots { _ = waitForScreen(slot.id) }
    settle()
    Log.info("created \(slots.count) display slots: \(slots.map { $0.corner.rawValue }.joined(separator: ", "))")
  }

  /// Sizes one idle slot for a level the user is likely to ask for next.
  ///
  /// The resize runs away from the engine queue because it can take a moment.
  /// The slot is reserved while the resize is in flight, so the idle removal
  /// cannot take it away halfway. It becomes idle again afterwards: the size is
  /// a hint, never ownership. No display arrangement is accepted here; a slot
  /// macOS moved simply fails the exact checks in
  /// ``createLevel(on:percent:)`` and is resized there as before.
  private func prepareLevelLater(on display: RealDisplay, percent: Int, from currentPercent: Int) {
    DispatchQueue.global(qos: .utility).async { [self] in
      lock.lock()
      defer { lock.unlock() }
      let reals = realDisplays().map(\.bounds)
      guard !slots.isEmpty else { return }
      // A slot already carrying that percentage counts too: when it is the
      // level this zoom is leaving, it becomes idle with the right size.
      guard !slots.contains(where: { $0.preparedPercent == percent && $0.preparedDisplayID == display.id }) else { return }
      let candidates = slots.indices.filter { !slots[$0].inUse && serves(slots[$0], display, among: reals) }
      // The slot whose memory is farthest from the level in use is the safest
      // one to spend: the way back stays sized for as long as possible.
      guard
        let index = candidates.first(where: { slots[$0].preparedPercent == nil })
          ?? candidates.max(by: {
            let left = slots[$0].preparedPercent.map { abs($0 - currentPercent) } ?? 0
            let right = slots[$1].preparedPercent.map { abs($0 - currentPercent) } ?? 0
            return left < right
          })
      else { return }
      let usable = LevelGeometry.virtualUsableSize(forRealUsable: display.usable.size, percent: percent)
      let size = CGSize(width: usable.width, height: usable.height + (measuredMenuBarHeight ?? 30))
      if let current = measureNow(slots[index].id), abs(current.bounds.width - size.width) < 1, abs(current.bounds.height - size.height) < 1 {
        slots[index].preparedPercent = percent
        slots[index].preparedDisplayID = display.id
        return
      }
      let refreshRate = display.refreshRate > 0 ? display.refreshRate : 60
      // Reserve the slot, then let the lock go for the slow display change:
      // an unrelated level must not wait for a resize it did not ask for.
      slots[index].levelSize = size
      slots[index].acceptedOrigin = nil
      let slot = slots[index]
      lock.unlock()
      let measured = resizeDisplay(slot, to: size, refreshRate: refreshRate)
      lock.lock()
      guard slots.indices.contains(index), slots[index].id == slot.id else { return }
      slots[index].levelSize = nil
      slots[index].acceptedOrigin = nil
      guard measured != nil, slots[index].levelKey == nil else { return }
      slots[index].preparedPercent = percent
      slots[index].preparedDisplayID = display.id
      Log.info("prepared the \(slots[index].corner.rawValue) slot for \(percent)%")
    }
  }

  /// Reads a display once, without waiting for a requested size. The caller holds the lock.
  private func measureNow(_ id: UInt32) -> (bounds: CGRect, usable: CGRect)? {
    onMain {
      let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
      guard let screen = NSScreen.screens.first(where: { Self.displayID(of: $0) == id }) else { return nil }
      return (CGDisplayBounds(id), Self.topLeft(screen.visibleFrame, primaryHeight: primaryHeight))
    }
  }

  /// Gives a slot a new size and waits until macOS shows it. The caller holds the lock.
  private func resize(_ index: Int, to size: CGSize, refreshRate: Double) -> (bounds: CGRect, usable: CGRect)? {
    slots[index].levelSize = size
    slots[index].acceptedOrigin = nil
    return resizeDisplay(slots[index], to: size, refreshRate: refreshRate)
  }

  /// Asks the keeper for a new size and waits until macOS shows it. This
  /// helper touches no slot state, so speculative preparation can use it
  /// without keeping the adapter locked for the whole display change.
  private func resizeDisplay(_ slot: Slot, to size: CGSize, refreshRate: Double) -> (bounds: CGRect, usable: CGRect)? {
    let origin = slot.origin
    do {
      try keeper.request(
        .resizeDisplay(
          id: slot.id, width: Int(size.width), height: Int(size.height), refreshRate: refreshRate, originX: Double(origin.x),
          originY: Double(origin.y)))
    } catch {
      Log.error("the \(slot.corner.rawValue) slot refused \(Int(size.width))x\(Int(size.height)): \(error)")
      return nil
    }
    return measure(slot.id, expecting: size)
  }

  /// Removes all slots when none is in use any more.
  private func removeIdleSlots(timer number: Int) {
    lock.lock()
    defer { lock.unlock() }
    // A level came and went while this timer waited for the lock: a newer
    // timer counts the two minutes from then.
    guard number == removalNumber else { return }
    guard !slots.isEmpty, slots.allSatisfy({ !$0.inUse }) else { return }
    // A window that would not move stays on a display that stays: the slots
    // are kept for another round, and the window is tried again then.
    guard bringStraysHome()?.left == 0 else {
      removeSlotsLaterIfIdle()
      return
    }
    do {
      try keeper.request(.removeAllDisplays)
    } catch {
      // The keeper did not hear it, or its answer was lost: the displays may
      // still be there. Forgotten here, the next zoom would ask for a second
      // set beside them. The records stay, and the removal is asked for
      // again: asking twice does no harm.
      Log.error("the idle display slots could not be removed (\(error)); trying again later")
      removeSlotsLaterIfIdle()
      return
    }
    Log.info("removed \(slots.count) idle display slots")
    slots = []
    removal = nil
  }

  /// Accepts the places macOS chose and measures every level that moved.
  ///
  /// Idle slots need no measurement. A slot in use does: its windows moved
  /// with its display, so the engine is told the new virtual coordinates and
  /// shifts its records by the same amount. The slot's accepted place is kept
  /// only when that measurement reached the engine.
  ///
  /// - Returns: The slots in use whose geometry could not be measured.
  private func acceptPlaces(of indexes: [Int]) -> [Int] {
    var failed: [Int] = []
    var measurements: [LevelGeometryMeasurement] = []
    for index in indexes {
      let actual = CGDisplayBounds(slots[index].id).origin
      guard slots[index].inUse, let key = slots[index].levelKey, let size = slots[index].levelSize else {
        slots[index].acceptedOrigin = actual
        continue
      }
      guard let measured = measure(slots[index].id, expecting: size) else {
        failed.append(index)
        continue
      }
      slots[index].acceptedOrigin = actual
      measurements.append(
        LevelGeometryMeasurement(key: key, virtualDisplayID: slots[index].id, virtualBounds: measured.bounds, virtualUsable: measured.usable))
    }
    if !measurements.isEmpty { onLevelGeometry?(measurements) }
    return failed
  }

  /// Checks that every slot is still where it belongs and puts displaced
  /// ones back. Called on the engine queue after any change of the displays:
  /// macOS may apply an arrangement it remembers some time after a slot was resized.
  ///
  /// - Returns: Whether a slot that a level uses stays displaced. Its level's
  ///   geometry is then no longer true, and the caller has the engine start over.
  func reassertPlaces() -> Bool {
    lock.lock()
    defer { lock.unlock() }
    func displaced() -> [Int] {
      slots.indices.filter { CGDisplayBounds(slots[$0].id).origin != slots[$0].origin }
    }
    var moved = displaced()
    guard !moved.isEmpty else { return false }
    let detail = moved.map { index -> String in
      let actual = CGDisplayBounds(slots[index].id).origin
      return "\(slots[index].corner.rawValue) at (\(Int(actual.x)),\(Int(actual.y))) instead of (\(Int(slots[index].origin.x)),\(Int(slots[index].origin.y)))"
    }.joined(separator: "; ")
    Log.info("macOS moved display slots: \(detail); putting them back")
    _ = try? keeper.request(.placeDisplays(slots.map { DisplayOrigin(id: $0.id, x: Double($0.origin.x), y: Double($0.origin.y)) }))
    // The change takes a moment to show.
    for _ in 0..<10 {
      moved = displaced()
      if moved.isEmpty { return false }
      usleep(30_000)
    }
    // macOS may insist on its own arrangement. Accepting it is safe only
    // once every moved level was measured and the engine took that geometry.
    let failed = acceptPlaces(of: moved)
    if failed.isEmpty {
      Log.info("accepted the places macOS chose for \(moved.count) display slots")
    } else {
      Log.error("\(failed.count) display slots in use could not be put back or measured")
    }
    return !failed.isEmpty
  }

  /// Makes sure every slot is where it belongs. The caller holds the lock.
  ///
  /// macOS remembers an arrangement for every set of displays and may apply
  /// it after a change. The slots are checked until they have been in place
  /// for three checks in a row, and put back when they are not. A later move
  /// is caught by ``reassertPlaces()``.
  private func settle() {
    var stable = 0
    var corrections = 0
    for _ in 0..<48 {
      let displaced = slots.indices.filter { CGDisplayBounds(slots[$0].id).origin != slots[$0].origin }
      if displaced.isEmpty {
        // Three checks 25 ms apart: in place for at least 50 ms.
        stable += 1
        if stable >= 3 { return }
      } else if corrections < 2 {
        stable = 0
        corrections += 1
        let detail = displaced.map { index -> String in
          let actual = CGDisplayBounds(slots[index].id).origin
          return
            "\(slots[index].corner.rawValue) at (\(Int(actual.x)),\(Int(actual.y))) instead of (\(Int(slots[index].origin.x)),\(Int(slots[index].origin.y)))"
        }.joined(separator: "; ")
        Log.info("putting displaced display slots back: \(detail)")
        _ = try? keeper.request(.placeDisplays(slots.map { DisplayOrigin(id: $0.id, x: Double($0.origin.x), y: Double($0.origin.y)) }))
      } else {
        // macOS insists on its own place. A level that moved is measured now,
        // and the engine shifts its records by the same amount instead of
        // restoring and zooming every window again.
        let failed = acceptPlaces(of: displaced)
        if failed.isEmpty {
          Log.info("accepted the places macOS chose for \(displaced.count) display slots")
        } else {
          Log.error("\(failed.count) display slots in use could not be measured where macOS put them")
        }
        return
      }
      usleep(25_000)
    }
  }

  // MARK: Measuring

  /// Waits until a virtual display exists as a screen, whatever its size.
  ///
  /// - Returns: The display's bounds, or `nil` after 3 seconds.
  private func waitForScreen(_ id: UInt32) -> CGRect? {
    for _ in 0..<200 {
      // Waiting for macOS, with a limit, is not hanging: every look that
      // came back from the main thread is a sign of life for the heartbeat.
      EngineProgress.mark()
      let bounds: CGRect? = onMain {
        let bounds = CGDisplayBounds(id)
        guard bounds.width > 0, let screen = NSScreen.screens.first(where: { Self.displayID(of: $0) == id }),
          abs(screen.frame.width - bounds.width) < 1
        else { return nil }
        return bounds
      }
      if let bounds { return bounds }
      usleep(15_000)
    }
    Log.error(
      "virtual display \(id) did not appear as a screen within 3 seconds (in a mirror set: \(CGDisplayIsInMirrorSet(id) != 0), mirrors display \(CGDisplayMirrorsDisplay(id)))"
    )
    return nil
  }

  /// Waits for a virtual display to have a size as a screen, and reads its
  /// bounds and usable area.
  ///
  /// - Parameters:
  ///   - id: The display.
  ///   - size: The size to wait for.
  private func measure(_ id: UInt32, expecting size: CGSize) -> (bounds: CGRect, usable: CGRect)? {
    // Screens are updated by the main run loop; poll it for up to 3 seconds.
    for _ in 0..<200 {
      // As in ``waitForScreen(_:)``: a look that came back is a sign of life.
      EngineProgress.mark()
      let found: (CGRect, CGRect)? = onMain {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        guard let screen = NSScreen.screens.first(where: { Self.displayID(of: $0) == id }) else { return nil }
        let bounds = CGDisplayBounds(id)
        guard abs(bounds.width - size.width) < 1, abs(bounds.height - size.height) < 1 else { return nil }
        // The screen object can lag behind the display's bounds for a moment.
        guard abs(screen.frame.width - bounds.width) < 1, abs(screen.frame.height - bounds.height) < 1 else { return nil }
        return (bounds, Self.topLeft(screen.visibleFrame, primaryHeight: primaryHeight))
      }
      if let found { return found }
      usleep(15_000)
    }
    // Say what was seen instead: this is the line that explains a refusal.
    let seen: String = onMain {
      let bounds = CGDisplayBounds(id)
      let screen = NSScreen.screens.first(where: { Self.displayID(of: $0) == id })
      return "bounds \(Int(bounds.width))x\(Int(bounds.height)), screen \(screen.map { "\(Int($0.frame.width))x\(Int($0.frame.height))" } ?? "missing")"
    }
    Log.error("virtual display \(id) did not reach \(Int(size.width))x\(Int(size.height)) within 3 seconds: \(seen)")
    return nil
  }

  // MARK: Helpers

  /// The tool's own virtual displays that exist right now.
  static func virtualDisplayIDs() -> [CGDirectDisplayID] {
    (onlineDisplayIDs() ?? []).filter(isVirtual)
  }

  /// How many displays are real and how many are the tool's own, from one
  /// list, so that the two numbers describe the same moment. `nil` when
  /// the list could not be read. For the doctor report.
  static func displayCounts() -> (real: Int, virtual: Int)? {
    guard let ids = onlineDisplayIDs() else { return nil }
    let virtual = ids.filter(isVirtual).count
    return (ids.count - virtual, virtual)
  }

  /// Every display that exists right now, or `nil` when macOS did not say.
  ///
  /// "Did not say" is not "none": whoever is about to let displays go
  /// because nothing is on them must be able to tell the two apart.
  /// The displays the machine reports as online right now, or nil when the
  /// list cannot be read. `StatusItemController` identifies the pressed menu
  /// bar item's display through this when `NSScreen` has no answer.
  static func onlineDisplayIDs() -> [CGDirectDisplayID]? {
    var count: UInt32 = 0
    guard CGGetOnlineDisplayList(0, nil, &count) == .success else { return nil }
    guard count > 0 else { return [] }
    var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
    guard CGGetOnlineDisplayList(count, &ids, &count) == .success else { return nil }
    return Array(ids.prefix(Int(count)))
  }

  /// Whether a display exists right now and is not one of the tool's own.
  ///
  /// A screen object can outlive its display for a moment. Such a screen
  /// answers no question about itself, so it must not be taken for a real
  /// display: the removal of a virtual display would otherwise look like a
  /// change of the real ones.
  static func isReal(_ id: CGDirectDisplayID) -> Bool {
    (onlineDisplayIDs() ?? []).contains(id) && !isVirtual(id)
  }

  /// Whether a display is one of the tool's own.
  static func isVirtual(_ id: CGDirectDisplayID) -> Bool {
    CGDisplayVendorNumber(id) == VirtualDisplayIdentity.vendorID && CGDisplayModelNumber(id) == VirtualDisplayIdentity.productID
  }

  static func displayID(of screen: NSScreen) -> CGDirectDisplayID? {
    (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value
  }

  /// The bounds of every display of the tool's own that exists right now,
  /// with a level on it or not, in global coordinates. The pointer bridge
  /// fences all of them. Safe on any thread.
  static func virtualDisplayBounds() -> [CGRect] {
    (onlineDisplayIDs() ?? []).filter(isVirtual).map { CGDisplayBounds($0) }
  }

  /// The screens a person can see, the primary one first.
  ///
  /// The tool's own displays are screens too, and while a zoomed app is in
  /// front one of them is even the main screen, with the active menu bar.
  /// Nobody looks at them: every window of the tool's own asks here where to
  /// go. Main thread only.
  static var realScreens: [NSScreen] {
    NSScreen.screens.filter { displayID(of: $0).map(isReal) ?? false }
  }

  /// Puts one of the tool's own windows on a real screen when most of it is
  /// on none, a little above the middle as `center()` would.
  ///
  /// The Settings and setup windows call this before they open: a window
  /// that was centred while a zoomed app was in front sits on that app's
  /// display. Main thread only.
  static func keepOnRealScreen(_ window: NSWindow) {
    let frame = window.frame
    func shared(_ screen: NSScreen) -> CGFloat {
      let common = screen.frame.intersection(frame)
      return common.isNull ? 0 : common.width * common.height
    }
    let real = realScreens
    let onReal = real.map(shared).max() ?? 0
    let onAny = NSScreen.screens.map(shared).max() ?? 0
    // Mostly on a real screen already: the user put it there.
    if onReal > 0, onReal >= onAny { return }
    guard let target = real.first else { return }
    let usable = target.visibleFrame
    window.setFrameOrigin(NSPoint(x: usable.midX - frame.width / 2, y: usable.minY + (usable.height - frame.height) * 2 / 3))
  }

  private static func uuid(of id: CGDirectDisplayID) -> String {
    guard let uuid = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue() else { return "" }
    return CFUUIDCreateString(nil, uuid) as String
  }

  /// Converts an AppKit rectangle (origin bottom-left of the primary screen)
  /// to global display coordinates (origin top-left).
  static func topLeft(_ rect: CGRect, primaryHeight: CGFloat) -> CGRect {
    CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
  }

  /// Which screen corners have a hot-corner action, from the Dock's settings.
  static func hotCorners() -> HotCorners {
    func isHot(_ key: String) -> Bool {
      // 0 and 1 mean "no action".
      let value = CFPreferencesCopyAppValue(key as CFString, "com.apple.dock" as CFString) as? Int ?? 0
      return value > 1
    }
    return HotCorners(
      topLeft: isHot("wvous-tl-corner"), topRight: isHot("wvous-tr-corner"), bottomLeft: isHot("wvous-bl-corner"),
      bottomRight: isHot("wvous-br-corner"))
  }

  /// Moves one window that still sits on a level's display to the matching
  /// place on the real display.
  ///
  /// The window list can lag behind a move by a moment, so the window's
  /// position is read again from the app itself: a window that the engine has
  /// just restored is already on the real display and must not be touched.
  private static func moveBack(window: CGWindowID, pid: pid_t, geometry: LevelGeometry) -> Bool {
    // A window of the tool's own is moved on the main thread.
    (try? AccessibilityWindows.ownWindows(pid) {
      move(window: window, pid: pid) { frame in
        // Already off this display: nothing to do.
        geometry.virtualBounds.contains(CGPoint(x: frame.midX, y: frame.midY)) ? geometry.toReal(frame).origin : nil
      }
    }) ?? false
  }

  /// Moves one window to the origin `target` gives for its frame, as its app
  /// reports that frame right now. `target` answers `nil` for a window that
  /// is to stay where it is.
  ///
  /// - Returns: Whether the app accepted the move.
  private static func move(window: CGWindowID, pid: pid_t, to target: (CGRect) -> CGPoint?) -> Bool {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, accessibilityTimeLimit)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success else { return false }
    for element in (value as? [AXUIElement]) ?? [] {
      var number: CGWindowID = 0
      guard MSWindowNumber(element, &number) == .success, number == window else { continue }
      guard let frame = AccessibilityWindows.frame(of: element), var origin = target(frame), let position = AXValueCreate(.cgPoint, &origin)
      else { return false }
      return AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position) == .success
    }
    return false
  }

  /// Moves those of an app's windows that are named in `wanted`, each to the
  /// origin `target` gives for its frame as the app reports it right now.
  /// The app is asked for its windows once.
  ///
  /// - Returns: Which of the wanted windows the app lists as its windows,
  ///   and which of them it moved. A window an app lists is a window of
  ///   the user's, also while the window server shows nothing of it: a
  ///   minimized one. Nothing is listed when the app does not answer.
  private static func bringHome(_ wanted: Set<CGWindowID>, of pid: pid_t, to target: (CGRect) -> CGPoint?) -> (
    listed: Set<CGWindowID>, moved: Set<CGWindowID>
  ) {
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, accessibilityTimeLimit)
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value) == .success else { return ([], []) }
    var listed: Set<CGWindowID> = []
    var moved: Set<CGWindowID> = []
    for element in (value as? [AXUIElement]) ?? [] {
      var number: CGWindowID = 0
      guard MSWindowNumber(element, &number) == .success, wanted.contains(number) else { continue }
      listed.insert(number)
      // A window that is to stay where it is, or that cannot say where it is.
      guard let frame = AccessibilityWindows.frame(of: element), var origin = target(frame), let position = AXValueCreate(.cgPoint, &origin)
      else { continue }
      if AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, position) == .success { moved.insert(number) }
    }
    return (listed, moved)
  }

  /// A window considered by the all-desktop evacuation, with the display it
  /// sits on and whether it covers that whole display.
  struct EvacuationCandidate {
    let window: ServerWindow
    let home: CGRect
    let coversHome: Bool
  }

  /// The ordinary windows on `homes` that may belong to a user app.
  ///
  /// Full-display windows stay in the answer: only the owning app can say
  /// whether one is a borderless document window rather than a wallpaper or
  /// dimming surface. Menu-bar strips stay out because every app holds one.
  static func evacuationCandidates(windows: [ServerWindow], homes: [CGRect], excludingOwner: pid_t) -> [EvacuationCandidate] {
    windows.compactMap { window in
      guard window.layer == 0, window.owner != excludingOwner,
        let home = homes.first(where: { $0.contains(CGPoint(x: window.frame.midX, y: window.frame.midY)) })
      else { return nil }
      let isMenuBarStrip = window.frame.minY == home.minY && window.frame.width >= home.width && window.frame.height <= 60
      guard !isMenuBarStrip else { return nil }
      return EvacuationCandidate(window: window, home: home, coversHome: window.frame.contains(home))
    }
  }

  /// How many evacuation candidates are known user windows at this look.
  ///
  /// A full-display window counts only after its app lists it: being visible
  /// is not enough for a surface that may belong to a display-wide overlay.
  /// Every other candidate keeps the old evidence: shown on a desktop or
  /// listed by its app.
  static func evacuationWindowsLeft(_ candidates: [EvacuationCandidate], shown: Set<CGWindowID>, listed: Set<CGWindowID>) -> Int {
    candidates.filter { candidate in
      candidate.coversHome ? listed.contains(candidate.window.id) : shown.contains(candidate.window.id) || listed.contains(candidate.window.id)
    }.count
  }

  /// Brings every window that sits on one of the given displays onto the
  /// main real display, at the same place relative to its display's corner.
  ///
  /// The last resort when the record of moved windows cannot be read, and
  /// the last look before displays are removed. Nobody knows which window
  /// belongs where, but a window on a display nobody can see helps nobody,
  /// and removing that display would send the window to the first desktop.
  /// Sizes stay as they are: the real sizes were in the record.
  ///
  /// A window counts when it is somebody's: it is shown on a desktop, the
  /// one in front or another, or its app lists it, which is how a minimized
  /// window is found (the window server shows nothing of it, and the app
  /// can still move it; measured on macOS 26.5). The window server also
  /// lists many windows that apps hold and never show. Those are nobody's:
  /// counted, they would keep the displays for ever. One thing stays out of
  /// reach: a minimized window of an app that does not answer right now.
  ///
  /// - Parameter displays: The displays to clear: this instance's own (its
  ///   slots, or what its keeper holds). Never "every display with the
  ///   tool's identity": another agent's displays have that identity too.
  /// - Returns: How many windows were moved, and how many are still on those
  ///   displays: a window on another desktop is, and one whose app does not
  ///   answer. A caller removes the displays only when none is left. `nil`
  ///   when the window server did not list its windows: an unknown number is
  ///   not zero, and the caller keeps the displays.
  static func evacuate(_ displays: [CGDirectDisplayID]) -> (moved: Int, left: Int)? {
    guard let result = evacuateDetailed(displays) else { return nil }
    return (result.moved.count, result.left)
  }

  /// The detailed form of ``evacuate(_:)``: which windows moved, not only how many.
  private static func evacuateDetailed(_ displays: [CGDirectDisplayID]) -> (moved: Set<CGWindowID>, left: Int)? {
    // Displays that could not be listed are not displays that are gone:
    // read as "none of them exists", the caller would have the keeper
    // remove displays that may hold windows.
    guard let existing = onlineDisplayIDs() else { return nil }
    let online = Set(existing)
    let homes = displays.filter { online.contains($0) && isVirtual($0) }.map { CGDisplayBounds($0) }
    guard !homes.isEmpty else { return ([], 0) }
    // The display with the menu bar at the origin: never one of the tool's own.
    let real = CGDisplayBounds(CGMainDisplayID())
    func home(of frame: CGRect) -> CGRect? { homes.first { $0.contains(CGPoint(x: frame.midX, y: frame.midY)) } }
    // The windows on those displays that can be somebody's, shown or not.
    // A window that covers its whole display stays a candidate: whether it is
    // a user window is decided by the app that owns it, not by its size.
    func candidates() -> [EvacuationCandidate]? {
      guard let all = WindowServer.allWindows() else { return nil }
      return Self.evacuationCandidates(windows: all, homes: homes, excludingOwner: getpid())
    }
    // Each look starts from what is there now: the windows on the displays,
    // which of them are shown on a desktop, and which of them their apps
    // list. A window that was opened or minimized there since the look
    // before counts like any other. The window list can lag behind a move
    // by a moment (behind the moves made here, and behind a restore that
    // brought a window home just before), so a window that still seems to
    // be there is looked at again: four looks that move, and a last one
    // that only counts, so that the answer is about what is there after the
    // last move and not before it.
    var moved: Set<CGWindowID> = []
    var left = 0
    // The windows an app has listed at any look. An app that stops answering
    // later does not take that back: a minimized window is known through
    // its app alone, and stays known while the window server has it there.
    var listed: Set<CGWindowID> = []
    let looksThatMove = 4
    for look in 0...looksThatMove {
      if look > 0 { usleep(150_000) }
      guard let found = candidates() else { return nil }
      guard !found.isEmpty else { return (moved, 0) }
      guard let shown = WindowServer.windowsShownOnAnyDesktop() else { return nil }
      // One question to each app that owns such a window.
      for (owner, windows) in Dictionary(grouping: found, by: { $0.window.owner }) {
        let result = try? AccessibilityWindows.ownWindows(owner) {
          bringHome(Set(windows.map { $0.window.id }), of: owner) { frame in
            // The last look moves nothing.
            guard look < looksThatMove else { return nil }
            // Where the window is, its app says: one that is back on a real
            // display already stays there, and the others are placed from
            // the display they are really on.
            guard let home = home(of: frame) else { return nil }
            // Below the menu bar, and with enough of the title bar on the screen to take hold of.
            let x = min(max(real.minX, real.minX + frame.minX - home.minX), real.maxX - 80)
            let y = min(max(real.minY + 40, real.minY + frame.minY - home.minY), real.maxY - 80)
            return CGPoint(x: x, y: y)
          }
        }
        listed.formUnion(result?.listed ?? [])
        moved.formUnion(result?.moved ?? [])
      }
      // The windows that are there at this look and are somebody's. Those
      // that were moved just now are among them: the next look tells
      // whether they have left.
      left = Self.evacuationWindowsLeft(found, shown: shown, listed: listed)
      if left == 0 { return (moved, 0) }
    }
    return (moved, left)
  }
}
