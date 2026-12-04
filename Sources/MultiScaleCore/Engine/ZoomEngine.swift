import CoreGraphics
import Foundation

/// The only owner of zoom state.
///
/// Keys, the popover, the command line and the demo all end in ``apply(_:_:)``.
/// The engine hides the order of a zoom step (journal, cover, display, place,
/// verify, commit, reveal), the fit rule, the rollback, the lifetime of levels
/// and the one restore path behind a handful of calls. The presenter, the
/// pointer bridge and the interface only read ``snapshot``.
///
/// The engine is not thread safe. The agent calls it from one serial queue;
/// unit tests call it directly with fakes for the ports.
public final class ZoomEngine {
  /// One zoomed app.
  private struct AppState {
    var app: AppIdentity
    var requestedStep: Int
    var appliedPercent: Int
  }

  /// One window taking part in a step.
  private struct Member {
    let info: WindowInfo
    /// Where the window is on screen now, on the real display.
    let onScreen: CGRect
    let display: RealDisplay
    /// Where the window is before the step. A failed step returns to it.
    let pre: Placement
  }

  /// A finished step whose stills are still on screen.
  private struct HeldReveal {
    let app: AppIdentity
    let keys: Set<LevelKey>
    let windows: [WindowID]
  }

  /// How placing the windows of a step ended.
  private enum Placing {
    case placed([WindowID: CGRect])
    case tooLarge(fitted: Int, minimum: CGSize, needed: CGSize, onScreen: CGSize)
    case failed(MSFailure)
  }

  private let ports: EnginePorts
  private var journal: Journal
  private var settings: Settings
  private var levels: [LevelKey: LevelRecord] = [:]
  /// Levels whose displays this run asked the keeper for and measured. Journal
  /// records are evidence for restore until then, not live display allocations.
  private var allocatedLevels: Set<LevelKey> = []
  private var apps: [Int32: AppState] = [:]
  private var covered: [Int32: [CGRect]] = [:]
  private var revision: UInt64 = 0
  /// Apps that were launched a moment ago and have a remembered zoom, or
  /// windows whose real size is owed to them.
  private var pendingRezoom: [Int32: Relaunch] = [:]
  /// Remembered zooms that running apps are owed, by process number: each
  /// was refused for a passing reason when the tool started, or when the
  /// displays or the session settled. With the moment of the refusal and the
  /// percentage that was refused. Every check tries again
  /// (``serveOwedRezooms()``).
  ///
  /// Not an app whose windows still owe their real sizes (it quit while it
  /// was zoomed, and has records): its next zoom or launch gives them back
  /// first, as before. Nor an app that a launch's wait tries
  /// (``pendingRezoom``).
  private var owedRezooms: [Int32: Owed] = [:]
  /// The processes whose launch's wait ended with a try of their zoom at the
  /// last look of ``servePendingRezooms()``. The retry of a zoom that is owed
  /// leaves them to the next check (``serveOwedRezooms()``): one check moves
  /// a window out and back once at most. A wait that has not ended goes first
  /// anyway, and ends what is owed when its try succeeds or meets a refusal
  /// that lasts.
  private var triedByALaunch: Set<Int32> = []
  /// A remembered zoom that one running app is owed (``owedRezooms``).
  private struct Owed {
    let app: AppIdentity
    /// The moment of the refusal.
    let since: Date
    /// The percentage that was refused. With another one remembered by then,
    /// the user has decided since, for this copy of the app or for another.
    let step: Int
    /// When a check looked at it last. A clock that shows an earlier time
    /// was set back, and the half minute cannot be counted any more.
    var lookedAt: Date
  }
  /// One window of one running process.
  private struct WindowKey: Hashable {
    let pid: Int32
    let window: WindowID
  }
  /// A process the engine knows to be running.
  private struct Running {
    var bundleID: String
    /// When its launch was reported; `nil` for one that ran when the engine started.
    var since: Date?
  }
  /// The processes the engine knows to be running: the ones that ran when
  /// it started, and every one whose launch it was told of since, until its
  /// end.
  private var alive: [Int32: Running] = [:]
  /// How long before the end of a process another process of its app can
  /// have been launched and still be that app coming back, in seconds. Some
  /// apps start their successor before they are gone themselves. A process
  /// that has been running for longer than this is a second copy.
  static let successorWindow: TimeInterval = 10
  /// For a process whose end was seen in this run and that left records:
  /// the other processes of its app that were running at that moment, each
  /// with whether it had been launched only a moment before
  /// (``successorWindow``).
  ///
  /// A record waits for the app to be launched again. A second copy of the
  /// app that ran beside the one that ended is not that launch: its windows
  /// never had the shrunken sizes on record (``isRecord(_:for:)``), and it
  /// must not drop the records as spent (``maySpend(_:for:)``). A process
  /// that was launched a moment before the end may be the app coming back:
  /// its windows are given their sizes, and it takes no record away either,
  /// because it may as well be a copy (``lent``). Kept in memory only: after
  /// a restart of the tool every process of the app counts, as before.
  struct EndedProcess: Hashable {
    let pid: Int32
    let bundleID: String
  }
  private var ranBeside: [EndedProcess: [Int32: Bool]] = [:]
  /// A record lent to one window of a process that may be the app's successor.
  private struct Loan {
    /// The borrower process and window. One window can hold only one loan,
    /// so it cannot grow once per look-alike record.
    var borrower: WindowKey
    /// Correction tries made for this borrower. A transient refusal gets one
    /// retry; a window that still refuses is left alone rather than moved at every check.
    var attempts = 0
    /// The first try plus one retry.
    static let maximumAttempts = 2
  }
  /// Loans by the record's own process and window. The record itself stays
  /// unspent for the launch it may be meant for; this memory only keeps the
  /// loan attached to one borrower window.
  private var lent: [WindowKey: Loan] = [:]
  /// The record each window was corrected with in this process's launch.
  /// Without this memory one window can take a second record whose shrunken
  /// size is the real size the first correction just gave it.
  private var correctedInLaunch: [WindowKey: WindowKey] = [:]
  /// Records that are bound to a window of a running process, because that
  /// window did not take its size (see ``correct(_:of:placing:)``): they
  /// are that process's alone.
  private var bound: Set<WindowKey> = []
  /// Relaunched windows that still owe their place as well as their size:
  /// the first correction was allowed to give the place back and the window
  /// refused the frame. Kept in memory only: after a restart of the tool
  /// such a window gets its size back at the place it has.
  private var placeOwed: Set<WindowKey> = []
  /// Set while the displays change. No zoom is applied.
  private var displaysChanging = false
  /// Set while the session is paused: another user's session, the lock
  /// screen. No zoom is applied.
  private var sessionPaused = false
  /// Whether either holds. Each has its own end: displays that settle do not
  /// end a session's pause, and the other way round.
  private var paused: Bool { displaysChanging || sessionPaused }
  /// The path of a damaged journal that could not be moved aside at the
  /// start and is still where the next record would go. See
  /// ``damagedJournalIsAside()``.
  private var damagedJournalPath: String?
  /// Set by the restore of a quit. The agent is on its way out: nothing is
  /// zoomed any more and no event is acted on, whatever still waits in the
  /// queue behind that restore.
  private var closed = false
  /// Whether the journal on disk is older than the one in memory, because a
  /// write failed. It is written again at every periodic check.
  private var journalUnsaved = false
  /// What the journal file says: what was read at the start, or written
  /// last. Nobody else writes it while this engine owns it, so this is the
  /// word on the file while its folder is out of reach
  /// (``journalFileIsCurrent()``). `nil` while the file could not be read.
  private var journalOnFile: Journal?
  /// Windows this engine already put back during recovery. Restore-only mode
  /// reuses one engine while its notice is up, so a stale copy imported by a
  /// later write must not move such a window away from where the user put it.
  private var restoredInRecovery: [JournalEntry] = []
  /// Whether the start's read found no record, or failed, while the folder
  /// was out of reach: the file on the volume was not read, and may name
  /// windows of the run before. The volume went away in the moment between
  /// the lock, which lies in that folder, and the read. Nothing is zoomed and
  /// nothing is written in this run, also when the folder is back, so nothing
  /// goes over the file: the next start reads it, and does with it what a
  /// start does.
  private var journalUnread = false
  /// Whether the settings in memory may be the defaults only because their
  /// folder could not be reached. Tracked apart from the journal: the volume
  /// can return between the two reads, and the files are independent.
  private var settingsUnread = false
  /// Whether settings recovered after an unread start still owe one pass of
  /// their remembered zooms. Kept apart from the unread state: any caller may
  /// be the first to read the returning file, while the reapplication is owed once.
  private var rememberedReapplicationPending = false
  /// Set when the settings could not be written. They are written again at
  /// the next change and at every periodic check until that works: what the
  /// user chose must not be gone at the next start.
  private var settingsUnsaved = false
  /// A settings change made before the settings on disk were read.
  private enum PendingSettingsEdit {
    /// A remembered zoom, kept by bundle id so that only the latest choice is replayed.
    case rememberedStep(bundleID: String, name: String, step: Int)
    /// Any other edit, replayed in the order the user made it.
    case edit((inout Settings) -> Void)
  }

  /// Changes the user chose while the settings on disk were not read yet.
  /// They are applied in order once the file can be read without replacing
  /// what it holds with defaults.
  private var pendingSettingsEdits: [PendingSettingsEdit] = []
  /// Whether the user was told that the journal could not be written.
  private var journalFailureTold = false
  /// Why the last write of the journal failed, in the system's words ("No
  /// space left on device"); `nil` when the last write went through. For the
  /// answer of a quit and of a restore whose record stayed unwritten: a
  /// failure that swallows its cause leaves the reader to guess the fix.
  public private(set) var journalWriteFailure: String?

  /// An app that was launched a moment ago.
  ///
  /// An app brings its windows back one after another, so the launch is
  /// looked at again at every check until ``rezoomPatience`` has passed.
  private struct Relaunch {
    var app: AppIdentity
    var since: Date
    /// Whether the app's first window was seen and its remembered zoom applied.
    var served = false
    /// Whether the first answered look already had its one chance to give places back.
    /// A launch kept unserved by a passing failure must not treat every later look as the first.
    var placesOffered = false
    /// Whether a window of the app is there and has not taken its real size
    /// yet. The app is not zoomed while that holds.
    var sizeOwed = false
    /// Whether the app has said which windows it has, at least once. Until
    /// then nobody knows whether a window with a shrunken size is there.
    var looked = false
    /// Whether the app's remembered zoom is switched on when the wait ends
    /// without a window. For an app that was running without one when the
    /// tool started: it is not at its launch, and may open its first window
    /// at any time. An app that was launched and shows no window for half a
    /// minute is left alone, as before.
    var zoomsWhenTheWaitEnds = false
  }
  /// Windows that could not follow their app's zoom, by window number.
  private var leftBehind: [WindowID: LeftBehind] = [:]

  /// A window that could not follow its app's zoom, and when to try again.
  ///
  /// Without this, the periodic check would try every two seconds, and each
  /// try moves the window to the level's display and back: it would jump away
  /// and return for as long as the app is zoomed.
  private struct LeftBehind {
    var pid: Int32
    /// The app's zoom and the window's size at the try. Another zoom or
    /// another size is a new question. No size means "whatever its size":
    /// the window was taken out of the zoom on purpose.
    var percent: Int
    var size: CGSize?
    /// `.distantFuture` for a window that is too large: only another size or
    /// another zoom can change that.
    var until: Date
  }

  /// How long a window whose move failed is left alone before the next try.
  /// A failed request costs a second of the engine's time.
  static let followRetryPause: TimeInterval = 10
  /// Sizes below which a window refused to shrink, per axis (zero: unknown).
  /// Hints only: they save a second display creation, never decide a fit
  /// (decision R30). A step that starts at the percentage a hint points to
  /// asks the windows that set it for less than they once refused, and
  /// stays there only when they refuse again
  /// (``hintedFit(_:percent:above:)``, ``HintedFit/holds(in:)``).
  private var sizeHints: [WindowID: CGSize] = [:]
  /// What the windows of the pass in progress took when they were asked for
  /// less than they once refused. Set by ``place(_:app:percent:asking:)``.
  private var probed: [WindowID: CGRect] = [:]
  /// By how much a window is asked to go below the size it once refused, in
  /// points. More than the steps in which some windows resize (a terminal's
  /// rows and columns): a window that can be smaller shows it.
  static let hintProbe: CGFloat = 64

  /// A percentage below the one that was asked for, which remembered
  /// smallest sizes point to.
  private struct HintedFit {
    let percent: Int
    /// The windows whose remembered sizes set that percentage, each with
    /// the size it refused on the axes that count (zero on the other).
    let limits: [WindowID: CGSize]
    /// What the level that was asked for offers each of those windows on
    /// the axes that count (zero on the other).
    let offers: [WindowID: CGSize]

    /// Whether the windows still refuse the level that was asked for: each
    /// window that set the percentage was asked for less than its remembered
    /// size, and what it took is judged by the fit rule of that level — a
    /// window that fits it can do more than the hint knew, however close to
    /// its remembered size it stopped.
    ///
    /// A window that closed during the step limits nothing any more: then,
    /// too, the percentage that was asked for has to be tried itself.
    ///
    /// - Parameter probed: What each window took when it was asked for less.
    func holds(in probed: [WindowID: CGRect]) -> Bool {
      limits.allSatisfy { window, limit in
        guard let frame = probed[window], let offer = offers[window] else { return false }
        let wide = limit.width == 0 || frame.width > offer.width + FitPlanner.slack
        let tall = limit.height == 0 || frame.height > offer.height + FitPlanner.slack
        return wide && tall
      }
    }
  }
  /// The windows moved so far in the step in progress. A failed step moves
  /// only these back, so "no window was moved" stays literally true.
  private var touched: Set<WindowID> = []
  /// Where each window of the step in progress is after its last move, as
  /// read back, while that is not where it was before the step. Every move of
  /// the step forgets it first and keeps the answer (``moveInStep(_:of:pid:)``),
  /// so a window that refused its move, or is back where it was, has none, and
  /// neither has one whose last move ended without an answer, also in "gone":
  /// where that window is, is not known. A retry keeps a window that took its
  /// move and then closed on record with it, in its failed step
  /// (``finishFailedStep(_:app:failure:percent:retrying:)``) and when all its
  /// windows closed before the commit.
  private var framesTaken: [WindowID: CGRect] = [:]
  /// What each window was last asked for in the step in progress, and how
  /// often a move of it was tried. A single unanswered forward move may have
  /// reached the window before its app ended; dropping the write-ahead entry
  /// then loses the real size the answer was written to protect.
  private var framesAsked: [WindowID: CGRect] = [:]
  private var moveAttempts: [WindowID: Int] = [:]
  /// The windows whose entries this step wrote for the first time. Only such
  /// an entry may be dropped when the step never moved its window at all.
  private var createdInStep: Set<WindowID> = []
  /// Whether the step in progress is a retry whose closed windows may need
  /// their write-ahead record. Only such a step pays for the window-server
  /// look that tells "closed before the move" from "moved, then closed".
  private var movesCheckExistence = false

  /// The state as readers see it. Replaced after every change.
  public private(set) var snapshot = ZoomSnapshot()

  /// Called on the engine's queue after every change of ``snapshot``.
  public var onSnapshot: ((ZoomSnapshot) -> Void)?

  /// Asked just before the stills of a step are replaced by the live picture.
  /// `true` means more key presses are waiting for that app, so the reveal is
  /// held back and an in-between picture is never shown.
  public var shouldHoldReveal: ((Int32) -> Bool)?
  private var heldReveals: [Int32: HeldReveal] = [:]

  /// A problem found while loading the journal, for the interface to show.
  public private(set) var startupFailure: MSFailure?

  /// How long an entry waits after its window disappeared (decision R28).
  public static let closingGrace: TimeInterval = 3

  /// How long a launched app is watched for its first window.
  public static let rezoomPatience: TimeInterval = 30

  /// Creates the engine and loads the journal and the settings.
  ///
  /// - Parameter ports: The system, or fakes of it.
  public init(ports: EnginePorts) {
    self.ports = ports
    let reachable = ports.journal.folderIsReachable
    let read = Result { try ports.journal.load() }
    // Whether the folder was there through the read. A folder that is gone
    // reads as an empty record, which says nothing of the file on its volume,
    // and a read that failed as the folder went away says as little.
    let held = reachable && ports.journal.folderIsReachable
    journal = (try? read.get()) ?? Journal()
    switch read {
    case .success where held || journal != Journal():
      // A read that found a record did read the file, before the volume went
      // away or as it came back.
      journalOnFile = journal
      ports.journal.noteLastReadAsAdopted()
    case .failure(JournalError.unreadable(let path)) where held:
      // This engine owns the journal: it moves the damaged file aside, so
      // that the next record can be written, and says where it is.
      let moved = ports.journal.quarantine()
      // Not moved: the file stays where it is, and nothing is written over it.
      if moved == nil { damagedJournalPath = path } else { journalOnFile = Journal() }
      let kept = moved ?? path
      startupFailure = MSFailure(
        .partialRestore, what: Strings.Failures.journalUnreadable(kept), leftChanged: Strings.Failures.journalUnreadableLeft,
        fix: Strings.Failures.journalUnreadableFix)
    case .success, .failure:
      // A read that threw established nothing — also when the reachability
      // answers bracketing it both passed: the folder can blink inside one
      // read, and the pinned store reports exactly that as an error.
      journalUnread = true
      startupFailure = Self.recordOutOfReach
    }
    let settingsFolderWasReachable = ports.journal.folderIsReachable
    settings = ports.settings.load()
    let settingsReadHeld = settingsFolderWasReachable && ports.journal.folderIsReachable
    settingsUnread = !settingsReadHeld && settings == Settings()
    rememberedReapplicationPending = settingsUnread
    // Levels of a previous run: restore needs their geometry.
    for record in journal.levels { levels[record.key] = record }
    bindRecordsOfRunningProcesses()
    // Who runs now: a copy of an app that is here from the start is not the
    // launch that a record of this run waits for.
    for app in ports.apps.runningApps() { alive[app.pid] = Running(bundleID: app.bundleID, since: nil) }
    publish()
  }

  // MARK: Commands

  /// Changes an app's zoom.
  ///
  /// - Parameters:
  ///   - target: Which app.
  ///   - action: In, out, reset, or a step. A step is safe to repeat.
  /// - Returns: The new state of the app, or the failure with what it left changed.
  ///
  /// ```swift
  /// let reply = engine.apply(.frontmost, .zoomIn)
  /// ```
  public func apply(_ target: AppTarget, _ action: ZoomAction) -> Result<ZoomOutcome, MSFailure> {
    // The agent is quitting, and the windows are back: a zoom that was still
    // waiting behind the quit must not move one away again.
    guard !closed else { return .failure(MSFailure(.agentNotRunning, what: Strings.Failures.agentQuitting)) }
    let app: AppIdentity
    switch resolve(target) {
    case .success(let resolved): app = resolved
    case .failure(let failure): return .failure(failure)
    }
    // A zoom or reset by hand supersedes the automatic retry of the launch's
    // remembered zoom. The launch stays on record as served only for that
    // zoom: its windows' real sizes are still given back.
    if pendingRezoom[app.pid]?.served == false {
      pendingRezoom[app.pid]?.served = true
      publish()
    }
    let previous = apps[app.pid]?.appliedPercent ?? ZoomSteps.base

    let requested: Int
    switch action {
    case .reset:
      requested = ZoomSteps.base
    case .zoomIn:
      guard let next = ZoomSteps.next(above: previous) else {
        return .failure(MSFailure(.appWillNotShrink, what: Strings.Failures.atLargestStep(app), leftChanged: Strings.Failures.nothingChanged))
      }
      requested = next
    case .zoomOut:
      // Below 100 there is nothing: zooming out at 100 succeeds and changes nothing.
      requested = ZoomSteps.previous(below: previous) ?? ZoomSteps.base
    case .percent(let value):
      guard ZoomSteps.contains(value) else {
        return .failure(MSFailure(.notAZoomStep, what: Strings.Failures.notAStep(String(value))))
      }
      requested = value
    case .exactPercent(let value):
      // A percentage that is no step, asked for by the tool itself: how a
      // fitted maximum is put back when the window has grown into its step.
      // It is bounded like a step, but no step's name is asked of it.
      guard value > ZoomSteps.base, value <= ZoomSteps.maximum else {
        return .failure(MSFailure(.notAZoomStep, what: Strings.Failures.notAStep(String(value))))
      }
      requested = value
    }

    if requested == ZoomSteps.base {
      return reset(app, previous: previous)
    }
    // Only a named percentage is safe to repeat. "In" at a fitted maximum tries
    // the step again, because the window may have been made larger since.
    var repeatIsNoOp = true
    if case .zoomIn = action { repeatIsNoOp = false }
    // The user has asked for a percentage: what the app was owed is over,
    // also when this zoom fails. A window that it leaves away is the user's
    // to bring back, with the notice that names it.
    if owedRezooms.removeValue(forKey: app.pid) != nil { publish() }
    return zoom(app, to: requested, repeatIsNoOp: repeatIsNoOp)
  }

  /// Finds the app a target names.
  ///
  /// - Returns: The app, or MS2003 naming the closest running app.
  public func resolve(_ target: AppTarget) -> Result<AppIdentity, MSFailure> {
    switch target {
    case .frontmost:
      if let app = ports.apps.frontmostApp() { return .success(app) }
      return .failure(MSFailure(.noSuchApp, what: Strings.Failures.noFrontmostApp))
    case .pid(let pid):
      if let app = ports.apps.runningApps().first(where: { $0.pid == pid }) { return .success(app) }
      return .failure(MSFailure(.noSuchApp, what: Strings.Failures.noSuchApp("pid \(pid)")))
    case .bundleID(let id):
      return find(id)
    case .name(let name):
      return find(name)
    }
  }

  /// Puts every window back from the journal. Afterwards no app is zoomed.
  ///
  /// A restore for ``RestoreReason/quit`` is the engine's last act: from
  /// then on ``apply(_:_:)`` refuses and ``handle(_:)`` does nothing. The
  /// agent removes the displays a moment after this restore, and a window
  /// that an event moved onto one of them in between would go with it.
  ///
  /// - Parameter reason: Why. It decides the wording of the notice.
  /// - Returns: How many windows are back and which are not.
  @discardableResult
  public func restoreAll(reason: RestoreReason) -> RestoreReport {
    if reason == .quit {
      closed = true
      pendingRezoom = [:]
      owedRezooms = [:]
    }
    if reason == .displayChange || reason == .sessionChange {
      // Nothing is zoomed until the displays or the session have settled,
      // and then every remembered zoom is tried again (``reapplyRemembered()``).
      // Kept until then, a zoom that is owed would keep the periodic check
      // running while the screen is locked.
      owedRezooms = [:]
    }
    if reason == .userRequest {
      // The user asked for every window back. A remembered zoom whose settings
      // were not read yet must not arrive later and undo that choice.
      rememberedReapplicationPending = false
      // The user asked for every window back. A launched app whose first
      // window is still awaited is not zoomed when that window comes: that
      // would undo the restore a moment later. The sizes its windows are
      // owed are still given back.
      for (pid, relaunch) in pendingRezoom {
        if hasRecords(of: relaunch.app) { pendingRezoom[pid]?.served = true } else { pendingRezoom[pid] = nil }
      }
      // Nor is a zoom applied that was refused a moment ago.
      owedRezooms = [:]
    }
    let report = restore(bringForward: false) { _ in true }
    // Everything was asked back, so no app is zoomed any more: also not one
    // that had no window to bring back, whose next window would be zoomed.
    apps = [:]
    leftBehind = [:]
    covered = [:]
    heldReveals = [:]
    ports.presentation.uncover()
    publish()
    return report
  }

  /// Tries again to restore windows that could not be put back, after
  /// bringing each of their apps forward. A window stranded on another
  /// desktop becomes reachable once its app is in front.
  ///
  /// - Parameter includingActive: Also try entries that are not marked as
  ///   waiting: the ones that say "zoomed", and the ones whose window had
  ///   just disappeared. For restore-only mode, where no app is zoomed and
  ///   every entry is owed: an entry whose mark could not be written (a full
  ///   disk) would otherwise be skipped, and the retry would say that
  ///   nothing is left.
  @discardableResult
  public func retryUnresolved(includingActive: Bool = false) -> RestoreReport {
    // Every entry the restore takes is one whose window may be away (see
    // ``restore(bringForward:where:)``): with `includingActive`, all of them.
    let report = restore(bringForward: true) { entry in includingActive || entry.state == .unresolved }
    publish()
    return report
  }

  /// Applies the remembered zoom to every running app that has one.
  ///
  /// Called when the agent starts, and after displays or the session settled.
  /// A zoom that fails for a passing reason (``isPassing(_:)``) is tried
  /// again at every check for half a minute (``serveOwedRezooms()``), unless
  /// the app's windows still owe their real sizes. Dropped, it would be lost
  /// until the user zooms the app by hand.
  public func reapplyRemembered() -> [EngineNotice] {
    guard !paused, !closed else { return [] }
    // A record that somebody repaired since the start decides what the apps
    // below owe. Looked at only inside the first zoom, it would turn up after
    // the look that waits for an app whose windows are still opening.
    // If the damaged record is still in the way, stop here. Repairing it in
    // the middle of the pass would make the window-less/relaunch decisions
    // above with an empty journal and then spend records they never saw.
    guard damagedJournalIsAside() else { return [] }
    var notices: [EngineNotice] = []
    var owedChanged = false
    for app in ports.apps.runningApps() where apps[app.pid] == nil {
      // A refusal now starts the half minute again, and a success or nothing
      // to apply ends it. The displays can settle twice without a change
      // between, so this is not left to the change.
      if owedRezooms.removeValue(forKey: app.pid) != nil { owedChanged = true }
      let step = settings.step(for: app.bundleID)
      let recordsAtTheStart = hasRecords(of: app)
      guard step > ZoomSteps.base || recordsAtTheStart else { continue }
      // An app with records that shows no window yet may still be opening
      // its windows: the tool and the app can start at the same moment.
      // "Every window it has is there, so a record that matches none is
      // spent" does not hold for it. It is waited for like an app that was
      // launched just now, and its windows get their sizes back as they come.
      if recordsAtTheStart, pendingRezoom[app.pid] == nil, let listed = try? ports.windows.windows(of: app.pid), !listed.contains(where: \.isZoomable) {
        pendingRezoom[app.pid] = Relaunch(app: app, since: ports.clock.now, zoomsWhenTheWaitEnds: true)
        publish()
        continue
      }
      let correction = correctAfterRelaunch(app)
      // The app was already running when the tool started, so no launch event
      // will ever make its correction retried. Give it the same bounded watch
      // a launch gets: the zoom stays held while a size is owed, but the size
      // itself is not abandoned after one refusal.
      if case .done = correction {
        // Nothing is owed.
      } else if pendingRezoom[app.pid] == nil {
        pendingRezoom[app.pid] = Relaunch(app: app, since: ports.clock.now, zoomsWhenTheWaitEnds: true)
        publish()
      }
      guard step > ZoomSteps.base else { continue }
      switch zoom(app, to: step) {
      case .success(let outcome):
        notices.append(.rezoomed(outcome))
      case .failure(let failure) where Self.isPassing(failure):
        // Not for an app whose windows still owe something: its next zoom
        // gives it back first. Not for an app that was launched a moment ago
        // and not zoomed yet: its launch's wait tries it, and ends when it
        // would have ended.
        if owesWindows(app) { break }
        if let launch = pendingRezoom[app.pid], !launch.served, ports.clock.now.timeIntervalSince(launch.since) <= Self.rezoomPatience { break }
        owedRezooms[app.pid] = Owed(app: app, since: ports.clock.now, step: step, lookedAt: ports.clock.now)
        owedChanged = true
      case .failure:
        // A reason that a later check would meet again.
        break
      }
    }
    // The periodic check has to run while a zoom is owed.
    if owedChanged { publish() }
    return notices
  }

  /// Tries again the remembered zooms that were refused for a passing reason
  /// when the tool started, or when the displays or the session settled.
  /// Called at every periodic check.
  private func serveOwedRezooms() -> [EngineNotice] {
    // Nothing owed: no list of the running apps at every check of a zoom.
    guard !paused, !owedRezooms.isEmpty else { return [] }
    var notices: [EngineNotice] = []
    // A process that ended before its end was told, or whose number another
    // app got since, is not the app that was refused.
    var running: [Int32: String] = [:]
    for app in ports.apps.runningApps() { running[app.pid] = app.bundleID }
    for (pid, owed) in owedRezooms {
      // Read for each app: the try of the app before can take seconds.
      let now = ports.clock.now
      // Half a minute since the refusal. A clock that was set back ends it:
      // the interval would otherwise grow by the time it went back.
      let elapsed = now.timeIntervalSince(owed.since)
      let inTime = elapsed >= 0 && elapsed <= Self.rezoomPatience && now >= owed.lookedAt
      // Not an app that is zoomed by now (by hand, or by a launch's wait),
      // none for longer than a launch is waited for, and none whose
      // remembered percentage another one replaced: the user has decided
      // since, for this copy of the app or for another. Not an app whose
      // windows owe something since a try that failed (``owesWindows(_:)``).
      if apps[pid] == nil, inTime, settings.step(for: owed.app.bundleID) == owed.step, running[pid] == owed.app.bundleID,
        !owesWindows(owed.app)
      {
        // This check looked at it, also when it leaves the try to a launch's
        // wait below: a clock set back before this moment ends the half minute.
        owedRezooms[pid]?.lookedAt = now
        // A launch's wait for this process (the tool can see a process at its
        // start before its launch is told) tries the same zoom at the same
        // checks. It goes first, so that the two do not both move the windows
        // at one check; what is owed stays for when that wait ends.
        if let launch = pendingRezoom[pid], !launch.served, now.timeIntervalSince(launch.since) <= Self.rezoomPatience { continue }
        // Nor at a check where such a wait ended with a try of its own: the
        // windows went out and back once at this check.
        if triedByALaunch.contains(pid) { continue }
        // An app that does not answer, or shows no window to zoom, is looked
        // at again at the next check (``zoom(_:to:repeatIsNoOp:retrying:)``).
        switch zoom(owed.app, to: owed.step, retrying: true) {
        case .success(let outcome):
          notices.append(.rezoomed(outcome))
          // One zoom satisfies a launch's wait for the same process too: a
          // wait whose half minute ends at this check has nothing left to do.
          pendingRezoom[pid] = nil
        case .failure(let failure):
          // A try that left a window away says so, with the way to try again,
          // as a zoom by hand that fails does, and ends what is owed.
          if let report = failure.restore, !report.isComplete {
            notices.append(.failure(failure))
          } else if Self.isPassing(failure) {
            // The next check tries again.
            continue
          }
        }
      }
      owedRezooms[pid] = nil
      publish()
    }
    return notices
  }

  /// Whether an app's windows still owe something that its next zoom gives
  /// back first: the real sizes of an app that quit while zoomed (records),
  /// or the frame of a window that a reset or a restore could not put back.
  /// A retry of its zoom would do that by itself, against what the user did
  /// with the window meanwhile. A record that cannot be read may name the
  /// app's windows: until it is read, nobody knows what they owe. One that
  /// somebody repaired names them as zoomed, or as just disappeared, although
  /// the app is not zoomed: a try would take the size they have for the real
  /// one. A window that closed at a try of this run is not there any more.
  ///
  /// Asked when a remembered zoom is refused at the tool's start or after
  /// the displays or the session settled (``reapplyRemembered()``), and before
  /// each try of an owed zoom (``serveOwedRezooms()``).
  private func owesWindows(_ app: AppIdentity) -> Bool {
    journalUnread || damagedJournalPath != nil || hasRecords(of: app)
      || journal.entries.contains {
        $0.pid == app.pid && $0.state != .record
          && ($0.state == .unresolved || !$0.state.isKnown || ports.windows.exists(window: $0.windowNumber))
      }
  }

  /// Whether a remembered zoom that failed may succeed at a later check: the
  /// app was slow to answer, the picture did not come in time, or the keys
  /// and the pointer do not reach the tool at this moment (the event tap is
  /// created again after a pause, ``PointerPort/isRunning``).
  ///
  /// Asked wherever a remembered zoom is applied and can be tried again:
  /// at a launch (``servePendingRezooms()``), at the tool's start and after
  /// the displays or the session settled (``reapplyRemembered()``), and at
  /// the checks after these (``serveOwedRezooms()``).
  private static func isPassing(_ failure: MSFailure) -> Bool {
    [.appDidNotAnswer, .captureFailed, .grantRefusedForThisBuild].contains(failure.code)
  }

  // MARK: Events

  /// Reacts to something that happened outside the engine.
  ///
  /// - Returns: What the interface should show, if anything.
  public func handle(_ event: SystemEvent) -> [EngineNotice] {
    handle(event, at: ports.clock.now)
  }

  /// Handles one thing that happened, with the moment it happened.
  ///
  /// When an event is handled is not when it happened (issue #34): a busy
  /// queue handles a launch and an end back to back, and the times of the
  /// handling would make a copy that ran for a minute look launched a moment
  /// before the end. The moment travels with the event instead.
  ///
  /// - Parameter moment: When the event happened, in the clock's own time.
  public func handle(_ event: SystemEvent, at moment: Date) -> [EngineNotice] {
    // After the restore of a quit nothing is acted on any more.
    guard !closed else { return [] }
    switch event {
    case .tick:
      var notices = expireClosingEntries()
      notices += retryUnsavedJournal()
      // A volume that was away at the start can make the remembered zooms look
      // like defaults. Once they are read, apply them even when an unrelated
      // edit was the caller that first saw the volume return.
      if rememberedReapplicationPending, readUnreadSettingsAgain() {
        rememberedReapplicationPending = false
        publish()
        notices += reapplyRemembered()
      }
      if settingsUnsaved {
        saveSettings()
        // Written: the periodic check is no longer needed for this.
        if !settingsUnsaved { publish() }
      }
      // Before any window is taken in: a window that just came back with its
      // shrunken size must get its real size first.
      correctRelaunchedApps()
      for pid in Array(apps.keys) { notices += reconcile(pid: pid) }
      notices += servePendingRezooms()
      notices += serveOwedRezooms()
      // A level kept only because another app's window would not leave is
      // tried again here; nothing else would ever come back for it.
      if hasRetainedEmptyLevels {
        let levelCount = journal.levels.count
        removeEmptyLevels()
        if journal.levels.count != levelCount {
          saveJournal()
          publish()
        }
      }
      return notices

    case .windowsChanged(let pid), .appActivated(let pid):
      correctRelaunchedApps()
      return reconcile(pid: pid) + servePendingRezooms()

    case .desktopChanged:
      return apps.keys.flatMap { reconcile(pid: $0) }

    case .appLaunched(let app):
      alive[app.pid] = Running(bundleID: app.bundleID, since: moment)
      let remembered = settings.step(for: app.bundleID) > ZoomSteps.base
      let hasRecords = hasRecords(of: app)
      // The app has no window yet. Wait for one before touching it.
      // A run that cannot read the journal refuses every zoom and has no
      // records to correct: watching the app for half a minute only polls.
      if !journalUnread, remembered || hasRecords {
        pendingRezoom[app.pid] = Relaunch(app: app, since: moment)
        // The periodic check has to run while the app's windows are awaited.
        publish()
      }
      return []

    case .appTerminated(let pid):
      appDidTerminate(pid: pid, at: moment)
      return []

    case .displaysChanging, .sessionWillPause:
      if event == .displaysChanging { displaysChanging = true } else { sessionPaused = true }
      let reason: RestoreReason = event == .displaysChanging ? .displayChange : .sessionChange
      let report = restoreAll(reason: reason)
      return report.total > 0 ? [.restored(report, reason)] : []

    case .displaysSettled, .sessionResumed:
      if event == .displaysSettled { displaysChanging = false } else { sessionPaused = false }
      // Nothing is zoomed again while the other reason still holds.
      return reapplyRemembered()

    case .captureFailed(let key):
      guard let record = levels[key] else { return [] }
      let pids = Set(journal.entries.filter { $0.realDisplayID == key.realDisplayID && $0.percent == key.percent }.map(\.pid))
      let report = restore(bringForward: false) { pids.contains($0.pid) }
      // A step of one of these apps whose picture was held back for more
      // key presses has no picture to show any more. Its stills go, and
      // clicks where they were are no longer held back: the windows are
      // back under them.
      var hadStills = false
      for pid in pids {
        if heldReveals.removeValue(forKey: pid) != nil { hadStills = true }
        covered[pid] = nil
      }
      if hadStills { ports.presentation.uncover() }
      publish()
      // "The windows were restored" only when they were.
      let left = report.isComplete ? MSCode.captureFailed.defaultLeftChanged : Strings.Failures.partialRestore(report)
      var notices: [EngineNotice] = [
        .failure(
          MSFailure(
            .captureFailed, what: Strings.Failures.captureFailedOnLevel(percent: record.percent, detail: Strings.Failures.streamStopped),
            leftChanged: left, restore: report))
      ]
      if !report.isComplete { notices.append(.restored(report, .captureFailed)) }
      return notices
    }
  }

  // MARK: Settings

  /// The settings as loaded or last changed.
  public var currentSettings: Settings { settings }

  /// Changes the settings and saves them.
  ///
  /// - Parameter change: The edit to make.
  public func updateSettings(_ change: @escaping (inout Settings) -> Void) {
    // The settings in memory are the defaults then, not what the disk holds:
    // writing them would erase every remembered zoom. The edit waits for the
    // read that can hold it; applying it to the defaults as well would run a
    // change such as a toggle twice.
    guard readUnreadSettingsAgain() else {
      pendingSettingsEdits.append(.edit(change))
      settingsUnsaved = true
      publish()
      return
    }
    change(&settings)
    saveSettings()
    publish()
  }

  /// Reads the settings again when the start's read was taken while their folder was away.
  ///
  /// - Returns: Whether the settings in memory are safe to edit or write.
  private func readUnreadSettingsAgain() -> Bool {
    guard settingsUnread else { return true }
    let reachable = ports.journal.folderIsReachable
    let read = ports.settings.load()
    let held = reachable && ports.journal.folderIsReachable
    if held || read != Settings() {
      settings = read
      // Choices made while the file was away are older than every edit that
      // arrives after this read. Replay them before that newer edit is applied.
      for pending in pendingSettingsEdits {
        switch pending {
        case .rememberedStep(let bundleID, let name, let step):
          settings.update(bundleID, name: name) { $0.step = step }
        case .edit(let change):
          change(&settings)
        }
      }
      pendingSettingsEdits.removeAll()
      settingsUnread = false
      // The first successful read owes the remembered zooms one pass, whoever made it.
      rememberedReapplicationPending = true
    }
    return !settingsUnread
  }

  /// Writes the settings, and notes it when that fails.
  private func saveSettings() {
    // Nothing is written before the file was read: the defaults in memory are
    // not a safe replacement for it. The choices made meanwhile wait for the
    // read that can hold them.
    guard readUnreadSettingsAgain() else {
      settingsUnsaved = true
      return
    }
    if !pendingSettingsEdits.isEmpty {
      for pending in pendingSettingsEdits {
        switch pending {
        case .rememberedStep(let bundleID, let name, let step):
          settings.update(bundleID, name: name) { $0.step = step }
        case .edit(let change):
          change(&settings)
        }
      }
      pendingSettingsEdits.removeAll()
    }
    do {
      try ports.settings.save(settings)
      settingsUnsaved = false
    } catch {
      settingsUnsaved = true
    }
  }

  /// Whether a zoom would be refused right now because of a missing
  /// permission, or because macOS does not hand the keys and the pointer to
  /// the tool although Accessibility is granted (``PointerPort/isRunning``).
  public func permissionFailure() -> MSFailure? {
    if !ports.permissions.accessibilityGranted() {
      return MSFailure(.accessibilityNotGranted, what: Strings.Failures.accessibilityMissing)
    }
    if !ports.permissions.screenRecordingGranted() {
      return MSFailure(.screenRecordingNotGranted, what: Strings.Failures.screenRecordingMissing)
    }
    // Both are granted, and the keys and the pointer still do not reach the
    // tool. A window that was zoomed now could be seen and not clicked on,
    // and no key would bring it back.
    if !ports.pointer.isRunning {
      return MSFailure(.grantRefusedForThisBuild, what: Strings.Failures.inputNotFollowed, fix: Strings.Failures.inputNotFollowedFix)
    }
    return nil
  }

  /// Takes a virtual display's measured place as the level's truth.
  ///
  /// macOS can move a display to a place it remembers. The windows move with
  /// it, so their recorded frames move by the same amount. Updating the
  /// geometry keeps the picture, pointer mapping and journal truthful without
  /// restoring and zooming every window again.
  public func updateLevelGeometry(_ measurements: [LevelGeometryMeasurement]) {
    var changed = false
    for measurement in measurements {
      guard var record = levels[measurement.key], record.virtualDisplayID == measurement.virtualDisplayID else { continue }
      let old = record.geometry
      // Only a move is accepted here. A different size is a display change,
      // for which the restore-and-reapply path remains the safe answer.
      guard old.virtualBounds.size == measurement.virtualBounds.size, old.virtualUsable.size == measurement.virtualUsable.size else { continue }
      let updated = LevelGeometry(
        percent: old.percent, realBounds: old.realBounds, realUsable: old.realUsable,
        virtualBounds: measurement.virtualBounds, virtualUsable: measurement.virtualUsable)
      guard updated != old else { continue }
      let delta = CGPoint(x: updated.virtualBounds.minX - old.virtualBounds.minX, y: updated.virtualBounds.minY - old.virtualBounds.minY)
      record.geometry = updated
      levels[measurement.key] = record
      if let index = journal.levels.firstIndex(where: { $0.key == measurement.key && $0.virtualDisplayID == measurement.virtualDisplayID }) {
        journal.levels[index].geometry = updated
      }
      for index in journal.entries.indices
      where journal.entries[index].realDisplayID == measurement.key.realDisplayID && journal.entries[index].percent == measurement.key.percent {
        guard var frame = journal.entries[index].zoomedFrame else { continue }
        frame.origin.x += delta.x
        frame.origin.y += delta.y
        journal.entries[index].zoomedFrame = frame
      }
      // In-flight move answers use the same global virtual coordinates. A
      // frame whose centre was on the moved display moves with it; frames on
      // the real display and on every other level stay as they are.
      for (window, frame) in framesTaken where old.virtualBounds.contains(RestorePlanner.center(of: frame)) {
        framesTaken[window] = frame.offsetBy(dx: delta.x, dy: delta.y)
      }
      for (window, frame) in framesAsked where old.virtualBounds.contains(RestorePlanner.center(of: frame)) {
        framesAsked[window] = frame.offsetBy(dx: delta.x, dy: delta.y)
      }
      changed = true
    }
    guard changed else { return }
    saveJournal()
    publish()
  }

  /// The journal as it stands, for `status` and for restore-only mode.
  public var currentJournal: Journal { journal }

  /// Writes the journal now, when a write is still owed.
  ///
  /// A write that fails is tried again at the periodic check. Restore-only
  /// mode has no such check and ends right after its restore: a journal on
  /// disk that still names a window that is back would have the next start
  /// move that window once more.
  ///
  /// - Returns: Whether the file holds what the engine knows.
  public func writeJournalNow() -> Bool {
    if journalUnsaved { saveJournal() }
    return !journalUnsaved && !journalUnread
  }

  /// Writes the journal now, when a write is still owed, and tries again
  /// when the write fails.
  ///
  /// For a process that ends right after a restore: the agent at its quit,
  /// and restore-only mode. Neither has a periodic check to come, and a
  /// file that still names a window that is back has the next start move
  /// that window once more, from wherever the user has put it since. A disk
  /// that is full for a moment is waited out; the caller tells of one that
  /// stays full.
  ///
  /// - Parameters:
  ///   - tries: How often the write is tried; at least once.
  ///   - pause: Called between two tries, to wait.
  /// - Returns: Whether the file holds what the engine knows. Also `true`
  ///   when no write went through and none was needed: the file says the
  ///   same already (``saveJournal()`` looks after a write that failed).
  public func writeJournalNow(tries: Int, pause: () -> Void) -> Bool {
    let tries = max(1, tries)
    for attempt in 1...tries {
      if writeJournalNow() { return true }
      if attempt < tries { pause() }
    }
    return false
  }

  /// Writes the journal and restores any recovery evidence the write imports.
  ///
  /// A pinned write can adopt a replacement folder only when it commits. In a
  /// process that ends right after the restore there is no later periodic check:
  /// entries that appear in that write have to be served before its report and
  /// before the tool's displays are released.
  ///
  /// - Returns: Whether the journal reached a stable written state. The report
  ///   is present when at least one imported-evidence restore pass ran; its
  ///   `restored` count covers only those passes, while `missing` is the final
  ///   state rather than a sum of intermediate attempts.
  public func writeJournalNowRestoringImportedEntries(tries: Int, pause: () -> Void) -> (written: Bool, report: RestoreReport?) {
    var restored = 0
    var missing: [RestoreReport.Missing] = []
    var restoreRan = false
    // Live interference could keep changing the evidence. Bound the settlement;
    // an unbounded loop would keep a process that is supposed to exit alive.
    for _ in 0..<10 {
      let before = journal
      guard writeJournalNow(tries: tries, pause: pause) else {
        let report = restoreRan ? RestoreReport(restored: restored, missing: missing) : nil
        return (false, report)
      }
      guard journal != before else {
        let report = restoreRan ? RestoreReport(restored: restored, missing: missing) : nil
        return (true, report)
      }
      let imported = restore(bringForward: true, where: { _ in true }, alreadyRestored: restoredInRecovery)
      restored += imported.restored
      missing = imported.missing
      restoreRan = true
    }
    let report = restoreRan ? RestoreReport(restored: restored, missing: missing) : nil
    return (false, report)
  }

  /// Whether a quit lets go of the displays, once its restore and the last
  /// write of its record are done.
  ///
  /// They go when every window on record is back and the file says so. With
  /// a window still away they stay: a display that goes takes the windows on
  /// it along. With a record that could not be written they stay too, and
  /// the keeper starts restore-only mode, which tries the write once more.
  ///
  /// A record whose folder is gone, with its volume, is the exception. The
  /// lock that restore-only mode takes lies in that folder, so the run could
  /// not even start. The keeper's socket lies there as well, unless its path
  /// is too long for one: a keeper that kept its displays could not be
  /// reached any more, also once the volume is back, and no zoom could start
  /// beside them until the user logs out. The windows are back, so nothing
  /// is lost with the displays. The record stays owed, and the next start
  /// puts the windows it names back once more. Not beside a record that
  /// cannot be read: nobody knows which windows it names, and the displays
  /// stay for them, as they do while its folder is there.
  ///
  /// Asked by the agent's quit, which says in its answer what became of both.
  ///
  /// - Parameters:
  ///   - report: What the quit's restore did.
  ///   - recordWritten: Whether the file holds what the engine knows
  ///     (``writeJournalNow(tries:pause:)``).
  public func displaysGoAtQuit(after report: RestoreReport, recordWritten: Bool) -> Bool {
    guard report.isComplete, journal.outstanding.isEmpty else { return false }
    return recordWritten || (damagedJournalPath == nil && !journalUnread && !ports.journal.folderIsReachable)
  }

  /// Whether the journal file says what the engine knows although the last
  /// write failed, because nothing had changed since the write before.
  ///
  /// A restore writes the journal in any case. With no window away and a
  /// disk that takes no write, that is a failed write of an empty journal
  /// over an empty journal, and no reason to tell anybody of a record that
  /// names windows that are back.
  ///
  /// Asked by ``saveJournal()`` after a write that failed: then no write is
  /// owed, and neither the quit, nor a restore's answer, nor the periodic
  /// check has anything to say about the record.
  ///
  /// A file that is not there reads as an empty journal. That is no answer
  /// when the state folder went away with its volume: the record there may
  /// still name windows that are back, and comes back with the volume. Then
  /// the word on the file is what this engine read or wrote there last. The
  /// write stays owed until the folder is there again, unless it would
  /// change nothing.
  private func journalFileIsCurrent() -> Bool {
    guard damagedJournalPath == nil else { return false }
    // Asked before and after the read: a volume that goes away, or comes
    // back, in between must not pass for a record that names nothing.
    let reachable = ports.journal.folderIsReachable
    let read = try? ports.journal.load()
    let held = reachable && ports.journal.folderIsReachable
    // What a read that the folder held through found is the word on the file
    // from now on, also when it is not what the engine knows. One that could
    // not read the file leaves no word: an older one no longer says what the
    // file holds.
    // A nonempty journal could only have come from the real file: later
    // ejection cannot make that successful read ambiguous. An empty one can,
    // because a missing file reads the same way.
    let decodedNonempty = read != nil && read != Journal()
    if held || decodedNonempty { journalOnFile = read }
    guard var onDisk = held || decodedNonempty ? read : journalOnFile else { return false }
    var known = journal
    guard onDisk.entries.count == known.entries.count else { return false }
    for index in known.entries.indices {
      // Titles are kept in memory only (``JournalEntry/title``).
      known.entries[index].title = ""
      onDisk.entries[index].title = ""
      // The file keeps a moment to the second, and reads it back without
      // its fraction: the same moment, up to a second earlier.
      if abs(onDisk.entries[index].stateSince.timeIntervalSince(known.entries[index].stateSince)) < 1 {
        onDisk.entries[index].stateSince = known.entries[index].stateSince
      }
    }
    return onDisk.entries == known.entries && onDisk.levels == known.levels
  }

  // MARK: Zoom

  /// Applies a step above 100 to an app: the eleven steps of the plan.
  ///
  /// - Parameters:
  ///   - app: The app to zoom.
  ///   - requested: The step that was asked for.
  ///   - repeatIsNoOp: Whether asking for the step the app already has changes nothing.
  ///   - retrying: Whether this tries again a remembered zoom that was refused
  ///     (``serveOwedRezooms()``). Such a zoom is for windows that are there,
  ///     of the app that was refused: it holds nothing for a window that comes
  ///     later, and does not zoom a process whose number another app got.
  private func zoom(
    _ app: AppIdentity, to requested: Int, repeatIsNoOp: Bool = true, retrying: Bool = false,
    restartingAfterMeasurementChange: Bool = false
  ) -> Result<ZoomOutcome, MSFailure> {
    let previous = apps[app.pid]?.appliedPercent ?? ZoomSteps.base
    if let failure = permissionFailure() { return .failure(failure) }
    // A zoom needs a record, and the place of the record is taken: by one that
    // the start could not reach, or by a damaged one.
    guard !journalUnread else {
      return .failure(
        MSFailure(
          .unexpected, what: Strings.Failures.recordOutOfReach, leftChanged: Strings.Failures.noWindowMoved,
          fix: Strings.Failures.recordOutOfReachFix))
    }
    if let path = damagedJournalPath, !damagedJournalIsAside() {
      return .failure(
        MSFailure(
          .unexpected, what: Strings.Failures.journalInTheWay(path), leftChanged: Strings.Failures.noWindowMoved,
          fix: Strings.Failures.journalInTheWayFix(path)))
    }
    // While the displays or the session change, the sizes a level would be
    // built from are on their way out. A reset is still allowed: it only moves back.
    guard !paused else { return .failure(MSFailure(.displaysChanging, what: Strings.Failures.displaysChanging(app))) }

    // The measurement basis is fixed before evidence is reconciled. Evidence
    // that appears even during that reconciliation invalidates the first try;
    // the restart then measures with the evidence already imported.
    let measurementVersion: JournalMeasurementVersion
    do {
      measurementVersion = try ports.journal.measurementVersion()
    } catch {
      return .failure(
        MSFailure(.unexpected, what: Strings.Failures.unexpected("the journal could not be read: \(error)"), leftChanged: Strings.Failures.noWindowMoved))
    }

    // Recovery evidence in a replacement state folder has to join this run
    // before sizes are corrected or measured. Waiting for the write-ahead
    // would make the window's current, possibly shrunken frame the conflicting
    // record that wins.
    do {
      try reconcileReplacementEvidence()
    } catch {
      return .failure(
        MSFailure(.unexpected, what: Strings.Failures.unexpected("the journal could not be read: \(error)"), leftChanged: Strings.Failures.noWindowMoved))
    }
    // An app that quit while it was zoomed and is running again has its
    // windows at the shrunken sizes it saved. They get their real sizes
    // before anything is measured: zoomed from a shrunken size, a window
    // would keep that size for good. The remembered zoom does this at a
    // launch; a zoom the user asks for must not skip it.
    if apps[app.pid] == nil {
      switch correctAfterRelaunch(app) {
      case .done:
        break
      case .sizeOwed:
        // A window is there with its shrunken size and did not take the real
        // one. Zoomed now, that size would go on record as the real one.
        return .failure(MSFailure(.sizeStillOwed, what: Strings.Failures.sizeStillOwed(app, percent: requested)))
      case .noAnswer(let error):
        // Nobody could look: the listing below may answer, and would then
        // measure a window that was never looked at.
        return .failure(windowFailure(error, app: app, percent: requested, leftChanged: nil))
      }
    }
    // A window of this app that a reset or a restore could not put back is
    // still owed its real frame. Zoomed now, the frame it has would go on
    // record as the real one. It is put back first, and while it cannot be,
    // the app is not zoomed.
    // The same holds for an entry in a state a later version wrote: nobody
    // here knows what it stands for, only where its window belongs.
    let isOwed: (JournalEntry) -> Bool = { $0.pid == app.pid && ($0.state == .unresolved || !$0.state.isKnown) }
    if journal.entries.contains(where: isOwed) {
      let owed = restore(bringForward: false, where: isOwed)
      publish()
      guard owed.isComplete else {
        return .failure(MSFailure(.partialRestore, what: Strings.Failures.partialRestore(owed), restore: owed))
      }
    }

    // 3. The app's windows on this desktop.
    let all: [WindowInfo]
    do {
      all = try ports.windows.windows(of: app.pid)
    } catch {
      return .failure(windowFailure(error, app: app, percent: requested, leftChanged: nil))
    }
    // A retry zooms the app that was refused, and no other. Its process can
    // end, and its number go to another app, between two checks or while it
    // is listed: asked after the listing, the windows listed are the app's.
    if retrying, !ports.apps.runningApps().contains(where: { $0.pid == app.pid && $0.bundleID == app.bundleID }) {
      return .failure(MSFailure(.noSuchApp, what: Strings.Failures.noSuchApp("pid \(app.pid)")))
    }
    // A window whose frame is not a finite number is left alone, like one without a number.
    let standard = all.filter { $0.id != 0 && $0.isStandard && !$0.isMinimized && $0.frame.isFinite }
    let zoomable = standard.filter { !$0.isFullScreen }
    if zoomable.isEmpty && !standard.isEmpty {
      return .failure(MSFailure(.windowInFullScreen, what: Strings.Failures.fullScreen(app)))
    }

    let displays = ports.displays.realDisplays()
    if zoomable.isEmpty || displays.isEmpty {
      // A retry holds nothing for a window that comes later: to it, an app
      // that shows no window to zoom has not answered yet. The next check
      // looks again, within the half minute.
      if retrying { return .failure(MSFailure(.appDidNotAnswer, what: Strings.Failures.didNotAnswer(app, percent: requested))) }
      // Nothing to move. The step is remembered and applies to the next window.
      // An app that has this step already keeps the percentage its windows
      // were fitted to (148% for 150%): they are on another desktop, not
      // gone, and their entries say that percentage. With the step's own
      // number here, the next check would take them for windows at an older
      // percentage and move them again.
      let applied = apps[app.pid].flatMap { $0.requestedStep == requested ? $0.appliedPercent : nil } ?? requested
      apps[app.pid] = AppState(app: app, requestedStep: requested, appliedPercent: applied)
      remember(app, step: requested)
      publish()
      return .success(outcome(app, requested: requested, applied: applied, previous: previous))
    }

    // A percentage repeated: nothing moves, later windows are taken in.
    if repeatIsNoOp, let state = apps[app.pid], state.requestedStep == requested {
      _ = reconcile(pid: app.pid)
      let applied = apps[app.pid]?.appliedPercent ?? state.appliedPercent
      return .success(outcome(app, requested: requested, applied: applied, previous: previous))
    }

    var members = zoomable.map { window -> Member in
      let place = locate(window, displays: displays)
      return Member(info: window, onScreen: place.onScreen, display: place.display, pre: place.pre)
    }

    // A real display carries one level per free corner, and one corner stays
    // spare for the moment a step needs two displays. A further percentage is
    // refused before anything moves.
    if let failure = capacityFailure(for: members, app: app, percent: requested) { return .failure(failure) }

    // 5. Journal first: the real frame of each new window, and every window's
    // placement before this step.
    let created: Set<WindowID>
    do {
      created = try writeAhead(members, app: app, measurementVersion: measurementVersion)
    } catch {
      if let error = error as? JournalError, error == .changedWhileMeasuring, !restartingAfterMeasurementChange {
        return zoom(
          app, to: requested, repeatIsNoOp: repeatIsNoOp, retrying: retrying,
          restartingAfterMeasurementChange: true)
      }
      return .failure(
        MSFailure(.unexpected, what: Strings.Failures.unexpected("the journal could not be written: \(error)"), leftChanged: Strings.Failures.noWindowMoved))
    }

    // 7 to 9. Place at the requested percentage; once more at the fitted one.
    // The stills are taken inside the placement, after the level's capture has
    // started and before any window moves.
    var percent = requested
    var actual: [WindowID: CGRect] = [:]
    var attempt = 0
    touched = []
    framesTaken = [:]
    framesAsked = [:]
    moveAttempts = [:]
    createdInStep = created
    movesCheckExistence = retrying
    // A window that refused to shrink before will probably refuse again: the
    // first pass can start at the percentage that fits it, and save the
    // display of a pass that fails. This is a hint only; the frames read
    // back below decide, also about the hint itself.
    var hint = hintedFit(members, percent: requested, above: previous)
    if let hint { percent = hint.percent }
    placing: while true {
      attempt += 1
      // The hint this pass tries, if it is the pass that tries one.
      let tried = hint
      hint = nil
      switch place(&members, app: app, percent: percent, coveringAt: requested, asking: tried?.limits ?? [:], retrying: retrying) {
      case .placed(let frames):
        // A window that set the hint's percentage and closed after its own
        // placement limits nothing any more, whatever it answered before.
        for window in tried?.limits.keys.sorted() ?? [] where !ports.windows.exists(window: window) { probed[window] = nil }
        if let tried, !tried.holds(in: probed) {
          // The windows did not confirm the hint: more may fit than it said.
          // The step starts over at the percentage that was asked for, as
          // without a hint. Back to where they were first, so that the
          // display of this pass can go before the next one is made.
          if moveBack(members, app: app) > 0 {
            let failure = MSFailure(.unexpected, what: Strings.Failures.unexpected("windows could not be moved back after a size hint that no longer held"))
            return .failure(finishFailedStep(members, app: app, failure: failure, percent: percent, retrying: retrying))
          }
          removeEmptyLevels()
          percent = requested
          attempt = 0
          continue placing
        }
        actual = frames
        break placing
      case .failed(let failure):
        return .failure(finishFailedStep(members, app: app, failure: failure, percent: percent, retrying: retrying))
      case .tooLarge(let fitted, let minimum, let needed, let onScreen):
        // The fitted percentage is worth a second pass only when it is a gain,
        // and never below the first step: a 103% zoom is blur without benefit.
        if attempt == 1 && fitted > previous && fitted >= ZoomSteps.all[1] {
          // Back to where they were first, so that the display of the failed
          // attempt can go before the fitted one is made: one step never needs
          // more than two displays.
          if moveBack(members, app: app) > 0 {
            let failure = MSFailure(.unexpected, what: Strings.Failures.unexpected("windows could not be moved back after a refused size"))
            return .failure(finishFailedStep(members, app: app, failure: failure, percent: percent, retrying: retrying))
          }
          removeEmptyLevels()
          percent = fitted
          continue placing
        }
        let what =
          previous > ZoomSteps.base
          ? Strings.Failures.alreadyLargest(app, requested: requested, current: previous)
          : Strings.Failures.willNotShrink(app, percent: requested, minimum: minimum, needed: needed)
        let smaller = ZoomSteps.all.last { $0 <= fitted && $0 > ZoomSteps.base }
        // An app at its largest zoom has nothing to do: a step below the one
        // it has would be a step back. An app that is not zoomed is told the
        // largest step that fits, when one does.
        let fix =
          previous > ZoomSteps.base
          ? Strings.Failures.stayAtLargest(previous) : smaller.map { Strings.Failures.useSmallerStep(app.bundleID, step: $0) }
        let failure = MSFailure(
          .appWillNotShrink, what: what, leftChanged: Strings.Failures.backAtSize(onScreen), fix: fix, context: context(for: displays))
        return .failure(finishFailedStep(members, app: app, failure: failure, percent: percent, retrying: retrying))
      }
    }

    // A window can close in the middle of a step. With none left there is nothing to commit.
    // A retry asks the window server as well: a window that took its move
    // can close before the commit, and the zoom would be held for it.
    if members.isEmpty || (retrying && !members.contains(where: { ports.windows.exists(window: $0.info.id) })) {
      if retrying {
        // Gone, as the window server says: nothing to put back, and no app
        // to ask. Asked anyway, a moment without an answer would leave each
        // on record as away, and keep a display and the checks for it. One
        // that took its move (``framesTaken``) is on record as a zoomed window
        // that disappeared, as ``reconcile(pid:)`` marks one: an app that ends
        // within the grace leaves its real size for its next launch
        // (``appDidTerminate(pid:seen:)``), and for an app that lives on the
        // check after the grace drops it (``expireClosingEntries()``). Its
        // display goes with it, as for any closed window. One whose answer
        // showed it where it was before the step, as one that sat on the
        // level's display already, moved nowhere and keeps nothing, as in a
        // failed step.
        let now = ports.clock.now
        for member in members {
          guard let index = entryIndex(pid: app.pid, window: member.info.id) else { continue }
          if let frame = framesTaken[member.info.id] {
            commit(member, at: index, frame: frame, percent: percent, state: .closing, now: now)
          } else {
            journal.entries.remove(at: index)
          }
        }
        members = []
      }
      rollback(members, app: app)
      // Nor for a retry (see above): the windows it saw closed meanwhile.
      if retrying { return .failure(MSFailure(.appDidNotAnswer, what: Strings.Failures.didNotAnswer(app, percent: requested))) }
      apps[app.pid] = AppState(app: app, requestedStep: requested, appliedPercent: requested)
      remember(app, step: requested)
      publish()
      return .success(outcome(app, requested: requested, applied: requested, previous: previous))
    }

    // 10. Commit.
    let now = ports.clock.now
    for member in members {
      guard let index = entryIndex(pid: app.pid, window: member.info.id), let frame = actual[member.info.id] else { continue }
      commit(member, at: index, frame: frame, percent: percent, state: .active, now: now)
    }
    apps[app.pid] = AppState(app: app, requestedStep: requested, appliedPercent: percent)
    remember(app, step: requested)
    saveJournal()
    publish()

    // 11. Reveal: the stills are replaced once a live frame is on screen.
    let keys = Set(members.map { LevelKey(realDisplayID: $0.display.id, percent: percent) })
    let pending = HeldReveal(app: app, keys: keys, windows: members.map(\.info.id))
    if shouldHoldReveal?(app.pid) == true {
      // More key presses are waiting for this app: the in-between picture is
      // never shown. The stills stay until the last step reveals.
      heldReveals[app.pid] = pending
      publish()
      return .success(outcome(app, requested: requested, applied: percent, previous: previous))
    }
    if let failure = reveal(pending) { return .failure(failure) }
    return .success(outcome(app, requested: requested, applied: percent, previous: previous))
  }

  /// Where a step means to show a window, as closely as it can be known
  /// before the level exists. This is only the still's first animation: the
  /// frame read back from the window decides where the live picture ends it.
  private func previewTarget(of member: Member, percent: Int) -> CGRect {
    let ratio = CGFloat(percent) / CGFloat(max(member.pre.percent, ZoomSteps.base))
    let usable = member.display.usable
    return CGRect(
      x: usable.minX + (member.onScreen.minX - usable.minX) * ratio,
      y: usable.minY + (member.onScreen.minY - usable.minY) * ratio,
      width: member.onScreen.width * ratio,
      height: member.onScreen.height * ratio)
  }

  /// Writes into a window's journal entry what a finished step gave it: the
  /// percentage, the frame it took on its level, and its frame on the real
  /// display, which is what it resets to.
  ///
  /// Called by ``zoom(_:to:repeatIsNoOp:retrying:)`` for every window of a
  /// step that is committed (`.active`), and for the windows of a retry that
  /// took their move and were gone by the commit (`.closing`).
  ///
  /// - Parameters:
  ///   - member: The window as the step found it.
  ///   - index: Its entry in the journal.
  ///   - frame: The frame it took on its level.
  ///   - percent: The percentage of that level.
  ///   - state: What the entry says from now on.
  ///   - now: The moment of the commit.
  private func commit(
    _ member: Member, at index: Int, frame: CGRect, percent: Int, state: EntryState, now: Date,
    zoomedFrameUncertaintyLimit: CGSize? = nil
  ) {
    journal.entries[index].percent = percent
    journal.entries[index].zoomedFrame = frame
    journal.entries[index].zoomedFrameUncertaintyLimit = zoomedFrameUncertaintyLimit
    journal.entries[index].preStep = nil
    journal.entries[index].state = state
    journal.entries[index].stateSince = now
    // The on-screen frame at this step is what an unmoved window resets to.
    journal.entries[index].realFrame = member.onScreen
    journal.entries[index].realDisplayID = member.display.id
    journal.entries[index].realDisplayUUID = member.display.uuid
    journal.entries[index].realDisplayBounds = member.display.bounds
    journal.entries[index].relativeFrame = relative(member.onScreen, to: member.display)
  }

  /// Replaces the stills of a finished step with the live picture.
  ///
  /// - Returns: MS3002 when no live frame arrived; the app is then restored.
  private func reveal(_ held: HeldReveal) -> MSFailure? {
    heldReveals[held.app.pid] = nil
    for key in held.keys {
      guard let level = snapshot.level(for: key) else { continue }
      let windows = held.windows.filter { level.windows.contains($0) }
      do {
        try ports.presentation.present(level: level, revealing: windows)
      } catch {
        // No live picture: a zoomed window nobody can see is worse than no zoom.
        covered[held.app.pid] = nil
        let report = restore(bringForward: false) { $0.pid == held.app.pid }
        ports.presentation.uncover()
        publish()
        let left = report.isComplete ? MSCode.captureFailed.defaultLeftChanged : Strings.Failures.partialRestore(report)
        return MSFailure(
          .captureFailed, what: Strings.Failures.captureFailed(held.app, detail: describe(error)), leftChanged: left, restore: report)
      }
    }
    covered[held.app.pid] = nil
    dismissVacatedLevelPictures()
    publish()
    return nil
  }

  /// Takes the live picture and pointer mapping of a vacated level away.
  /// Unlike the evacuation scan, both are part of what the user can see or
  /// touch, so they stay on the step that revealed the next picture.
  private func dismissVacatedLevelPictures() {
    for key in levels.keys where !levelIsInUse(key) {
      ports.pointer.leave(level: key)
      ports.presentation.dismiss(level: key)
    }
  }

  /// Removes the records and display ownership of levels whose last window
  /// went away. This is deliberately outside a zoom's reply path: the live
  /// picture is already on screen, while the window-server scan that proves
  /// an empty display really is empty can take a moment. The runtime calls it
  /// on the engine queue after that reply.
  public func removeVacatedLevels() {
    _ = removeEmptyLevels()
    publish()
  }

  /// Shows the live picture of a step whose reveal was held back because
  /// more key presses were waiting, once those presses turned out to change
  /// nothing.
  ///
  /// - Returns: MS3002 when no live frame arrived; `nil` otherwise.
  public func completeHeldReveal(pid: Int32) -> MSFailure? {
    guard let held = heldReveals[pid] else { return nil }
    return reveal(held)
  }

  /// Whether a step of this app still shows its stills.
  public func hasHeldReveal(pid: Int32) -> Bool {
    heldReveals[pid] != nil
  }

  /// What a restore has to answer with while a damaged journal is still in
  /// the way, or `nil` when none is.
  ///
  /// A restore brings back the windows the journal names. With a journal
  /// that could not be read and could not be moved aside, it knows of none:
  /// its report says "0 of 0", which reads as "every window is back". Nobody
  /// can say that then. Asked by the agent after a restore the user asked
  /// for; the file is read once more first, because somebody may have
  /// repaired or removed it.
  public func unreadableRecordFailure() -> MSFailure? {
    if journalUnread { return Self.recordOutOfReach }
    guard let path = damagedJournalPath, !damagedJournalIsAside() else { return nil }
    return MSFailure(
      .partialRestore, what: Strings.Failures.journalUnreadableInPlace(path), leftChanged: Strings.Failures.recordUnreadableLeft,
      fix: Strings.Failures.journalInTheWayRestoreFix(path))
  }

  /// What is told of a record that the start could not reach (``journalUnread``):
  /// at the start, and by every restore and quit of this run. Nobody knows
  /// which windows it names.
  private static let recordOutOfReach = MSFailure(
    .partialRestore, what: Strings.Failures.recordOutOfReach, leftChanged: Strings.Failures.recordUnreadableLeft,
    fix: Strings.Failures.recordOutOfReachFix)

  /// Places every member on the level for `percent` and judges the frames
  /// they took. A window that closed in the meantime is dropped from `members`.
  ///
  /// - Parameters:
  ///   - coverPercent: The step the still first moves towards. The frame read
  ///     back from the window decides where the live picture ends it.
  ///   - limits: For a pass that tries a hint: the windows whose remembered
  ///     sizes set its percentage (``HintedFit/limits``). Each is first asked
  ///     for less than that size, and what it takes is noted in ``probed``;
  ///     then it gets the size the level asks for.
  private func place(
    _ members: inout [Member], app: AppIdentity, percent: Int, coveringAt coverPercent: Int,
    asking limits: [WindowID: CGSize] = [:], retrying: Bool = false
  ) -> Placing {
    probed = [:]
    // 7. Make sure each display's level exists.
    var records: [UInt32: LevelRecord] = [:]
    var madeLevels: [LevelRecord] = []
    var madeLevel = false
    for display in members.map(\.display) where records[display.id] == nil {
      let key = LevelKey(realDisplayID: display.id, percent: percent)
      if let existing = levels[key], allocatedLevels.contains(key) {
        records[display.id] = existing
        continue
      }
      do {
        let made = try ports.displays.createLevel(on: display, percent: percent)
        let record = LevelRecord(realDisplayID: display.id, percent: percent, virtualDisplayID: made.virtualDisplayID, geometry: made.geometry)
        levels[key] = record
        if let index = journal.levels.firstIndex(where: { $0.key == key }) {
          journal.levels[index] = record
        } else {
          journal.levels.append(record)
        }
        allocatedLevels.insert(key)
        records[display.id] = record
        madeLevels.append(record)
        madeLevel = true
      } catch DisplayPortError.noFreeCorner {
        return .failed(tooManyLevels(app, percent: percent, display: display))
      } catch DisplayPortError.blocked(let detail, let fix) {
        // Something the user can end stands in the way: the failure names
        // that way out, not the report of a broken macOS.
        return .failed(
          MSFailure(
            .virtualDisplayUnavailable, what: Strings.Failures.displayUnavailable(app, percent: percent, detail: detail),
            leftChanged: Strings.Failures.noWindowMoved, fix: fix))
      } catch {
        return .failed(MSFailure(.virtualDisplayUnavailable, what: Strings.Failures.displayUnavailable(app, percent: percent, detail: describe(error))))
      }
    }
    // The level is on record before a window moves onto it. A write that
    // fails ends the step here: a window that moved and whose app then hung
    // would sit on a display the restore after a crash knows nothing about.
    if madeLevel {
      do {
        try write(journal)
      } catch {
        return .failed(
          MSFailure(
            .unexpected, what: Strings.Failures.unexpected("the journal could not be written: \(error)"),
            leftChanged: Strings.Failures.noWindowMoved))
      }
      // Capture startup overlaps the stills that follow. The write-ahead
      // entries already name this step's windows, so the filter is the one
      // the presentation will use.
      for record in madeLevels {
        let members = journal.entries.filter {
          $0.state != .record && $0.state != .closing && $0.realDisplayID == record.realDisplayID && $0.percent == record.percent
        }
        ports.presentation.prepare(
          level: LevelSnapshot(
            key: record.key, virtualDisplayID: record.virtualDisplayID, geometry: record.geometry,
            pids: Set(members.map(\.pid)), windows: members.map(\.windowNumber).sorted()))
      }
    }

    // 6. No window moves before its still is on screen. The capture started
    // above overlaps the screenshots, instead of starting after them.
    do {
      try ports.presentation.cover(
        members.map { member in
          CoverRequest(window: member.info.id, onScreenFrame: member.onScreen, targetFrame: previewTarget(of: member, percent: coverPercent))
        })
    } catch {
      return .failed(
        MSFailure(.captureFailed, what: Strings.Failures.captureFailed(app, detail: describe(error)), leftChanged: Strings.Failures.noWindowMoved))
    }
    covered[app.pid] = members.map(\.onScreen)
    publish()

    // 8. Place every window and read it back.
    var actual: [WindowID: CGRect] = [:]
    var gone: Set<WindowID> = []
    for member in members {
      guard let record = records[member.display.id] else { continue }
      let target = record.geometry.toVirtual(member.onScreen)
      // Counted as moved before the call: a window can take its new place and
      // then stop answering, and the rollback must not skip it.
      touched.insert(member.info.id)
      do {
        if let limit = limits[member.info.id] {
          // The pass relies on this window's remembered size, so the window
          // is asked whether it still holds: for less than that size, and
          // never for more than the level would. A window that fills its
          // display is asked by the level for exactly the size that fits,
          // and would take it either way.
          var less = target
          if limit.width > 0 { less.size.width = max(1, min(target.width, limit.width - Self.hintProbe)) }
          if limit.height > 0 { less.size.height = max(1, min(target.height, limit.height - Self.hintProbe)) }
          let answer = try moveInStep(less, of: member, pid: app.pid)
          probed[member.info.id] = answer
          learn(about: member.info.id, asked: less, took: answer)
          // Asked for the level's size already: that was the placement.
          if less == target {
            actual[member.info.id] = answer
            continue
          }
        }
        let taken = try moveInStep(target, of: member, pid: app.pid)
        actual[member.info.id] = taken
        learn(about: member.info.id, asked: target, took: taken)
      } catch WindowPortError.windowGone where !ports.windows.exists(window: member.info.id) {
        gone.insert(member.info.id)
        // Whatever it answered before it closed limits nothing any more (``HintedFit/holds(in:)``).
        probed[member.info.id] = nil
      } catch {
        // No answer, or "gone" for a window the window server still has
        // (its Accessibility element went stale): the step fails, and the
        // way back keeps the window on record. Where the window is now is not
        // known, and nothing of an earlier move is kept for it
        // (``moveInStep(_:of:pid:)``).
        return .failed(windowFailure(error, app: app, percent: percent, leftChanged: nil))
      }
    }
    if !gone.isEmpty {
      members.removeAll { gone.contains($0.info.id) }
      journal.entries.removeAll { $0.pid == app.pid && gone.contains($0.windowNumber) }
    }

    // 9. Is every window's actual frame inside the usable area?
    var fitted = percent
    var worst: (minimum: CGSize, needed: CGSize, onScreen: CGSize)?
    for (displayID, record) in records {
      let onDisplay = members.filter { $0.display.id == displayID }
      let frames = Dictionary(uniqueKeysWithValues: onDisplay.compactMap { member in actual[member.info.id].map { (member.info.id, $0) } })
      switch FitPlanner.verdict(actual: frames, geometry: record.geometry) {
      case .fits(let shifted):
        // A window that had to grow keeps its corner unless it would leave the screen.
        for (window, frame) in shifted.sorted(by: { $0.key < $1.key }) {
          // Every shifted window is one of the step's: its frame was read back above.
          guard let member = members.first(where: { $0.info.id == window }) else { continue }
          do {
            let moved = try moveInStep(frame, of: member, pid: app.pid, preserveConfirmedPlacementWhenAlreadyGone: true)
            // A window that does not take the shift still sticks out of the
            // usable area, and that part of it would be in no picture.
            guard Self.liesInside(moved, window: window, geometry: record.geometry) else {
              return .failed(MSFailure(.unexpected, what: Strings.Failures.windowDidNotMoveIn(app, percent: percent)))
            }
            actual[window] = moved
          } catch WindowPortError.windowGone where !ports.windows.exists(window: window) {
            // It closed between its placement and this shift: the step goes on without it.
            actual[window] = nil
            probed[window] = nil
            members.removeAll { $0.info.id == window }
            if retrying, let frame = framesTaken[window], let index = entryIndex(pid: app.pid, window: window) {
              // The placement was confirmed before the window was gone. No new
              // move went out, so that frame is what the app may have saved.
              commit(member, at: index, frame: frame, percent: percent, state: .closing, now: ports.clock.now)
            } else {
              journal.entries.removeAll { $0.pid == app.pid && $0.windowNumber == window }
            }
          } catch {
            // No answer to the shift: where the window is now is not known.
            return .failed(windowFailure(error, app: app, percent: percent, leftChanged: nil))
          }
        }
      case .tooLarge(let limit):
        if limit < fitted || worst == nil {
          let usable = record.geometry.virtualUsable
          if let member = onDisplay.first(where: {
            (frames[$0.info.id]?.width ?? 0) > usable.width + 0.5 || (frames[$0.info.id]?.height ?? 0) > usable.height + 0.5
          }),
            let frame = frames[member.info.id]
          {
            worst = (frame.size, record.geometry.toVirtual(member.onScreen).size, member.onScreen.size)
          }
        }
        fitted = min(fitted, limit)
      }
    }
    if let worst {
      return .tooLarge(fitted: fitted, minimum: worst.minimum, needed: worst.needed, onScreen: worst.onScreen)
    }
    return .placed(actual)
  }

  /// Moves and resizes a window and reads its frame back, as
  /// ``WindowPort/setFrame(_:window:pid:)`` does, and takes a frame that is
  /// not a finite number for no answer, asked for or read back.
  ///
  /// Every move of the engine goes through here. A frame is what goes on
  /// record, and one number that is not finite in the journal makes every
  /// later write of it fail. None was seen from any app; an answer nobody
  /// can compute with is treated like no answer at all.
  ///
  /// - Throws: ``WindowPortError``; ``WindowPortError/noAnswer`` for such a frame.
  private func setFrame(_ frame: CGRect, window: WindowID, pid: Int32) throws -> CGRect {
    guard frame.isFinite else { throw WindowPortError.noAnswer }
    let taken = try ports.windows.setFrame(frame, window: window, pid: pid)
    guard taken.isFinite else { throw WindowPortError.noAnswer }
    return taken
  }

  /// Takes what a window did with a size it was asked for as what is known
  /// about its smallest size, on each axis by itself.
  ///
  /// It stopped above the size: that is its smallest size now. It took a
  /// size below the remembered one: the memory is out of date, and goes. It
  /// was not asked for less than is remembered: nothing was learned.
  /// Called by ``place(_:app:percent:asking:)`` for every answer.
  private func learn(about window: WindowID, asked: CGRect, took: CGRect) {
    var hint = sizeHints[window] ?? .zero
    if took.width > asked.width + FitPlanner.slack {
      hint.width = took.width
    } else if hint.width > took.width + FitPlanner.slack {
      hint.width = 0
    }
    if took.height > asked.height + FitPlanner.slack {
      hint.height = took.height
    } else if hint.height > took.height + FitPlanner.slack {
      hint.height = 0
    }
    sizeHints[window] = hint == .zero ? nil : hint
  }

  /// Whether a window that was placed on a level lies inside the usable
  /// area there, so that all of it is in the picture.
  private static func liesInside(_ frame: CGRect, window: WindowID, geometry: LevelGeometry) -> Bool {
    guard case .fits(let shifted) = FitPlanner.verdict(actual: [window: frame], geometry: geometry) else { return false }
    return shifted[window] == nil
  }

  /// Ends a step that failed after the journal was written: returns every
  /// window to where it was, and says honestly what could not be undone.
  ///
  /// - Parameter percent: The percentage of the pass that failed. A retry's
  ///   window that took its move in it and closed keeps it on record.
  private func finishFailedStep(_ members: [Member], app: AppIdentity, failure: MSFailure, percent: Int, retrying: Bool = false) -> MSFailure {
    var members = members
    if retrying {
      // A retry's window that the window server says is gone is not asked
      // back: there is nothing to put back, and an app that does not answer
      // would leave it on record as away, with a notice and the checks for
      // it. One that took a move is on record as a zoomed window that
      // disappeared, as at a commit of a retry: an app that ends within the
      // grace leaves its real size for its next launch, where it would
      // otherwise open with the size it took. One that never moved keeps
      // nothing, as the way back does for a window that it brings back.
      let gone = Set(members.map(\.info.id).filter { !ports.windows.exists(window: $0) })
      let now = ports.clock.now
      for member in members where gone.contains(member.info.id) {
        guard let index = entryIndex(pid: app.pid, window: member.info.id) else { continue }
        if let frame = framesTaken[member.info.id] {
          commit(member, at: index, frame: frame, percent: percent, state: .closing, now: now)
        } else if moveAttempts[member.info.id] == 1, let asked = framesAsked[member.info.id],
          !RestorePlanner.framesMatch(asked, member.pre.frame)
        {
          // One forward move went out and its answer never came. If the app
          // ends here, the window may have closed with that size; keeping the
          // write-ahead record is what gives its real size back. A window
          // whose app keeps running is dropped by the closing grace as before.
          commit(
            member, at: index, frame: asked, percent: percent, state: .closing, now: now,
            zoomedFrameUncertaintyLimit: member.pre.frame.size)
        } else {
          journal.entries.remove(at: index)
        }
      }
      members.removeAll { gone.contains($0.info.id) }
    }
    let undone = rollback(members, app: app)
    // The picture of the step before could not be shown either, and the app
    // was put back: that failure says more than this step's.
    if let revealFailure = undone.revealFailure { return revealFailure }
    let stuck = undone.stuck
    guard stuck > 0 else { return failure }
    // The rollback itself failed for some windows. They stay in the journal.
    var honest = failure
    honest.leftChanged = Strings.Failures.rollbackIncomplete(app, windows: stuck) + " (\(MSCode.partialRestore.rawValue))"
    honest.fix = MSCode.partialRestore.defaultFix
    // The interface names the windows that are still away.
    let away = journal.entries.filter { $0.pid == app.pid && $0.state == .unresolved }
    honest.restore = RestoreReport(
      restored: max(0, members.count - stuck),
      missing: away.map { RestoreReport.Missing(appName: $0.appName, bundleID: $0.bundleID, title: $0.title) })
    return honest
  }

  /// Returns every member to its placement before the step and reads it back.
  ///
  /// - Returns: The number of windows that could not be returned. Their
  ///   entries stay in the journal as unresolved (decision R22).
  @discardableResult
  private func rollback(_ members: [Member], app: AppIdentity) -> (stuck: Int, revealFailure: MSFailure?) {
    let stuck = moveBack(members, app: app)
    for member in members {
      guard let index = entryIndex(pid: app.pid, window: member.info.id), journal.entries[index].state != .unresolved else { continue }
      if member.pre.percent == ZoomSteps.base {
        // The window was never zoomed: nothing to remember about it.
        journal.entries.remove(at: index)
      } else {
        journal.entries[index].preStep = nil
      }
    }
    // With a step of this app still held, its stills stay up until that
    // step's picture is shown below, and clicks on them stay held back.
    if heldReveals[app.pid] == nil { covered[app.pid] = nil }
    var revealFailure: MSFailure?
    if let held = heldReveals[app.pid] {
      // An earlier step of this app is committed, and its live picture was
      // held back for the step that just failed. The windows are back on that
      // step's level, so its picture is shown now: nothing else would show it.
      publish()
      revealFailure = reveal(held)
    } else {
      ports.presentation.uncover()
    }
    removeEmptyLevels()
    saveJournal()
    publish()
    return (stuck, revealFailure)
  }

  /// Moves a window of the step in progress, and keeps where the answer puts
  /// it (``framesTaken``), or nothing while that is where it was before the
  /// step. A window that refused its move, or was put back, moved nowhere:
  /// kept as one that closed, it would leave a record of its own frame, which
  /// the app's next launch would offer to another window of that size.
  ///
  /// What an earlier move kept goes first: a move that ends without an
  /// answer, also in "gone", leaves the window's place unknown, since it may
  /// have taken the frame before it closed.
  ///
  /// Every move of a step goes through here: the probe and the placement in
  /// ``place(_:app:percent:asking:)``, its shift onto the usable area, and
  /// ``moveBack(_:app:)``.
  ///
  /// - Returns: The frame the window took, as read back.
  /// - Throws: What the move threw (``setFrame(_:window:pid:)``).
  private func moveInStep(_ frame: CGRect, of member: Member, pid: Int32, preserveConfirmedPlacementWhenAlreadyGone: Bool = false) throws -> CGRect {
    // In a retry a window can close between the listing and its move. Such a
    // move may never have gone out, so its answer is not worth a closing record.
    let wasThere = !movesCheckExistence || ports.windows.exists(window: member.info.id)
    // Only a follow-up shift may keep the last confirmed frame for a window
    // already gone: every other move belongs to a probe, a first placement, or
    // the way back, none of which proves the zoom the app may have saved.
    if wasThere || !preserveConfirmedPlacementWhenAlreadyGone { framesTaken[member.info.id] = nil }
    framesAsked[member.info.id] = wasThere ? frame : nil
    moveAttempts[member.info.id, default: 0] += 1
    do {
      let taken = try setFrame(frame, window: member.info.id, pid: pid)
      // This move was answered: nothing about its outcome has to be guessed.
      framesAsked[member.info.id] = nil
      framesTaken[member.info.id] = RestorePlanner.framesMatch(taken, member.pre.frame) ? nil : taken
      return taken
    } catch WindowPortError.windowGone where !ports.windows.exists(window: member.info.id) {
      // A window that was already gone was never asked: there is no forward
      // move whose outcome a closing record could stand for.
      framesAsked[member.info.id] = nil
      throw WindowPortError.windowGone
    }
  }

  /// Moves every window that was touched in this step back to its placement
  /// before the step, and reads each back.
  ///
  /// - Returns: The number of windows that did not arrive. Their entries are
  ///   marked unresolved.
  private func moveBack(_ members: [Member], app: AppIdentity) -> Int {
    var stuck = 0
    for member in members where touched.contains(member.info.id) {
      guard let index = entryIndex(pid: app.pid, window: member.info.id) else { continue }
      // No earlier answer put this window anywhere else, and no earlier move
      // is unanswered: putting it where it already is changes nothing.
      let rollbackMovesNothing = framesTaken[member.info.id] == nil && framesAsked[member.info.id] == nil
      do {
        let actual = try moveInStep(member.pre.frame, of: member, pid: app.pid)
        if !RestorePlanner.framesMatch(actual, member.pre.frame) {
          stuck += 1
          journal.entries[index].state = .unresolved
          journal.entries[index].stateSince = ports.clock.now
        } else if journal.entries[index].state == .unresolved {
          // An earlier try of this step left it marked as owed, and now it
          // is back: every entry of a step was active when the step began.
          journal.entries[index].state = .active
          journal.entries[index].stateSince = ports.clock.now
        }
      } catch WindowPortError.windowGoneAfterMove
        where rollbackMovesNothing && createdInStep.contains(member.info.id) && !ports.windows.exists(window: member.info.id)
      {
        // A new entry whose window was never moved has nothing to protect:
        // even the lost answer was to a request for where it already was.
        journal.entries.remove(at: index)
      } catch WindowPortError.windowGone where !ports.windows.exists(window: member.info.id) {
        // Closed in the middle of the step: nothing to put back.
        journal.entries.remove(at: index)
      } catch {
        // No answer, or "gone" for a window the window server still has: its
        // Accessibility element went stale between two moves of this step.
        // It may sit on the level's display, so it stays on record as owed
        // (as in ``restore(bringForward:where:)``). Where it is now is not
        // known: nothing of an earlier move is kept for it.
        stuck += 1
        journal.entries[index].state = .unresolved
        journal.entries[index].stateSince = ports.clock.now
      }
    }
    if stuck == 0 { touched = [] }
    return stuck
  }

  /// Forgets a step that failed before any window moved.
  private func discardStep(_ members: [Member], created: Set<WindowID>) {
    for member in members {
      guard let index = entryIndex(pid: member.info.pid, window: member.info.id) else { continue }
      if created.contains(member.info.id) {
        journal.entries.remove(at: index)
      } else {
        journal.entries[index].preStep = nil
      }
    }
    saveJournal()
    publish()
  }

  /// Records each member's real frame (when new) and its placement before
  /// the step, and flushes the journal.
  ///
  /// - Returns: The windows that got a new entry.
  private func writeAhead(_ members: [Member], app: AppIdentity, measurementVersion: JournalMeasurementVersion) throws -> Set<WindowID> {
    let backup = journal
    var created: Set<WindowID> = []
    let now = ports.clock.now
    for member in members {
      if let index = entryIndex(pid: app.pid, window: member.info.id) {
        // Where the picture is now, not where it was at the last check: a
        // crash in the middle of this step puts the window back from this
        // record, and the level the window is leaving is of no help by then.
        _ = keepCurrent(journal.entries[index], with: member.info)
        journal.entries[index].preStep = member.pre
        journal.entries[index].state = .active
        journal.entries[index].title = member.info.title
      } else {
        created.insert(member.info.id)
        journal.entries.append(
          JournalEntry(
            pid: app.pid, bundleID: app.bundleID, appName: app.name, windowNumber: member.info.id,
            title: member.info.title, realFrame: member.onScreen, realDisplayID: member.display.id,
            realDisplayUUID: member.display.uuid, relativeFrame: relative(member.onScreen, to: member.display),
            percent: member.pre.percent, zoomedFrame: member.pre.percent > ZoomSteps.base ? member.pre.frame : nil,
            preStep: member.pre, state: .active, stateSince: now, realDisplayBounds: member.display.bounds))
      }
    }
    do {
      try write(journal, matching: measurementVersion)
    } catch {
      // Nothing may move without a record: undo the edit and report.
      journal = backup
      throw error
    }
    return created
  }

  // MARK: Reset and restore

  /// Resets one app to 100%.
  private func reset(_ app: AppIdentity, previous: Int) -> Result<ZoomOutcome, MSFailure> {
    guard !journalUnread else { return .failure(Self.recordOutOfReach) }
    heldReveals[app.pid] = nil
    // The user wants this copy at 100%: the zoom that it is owed goes with
    // the reset, also when another copy is given that percentage before the
    // next check.
    owedRezooms[app.pid] = nil
    // A still of each zoomed window covers its way back, so the window is
    // never seen in two places. Best effort: a reset never waits for a picture.
    let stills = journal.entries.compactMap { entry -> CoverRequest? in
      guard entry.pid == app.pid, entry.state == .active, entry.percent > ZoomSteps.base, let zoomed = entry.zoomedFrame,
        let record = levels[LevelKey(realDisplayID: entry.realDisplayID, percent: entry.percent)]
      else { return nil }
      return CoverRequest(window: entry.windowNumber, onScreenFrame: record.geometry.toReal(zoomed))
    }
    if !stills.isEmpty, (try? ports.presentation.cover(stills)) != nil {
      // Clicks on a still are held back until its window is in place under
      // it (decision R23): the still lets a click through to whatever is there.
      covered[app.pid] = stills.map(\.onScreenFrame)
      publish()
    }
    let report = restore(bringForward: false) { $0.pid == app.pid }
    // The windows are in place under the stills, which now settle onto them.
    covered[app.pid] = nil
    ports.presentation.settle()
    // The app is at 100% again, also when a window could not follow. That
    // window stays in the journal as owed; it must not keep the app zoomed,
    // or the next check would move the windows that came back away again.
    apps[app.pid] = nil
    remember(app, step: ZoomSteps.base)
    publish()
    guard report.isComplete else {
      return .failure(MSFailure(.partialRestore, what: Strings.Failures.partialRestore(report), restore: report))
    }
    return .success(outcome(app, requested: ZoomSteps.base, applied: ZoomSteps.base, previous: previous))
  }

  /// The one restore path: reads the journal, puts each window back, reads it
  /// back, and drops the entry only then.
  ///
  /// - Parameters:
  ///   - bringForward: Bring each app forward first, to reach windows that
  ///     are stranded on another desktop.
  ///   - selected: Which entries to restore.
  private func restore(bringForward: Bool, where selected: (JournalEntry) -> Bool, alreadyRestored: [JournalEntry] = []) -> RestoreReport {
    // A journal that was found damaged and that somebody repaired since is
    // taken over before the windows to bring back are chosen: they are in it.
    _ = damagedJournalIsAside()
    // Recovery evidence must be visible before the work is chosen. A write in
    // the middle of the loop cannot make a window that was never selected arrive.
    try? reconcileReplacementEvidence()
    var alreadyRestored = alreadyRestored
    // A write can import an older copy of a window this very restore already
    // put back. That copy is stale evidence, not another window to move.
    for resolved in alreadyRestored {
      journal.entries.removeAll { candidate in
        candidate.state != .record && candidate.pid == resolved.pid && candidate.windowNumber == resolved.windowNumber
          && (candidate.bundleID == resolved.bundleID || candidate.bundleID.isEmpty || resolved.bundleID.isEmpty)
      }
    }
    var report = RestoreReport()
    let displays = ports.displays.realDisplays()
    let running = ports.apps.runningApps()
    // Everything but the records of apps that ended (``Journal/outstanding``):
    // also an entry in a state this build does not know. Passed over, its
    // window would stay away while the restore says that every window is back.
    let chosen = journal.entries.filter { $0.state != .record && selected($0) }
    let now = ports.clock.now

    // A reset in the middle of a drag must not tear the window out of it:
    // the pointer session of every level this restore empties ends before
    // any frame is read or written. The port waits for the button up to its
    // drag limit, so the window is moved where the user let go of it (#28).
    var levelsLeft: Set<LevelKey> = []
    for entry in chosen where entry.percent > ZoomSteps.base {
      let key = LevelKey(realDisplayID: entry.realDisplayID, percent: entry.percent)
      guard journal.levels.contains(where: { $0.key == key }), levelsLeft.insert(key).inserted else { continue }
      ports.pointer.leave(level: key)
    }

    for pid in Set(chosen.map(\.pid)).sorted() {
      let entries = chosen.filter { $0.pid == pid }
      guard !entries.isEmpty else { continue }
      // A process ID can be reused. One matching entry must never lend the
      // running app's windows to another app's entries with the same number.
      let runningBundleID = running.first(where: { $0.pid == pid })?.bundleID
      guard entries.contains(where: { $0.bundleID == runningBundleID }) else {
        // Found gone, not seen ending: nobody knows which copies ran beside it.
        if runningBundleID != nil {
          // The number is a live process of another app now. Only the apps
          // the entries name ended; nothing of the live process is cleared.
          var endedBundles: [String] = []
          for entry in entries where !endedBundles.contains(entry.bundleID) { endedBundles.append(entry.bundleID) }
          for bundleID in endedBundles {
            appDidTerminate(pid: pid, bundleID: bundleID, seen: false, affectsRunningProcess: false, at: ports.clock.now)
          }
        } else {
          appDidTerminate(pid: pid, seen: false, at: ports.clock.now)
        }
        continue
      }
      if bringForward { ports.windows.bringForward(pid: pid) }

      let windows: [WindowInfo]
      do {
        windows = try ports.windows.windows(of: pid)
      } catch {
        // The app does not answer: every one of its windows stays owed. Owed
        // is not zoomed (see the end of this loop): an app that stayed zoomed
        // would have its next window moved onto a level that may be the one
        // whose picture just failed.
        for entry in entries { markUnresolved(entry, at: now) }
        apps[pid] = nil
        continue
      }

      var claimed: Set<WindowID> = []
      for entry in entries {
        // Entries keep the bundle of the process whose windows they name. A
        // reused process number is not proof that an older app's entry belongs
        // to the app running under that number now.
        if entry.bundleID != runningBundleID {
          if let index = journal.entries.firstIndex(where: {
            $0.pid == entry.pid && $0.windowNumber == entry.windowNumber && $0.bundleID == entry.bundleID && $0.state != .record
          }) {
            if entry.percent > ZoomSteps.base, entry.zoomedFrame != nil {
              journal.entries[index].state = .record
              journal.entries[index].stateSince = now
              journal.entries[index].preStep = nil
            } else {
              journal.entries.remove(at: index)
            }
          }
          continue
        }
        guard let window = RestorePlanner.match(entry, in: windows, claimed: claimed) else {
          if ports.windows.exists(window: entry.windowNumber) {
            // It exists but Accessibility does not list it: another desktop.
            markUnresolved(entry, at: now)
          } else {
            // The window was closed. Nothing to put back.
            removeEntry(entry)
          }
          continue
        }
        claimed.insert(window.id)
        let geometry = levels[LevelKey(realDisplayID: entry.realDisplayID, percent: entry.percent)]?.geometry
        let goal = RestorePlanner.target(for: entry, currentFrame: window.frame, geometry: geometry, displays: displays)
        do {
          if window.isFullScreen { try ports.windows.leaveFullScreen(window: window.id, pid: pid) }
          let actual = try setFrame(goal.frame, window: window.id, pid: pid)
          if RestorePlanner.isRestored(actual: actual, target: goal.frame, exact: goal.exact, displays: displays) {
            removeEntry(entry)
            alreadyRestored.append(entry)
            noteRestoredInRecovery(entry)
            report.restored += 1
          } else {
            markUnresolved(entry, at: now)
          }
        } catch WindowPortError.windowGone {
          // "Gone" can also mean that the window could not be addressed: one
          // found by its title or its size has no number to move it by, and
          // an Accessibility element can go stale between the listing and
          // the move. As long as the window server still has the window the
          // entry names, it is owed, not closed.
          if ports.windows.exists(window: entry.windowNumber) {
            markUnresolved(entry, at: now)
          } else {
            removeEntry(entry)
          }
        } catch {
          markUnresolved(entry, at: now)
        }
      }
      // An app is zoomed as long as one of its windows is. A window that
      // could not be put back is owed, not zoomed: it does not keep its app
      // zoomed, or the next check would take the windows that just came
      // back for new ones and move them away again.
      if !journal.entries.contains(where: { $0.pid == pid && $0.state == .active }) { apps[pid] = nil }
    }
    report.restored += removeEmptyLevels()
    let beforeWrite = journal
    saveJournal()
    let unserved = journal.entries.contains { entry in
      entry.state != .record && selected(entry)
        && !chosen.contains { sameWindowIdentity($0, entry) }
        && !alreadyRestored.contains { sameWindowIdentity($0, entry) }
    }
    if journal != beforeWrite || unserved {
      // The write can reconcile a replacement folder's evidence into this run.
      // Those entries were not there when the windows above were chosen, so
      // they still have to be restored before the answer is made.
      let imported = restore(bringForward: bringForward, where: selected, alreadyRestored: alreadyRestored)
      report.restored += imported.restored
    }
    // The recursive pass can repair what the first pass could not. Report the
    // final state once per window rather than the path by which it got there.
    var unresolved: [JournalEntry] = []
    for entry in journal.entries where entry.state == .unresolved && selected(entry) {
      guard !unresolved.contains(where: { sameWindowIdentity($0, entry) }) else { continue }
      unresolved.append(entry)
    }
    report.missing = unresolved.map { RestoreReport.Missing(appName: $0.appName, bundleID: $0.bundleID, title: $0.title) }
    let evidenceUnreadable = ports.journal.unreadableDisplacedEvidenceNames
    report.unreadableEvidence = evidenceUnreadable.isEmpty ? nil : evidenceUnreadable
    let evidenceConflicted = ports.journal.conflictedDisplacedEvidenceNames
    report.conflictedEvidence = evidenceConflicted.isEmpty ? nil : evidenceConflicted
    return report
  }

  /// Remembers one window this recovery already put back, replacing an older
  /// claim for the same window when a newer zoom created one.
  private func noteRestoredInRecovery(_ entry: JournalEntry) {
    if let index = restoredInRecovery.firstIndex(where: { sameWindowIdentity($0, entry) }) {
      restoredInRecovery[index] = entry
    } else {
      restoredInRecovery.append(entry)
    }
  }

  private func markUnresolved(_ entry: JournalEntry, at now: Date) {
    if let index = entryIndex(of: entry) {
      journal.entries[index].state = .unresolved
      journal.entries[index].stateSince = now
    }
  }

  /// Whether two entries can mean the same window, with the reconciliation rule:
  /// a missing bundle in an old journal is compatible with either side, while two
  /// different bundles are kept apart because the process number may be reused.
  private func sameWindowIdentity(_ left: JournalEntry, _ right: JournalEntry) -> Bool {
    left.pid == right.pid && left.windowNumber == right.windowNumber && (left.bundleID == right.bundleID || left.bundleID.isEmpty || right.bundleID.isEmpty)
  }

  private func entryIndex(of entry: JournalEntry) -> Int? {
    journal.entries.firstIndex { $0.state != .record && sameWindowIdentity($0, entry) }
  }

  private func removeEntry(_ entry: JournalEntry) {
    journal.entries.removeAll { $0.state != .record && sameWindowIdentity($0, entry) }
  }

  /// Removes levels that hold no window any more.
  ///
  /// A display is removed only when it is empty (decision R20): the pointer
  /// leaves first, and windows of other apps that sit there are moved back.
  @discardableResult
  private func removeEmptyLevels() -> Int {
    var moved = 0
    for (key, record) in levels {
      if levelIsInUse(key) { continue }
      // Unknown or occupied is not empty: the display is the only thing that
      // still lets somebody reach the window, and the level keeps its record.
      // Its live picture is not needed for that: the last zoomed member is gone.
      let evacuation = ports.displays.evacuateForeignWindows(from: record)
      moved += evacuation?.moved ?? 0
      guard evacuation?.left == 0 else {
        ports.presentation.dismiss(level: key)
        continue
      }
      ports.pointer.leave(level: key)
      ports.presentation.dismiss(level: key)
      // A removal the display layer could not finish is not a removal: the
      // record stays, and a later pass asks again — the display out there is
      // the only way back to whatever it still shows.
      guard ports.displays.removeLevel(record) else { continue }
      levels[key] = nil
      allocatedLevels.remove(key)
      journal.levels.removeAll { $0.key == key }
    }
    return moved
  }

  /// Whether windows on record can still belong to a level of this display.
  /// An unresolved window can sit on any of them, so it keeps them all.
  private func levelIsInUse(_ key: LevelKey) -> Bool {
    journal.entries.contains {
      $0.state != .record && $0.realDisplayID == key.realDisplayID
        && ($0.percent == key.percent || $0.preStep?.percent == key.percent || $0.state == .unresolved)
    }
  }

  /// Whether a level stayed behind only because a window of another app could
  /// not leave its display. It has no window on record, so no other event retries it.
  private var hasRetainedEmptyLevels: Bool {
    journal.levels.contains { !levelIsInUse($0.key) }
  }

  // MARK: Windows that come and go

  /// Brings recovery evidence of a replacement state folder into this run.
  ///
  /// Called before a zoom measures windows and before an already-zoomed app
  /// adopts one. The running journal still wins conflicts, but only after the
  /// replacement had its chance to say what a returning window really owes.
  private func reconcileReplacementEvidence() throws {
    let reconciled = try ports.journal.reconciled(with: journal)
    guard reconciled != journal else { return }
    journal = reconciled
    for record in reconciled.levels { levels[record.key] = record }
    publish()
  }

  /// Brings an app's windows in line with its zoom: takes in windows it
  /// opened later, notices closed ones, and turns zoom off for a window that
  /// entered native full screen (decisions R9 and R28).
  private func reconcile(pid: Int32) -> [EngineNotice] {
    guard let state = apps[pid], !paused else { return [] }
    // A replacement folder's records must join before any window is measured:
    // a returning window's shrunken size is otherwise mistaken for its real one.
    var evidenceIsCurrent = true
    var measurementVersion: JournalMeasurementVersion?
    do {
      measurementVersion = try ports.journal.measurementVersion()
      try reconcileReplacementEvidence()
    } catch {
      // The windows already zoomed are still observable in memory. Only work
      // that could measure or adopt a window without the replacement's evidence
      // is deferred until the state folder answers again.
      evidenceIsCurrent = false
    }
    guard let windows = try? ports.windows.windows(of: pid) else { return [] }
    var notices: [EngineNotice] = []
    let now = ports.clock.now
    var changed = false
    // A window that is gone is no longer waited for.
    leftBehind = leftBehind.filter { number, held in held.pid != pid || windows.contains { $0.id == number } }

    for index in journal.entries.indices where journal.entries[index].pid == pid {
      let entry = journal.entries[index]
      let listed = windows.contains { $0.id == entry.windowNumber }
      if entry.state == .active && !listed && !ports.windows.exists(window: entry.windowNumber) {
        // The window disappeared. Wait to learn whether the app is quitting.
        journal.entries[index].state = .closing
        journal.entries[index].stateSince = now
        changed = true
      } else if entry.state == .closing && listed {
        journal.entries[index].state = .active
        journal.entries[index].stateSince = now
        changed = true
      }
    }

    // A zoomed window that went into native full screen: zoom is turned off for it.
    for window in windows where evidenceIsCurrent && window.isFullScreen {
      guard let entry = journal.entries.first(where: { $0.pid == pid && $0.windowNumber == window.id && $0.state == .active }) else { continue }
      try? ports.windows.leaveFullScreen(window: window.id, pid: pid)
      let back = try? setFrame(entry.realFrame, window: window.id, pid: pid)
      if let back, RestorePlanner.framesMatch(back, entry.realFrame) {
        removeEntry(entry)
        // Zoom stays off for this window until its app's zoom changes.
        // Without this note the next check would take it for a new window
        // and zoom it again, two seconds after the user was told otherwise.
        leftBehind[window.id] = LeftBehind(pid: pid, percent: state.appliedPercent, size: nil, until: .distantFuture)
        notices.append(.fullScreenTurnedZoomOff(state.app))
      } else if let index = entryIndex(pid: pid, window: window.id) {
        // It did not leave full screen, or did not arrive: the entry, with
        // the real frame, stays for the next restore. That is what is told,
        // with the way to try again: "zoom is off for this window" would
        // pass for "the window is back".
        journal.entries[index].state = .unresolved
        journal.entries[index].stateSince = now
        notices.append(
          .restored(
            RestoreReport(restored: 0, missing: [RestoreReport.Missing(appName: entry.appName, bundleID: entry.bundleID, title: entry.title)]),
            .userRequest))
      }
      changed = true
    }

    // Windows the app opened after it was zoomed, and windows left at an older percentage.
    let displays = ports.displays.realDisplays()
    var recordChanged = false
    // Windows that a record of the app's last run still waits for: back
    // with the size the app saved, and not at their real size yet. Judged by
    // the listing of this very pass: a window can open between the pass
    // that gives sizes back and this one. Taken in now, its shrunken size
    // would go on record as the real one, and the record would be passed
    // over. It gets its size first, at the next check.
    let records = journal.entries.filter { isRecord($0, for: state.app) }
    let untracked = windows.filter { window in
      window.isZoomable && !journal.entries.contains { $0.pid == pid && $0.windowNumber == window.id && $0.state != .record }
    }
    let planned = records.isEmpty ? [] : RestorePlanner.relaunchCorrections(records: records, windows: untracked, isBound: isBound).map(\.window.id)
    // A window already corrected in this launch is not awaited again, also
    // when its new size itself matches a record it must not take.
    let awaited = Set(planned.filter { correctedInLaunch[WindowKey(pid: pid, window: $0)] == nil })
    // While the launch is still waited for, the next check gives the sizes
    // back (``correctRelaunchedApps()``). Afterwards nobody else would, so
    // it is done here, and the check after this one takes the windows in.
    // All of them in one plan, as at a launch: planned one window at a
    // time, a window that came back under another name could take, by its
    // size alone, the record that the next window's title names, and the
    // two would trade their real sizes.
    if evidenceIsCurrent, !awaited.isEmpty, pendingRezoom[pid] == nil { _ = correct(windows, of: state.app, placing: false) }
    for window in windows where window.isZoomable {
      let entry = journal.entries.first { $0.pid == pid && $0.windowNumber == window.id && $0.state != .record }
      if let entry, entry.percent == state.appliedPercent, entry.state == .active {
        // Zoomed and in place. What happened to it since goes on record.
        if keepCurrent(entry, with: window) { recordChanged = true }
        continue
      }
      if entry?.state == .unresolved { continue }
      // New or displaced windows are evidence-sensitive work: they wait for
      // the state folder rather than being measured without replacement records.
      guard evidenceIsCurrent, let measurementVersion else { continue }
      // Its size comes first (above, or at the next check): not taken in yet.
      if entry == nil, awaited.contains(window.id) { continue }
      // It could not follow a moment ago, and nothing about it has changed.
      if let held = leftBehind[window.id], held.percent == state.appliedPercent, held.size == nil || held.size == window.frame.size,
        now < held.until
      {
        continue
      }
      if settle(window, app: state, displays: displays, measurementVersion: measurementVersion) {
        changed = true
        leftBehind[window.id] = nil
      }
    }

    if changed {
      removeEmptyLevels()
      saveJournal()
      publish()
    } else if recordChanged {
      // Only what is on record changed, and nothing that anybody is shown.
      saveJournal()
    }
    return notices
  }

  /// Keeps a zoomed window's entry in step with what happened to the window
  /// since: a move, a resize, another title.
  ///
  /// An entry holds a pair: the window's frame on its level's display, and
  /// the frame on screen that belongs to it. Whoever looks at a live window
  /// maps its frame of the moment, so the pair may be old while the app runs.
  /// It has to be current when the app ends. With the title, the pair is then
  /// the record that finds the window at the app's next launch, by the
  /// shrunken size the app saved. A record with the size from before a resize
  /// finds nothing: the window would be taken for one at its real size, and
  /// be shrunk once more at every quit that follows a resize.
  ///
  /// Called by ``reconcile(pid:)`` for every window that is zoomed and in
  /// place, so at the latest two seconds after the change.
  ///
  /// - Returns: Whether something changed that the journal file holds. The
  ///   title is not in the file.
  private func keepCurrent(_ entry: JournalEntry, with window: WindowInfo) -> Bool {
    guard let index = entryIndex(pid: window.pid, window: window.id), entry.percent > ZoomSteps.base, let zoomed = entry.zoomedFrame,
      let record = levels[LevelKey(realDisplayID: entry.realDisplayID, percent: entry.percent)],
      // A window that is not on its level's display has no picture to map back.
      record.geometry.virtualBounds.contains(RestorePlanner.center(of: window.frame))
    else { return false }
    journal.entries[index].title = window.title
    // An unmoved window keeps the exact frame it had before it was zoomed.
    guard !RestorePlanner.framesMatch(window.frame, zoomed) else { return false }
    let onScreen = record.geometry.toReal(window.frame)
    let usable = record.geometry.realUsable
    journal.entries[index].zoomedFrame = window.frame
    journal.entries[index].zoomedFrameUncertaintyLimit = nil
    journal.entries[index].realFrame = onScreen
    journal.entries[index].relativeFrame = CGRect(
      x: onScreen.minX - usable.minX, y: onScreen.minY - usable.minY, width: onScreen.width, height: onScreen.height)
    // The frame is in the coordinates of the display as the level knows it.
    journal.entries[index].realDisplayBounds = record.geometry.realBounds
    return true
  }

  /// Moves one window onto its app's level without a transition.
  ///
  /// - Returns: Whether the window is now tracked at the app's percentage.
  private func settle(
    _ window: WindowInfo, app state: AppState, displays: [RealDisplay], measurementVersion: JournalMeasurementVersion
  ) -> Bool {
    guard !displays.isEmpty else { return false }
    let place = locate(window, displays: displays)
    let key = LevelKey(realDisplayID: place.display.id, percent: state.appliedPercent)
    let now = ports.clock.now

    // The app opened the window on its own level's display: only record it.
    if place.pre.percent == state.appliedPercent, levels[key] != nil {
      let beforeUpsert = journal
      upsertEntry(window, app: state.app, place: place, percent: state.appliedPercent, zoomedFrame: window.frame, at: now)
      // Input must reach the tool before the window can be left in a picture.
      // When it cannot, the measurement is not committed: the in-memory entry
      // only guides the safe move back onto the real display.
      if ports.pointer.isRunning {
        do {
          try write(journal, matching: measurementVersion)
        } catch {
          // The measurement was never committed. Do not let a later unversioned
          // write make it win over recovery evidence that arrived meanwhile.
          journal = beforeUpsert
          leave(window, behind: state, until: now.addingTimeInterval(Self.followRetryPause))
          return false
        }
      }
      guard ports.pointer.isRunning, refreshPicture(of: key) else {
        // The level's picture cannot be shown, or the keys and the pointer do
        // not reach the tool (see below). The window comes onto the real
        // display, where it can be seen and clicked on, and is tried again
        // later. Its app stays zoomed: nobody asked for anything else.
        _ = restore(bringForward: false) { $0.pid == window.pid && $0.windowNumber == window.id }
        apps[window.pid] = state
        leftBehind[window.id] = LeftBehind(
          pid: window.pid, percent: state.appliedPercent, size: nil, until: now.addingTimeInterval(Self.followRetryPause))
        publish()
        return false
      }
      return true
    }

    // From here on the window would be moved onto a level's display. Not
    // while the keys and the pointer do not reach the tool: it could be seen
    // there and not clicked on, which is what a zoom is refused for
    // (``permissionFailure()``). It stays on the real display and is looked
    // at again, like any window that could not follow.
    guard ports.pointer.isRunning else {
      leave(window, behind: state, until: now.addingTimeInterval(Self.followRetryPause))
      return false
    }

    let record: LevelRecord
    if let existing = levels[key], allocatedLevels.contains(key) {
      record = existing
    } else {
      // The one capacity rule of every path that makes a level: a window
      // that follows does not take the corner a step is kept spare.
      guard hasRoomForLevel(on: place.display, percent: state.appliedPercent, app: state.app, moving: [window.id]),
        let made = try? ports.displays.createLevel(on: place.display, percent: state.appliedPercent)
      else {
        leave(window, behind: state, until: now.addingTimeInterval(Self.followRetryPause))
        return false
      }
      record = LevelRecord(realDisplayID: place.display.id, percent: state.appliedPercent, virtualDisplayID: made.virtualDisplayID, geometry: made.geometry)
      levels[key] = record
      if let index = journal.levels.firstIndex(where: { $0.key == key }) {
        journal.levels[index] = record
      } else {
        journal.levels.append(record)
      }
      allocatedLevels.insert(key)
    }

    // The window is not taken in: it is left alone for a while, and a level
    // that was made for it alone goes again. Levels on a display where a
    // window is still owed stay (see ``removeEmptyLevels()``).
    func giveUp(until: Date) -> Bool {
      leave(window, behind: state, until: until)
      removeEmptyLevels()
      saveJournal()
      publish()
      return false
    }
    let later = now.addingTimeInterval(Self.followRetryPause)

    // Journal first, as for any move.
    let beforeWriteAhead = journal
    upsertEntry(
      window, app: state.app, place: place, percent: place.pre.percent, zoomedFrame: place.pre.percent > ZoomSteps.base ? place.pre.frame : nil, at: now,
      preStep: place.pre)
    do {
      try write(journal, matching: measurementVersion)
    } catch {
      // Nothing may move without a record, and a measurement that did not
      // reach the journal must not win a later evidence merge either.
      journal = beforeWriteAhead
      return giveUp(until: later)
    }
    // Told before the move, as in a step: an app with a remembered zoom and
    // no window had nothing away, so nobody watched it. With this, the
    // keeper watches from before the first window leaves, also when the move
    // itself is where the engine hangs.
    publish()

    let target = record.geometry.toVirtual(place.onScreen)
    guard var actual = try? setFrame(target, window: window.id, pid: window.pid) else {
      unsettle(window, to: place.pre)
      return giveUp(until: later)
    }
    switch FitPlanner.verdict(actual: [window.id: actual], geometry: record.geometry) {
    case .fits(let shifted):
      if let frame = shifted[window.id] {
        // It sticks out of the usable area and has to move in. A window that
        // does not, because the call failed or because it stayed put, would
        // have a part of it in no picture: it is not taken in.
        guard let moved = try? setFrame(frame, window: window.id, pid: window.pid),
          Self.liesInside(moved, window: window.id, geometry: record.geometry)
        else {
          unsettle(window, to: place.pre)
          return giveUp(until: later)
        }
        actual = moved
      }
    case .tooLarge:
      // This window cannot be shown at the app's zoom. It stays where it
      // was, and is not tried again as long as it has this size.
      unsettle(window, to: place.pre)
      return giveUp(until: .distantFuture)
    }
    // A window that accepts the move and stays where it is (some do) is not
    // zoomed. Recorded as zoomed, it would be skipped by every later check
    // although it never left the real display.
    guard record.geometry.virtualBounds.contains(RestorePlanner.center(of: actual)) else {
      unsettle(window, to: place.pre)
      return giveUp(until: later)
    }
    // The entry as written ahead: what the window goes back to if its picture cannot be shown.
    let ahead = entryIndex(pid: window.pid, window: window.id).map { journal.entries[$0] }
    upsertEntry(window, app: state.app, place: place, percent: state.appliedPercent, zoomedFrame: actual, at: now)
    guard refreshPicture(of: key) else {
      // No picture: a zoomed window nobody can see is worse than a window
      // that is not zoomed. It goes back to where it was, and is tried again later.
      if let ahead, let index = entryIndex(pid: window.pid, window: window.id) { journal.entries[index] = ahead }
      unsettle(window, to: place.pre)
      return giveUp(until: later)
    }
    return true
  }

  /// Notes that a window could not follow its app's zoom, so that the next
  /// check leaves it alone until `until`, or until its size or the zoom changes.
  private func leave(_ window: WindowInfo, behind state: AppState, until: Date) {
    leftBehind[window.id] = LeftBehind(pid: window.pid, percent: state.appliedPercent, size: window.frame.size, until: until)
  }

  /// Undoes a settle that could not finish: the window goes back to where it
  /// was, and its entry says so.
  ///
  /// A window that was never zoomed loses its entry only when it is seen back
  /// at its place. A window that was at an older percentage keeps that entry,
  /// with its real frame. A window that does not arrive stays in the journal
  /// as unresolved, for the next restore.
  private func unsettle(_ window: WindowInfo, to pre: Placement) {
    guard let index = entryIndex(pid: window.pid, window: window.id) else { return }
    // The caller reports "not settled" and saves nothing: what is decided
    // here about the entry is written down here.
    defer {
      saveJournal()
      publish()
    }
    do {
      let back = try setFrame(pre.frame, window: window.id, pid: window.pid)
      guard RestorePlanner.framesMatch(back, pre.frame) else {
        journal.entries[index].state = .unresolved
        journal.entries[index].stateSince = ports.clock.now
        return
      }
    } catch WindowPortError.windowGone where !ports.windows.exists(window: window.id) {
      journal.entries.remove(at: index)
      return
    } catch {
      // Also "gone" for a window that is still there: it stays owed.
      journal.entries[index].state = .unresolved
      journal.entries[index].stateSince = ports.clock.now
      return
    }
    if pre.percent == ZoomSteps.base {
      journal.entries.remove(at: index)
    } else {
      journal.entries[index].preStep = nil
    }
  }

  /// Tells the presenter that a level's windows changed.
  ///
  /// - Returns: Whether the level's picture is shown; `false` when its
  ///   capture could not be started.
  private func refreshPicture(of key: LevelKey) -> Bool {
    publish()
    guard let level = snapshot.level(for: key) else { return true }
    return (try? ports.presentation.present(level: level, revealing: [])) != nil
  }

  private func upsertEntry(
    _ window: WindowInfo, app: AppIdentity, place: (onScreen: CGRect, display: RealDisplay, pre: Placement), percent: Int,
    zoomedFrame: CGRect?, at now: Date, preStep: Placement? = nil
  ) {
    var entry = JournalEntry(
      pid: app.pid, bundleID: app.bundleID, appName: app.name, windowNumber: window.id, title: window.title,
      realFrame: place.onScreen, realDisplayID: place.display.id, realDisplayUUID: place.display.uuid,
      relativeFrame: relative(place.onScreen, to: place.display), percent: percent, zoomedFrame: zoomedFrame,
      preStep: preStep, state: .active, stateSince: now, realDisplayBounds: place.display.bounds)
    if let index = entryIndex(pid: app.pid, window: window.id) {
      // Keep the frame the window had before it was first zoomed, when it did not move.
      if let known = journal.entries[index].zoomedFrame, RestorePlanner.framesMatch(known, window.frame) {
        entry.realFrame = journal.entries[index].realFrame
        entry.relativeFrame = journal.entries[index].relativeFrame
        // That frame belongs to the display as it was when the frame was recorded.
        entry.realDisplayBounds = journal.entries[index].realDisplayBounds
      }
      journal.entries[index] = entry
    } else {
      journal.entries.append(entry)
    }
  }

  /// Drops entries whose windows disappeared more than three seconds ago
  /// while their app kept running.
  private func expireClosingEntries() -> [EngineNotice] {
    let now = ports.clock.now
    let expired = journal.entries.filter { $0.state == .closing && now.timeIntervalSince($0.stateSince) >= Self.closingGrace }
    guard !expired.isEmpty else { return [] }
    // A window that is back is not dropped, whatever the clock says: the
    // look at its app that follows takes it in again. Dropped, its entry
    // would be gone with the frame it resets to, while the window sits on
    // its level. An app that does not answer keeps its entries too.
    var kept: Set<WindowKey> = []
    for pid in Set(expired.map(\.pid)) {
      guard let listed = try? ports.windows.windows(of: pid) else {
        kept.formUnion(expired.filter { $0.pid == pid }.map { WindowKey(pid: pid, window: $0.windowNumber) })
        continue
      }
      kept.formUnion(listed.map { WindowKey(pid: pid, window: $0.id) })
    }
    let before = journal.entries.count
    journal.entries.removeAll {
      $0.state == .closing && now.timeIntervalSince($0.stateSince) >= Self.closingGrace
        && !kept.contains(WindowKey(pid: $0.pid, window: $0.windowNumber))
        // Nor a window that is there again where its app does not list it:
        // on another desktop. Its entry is what a restore finds it by, and
        // its display must not go with the window on it.
        && !ports.windows.exists(window: $0.windowNumber)
    }
    if journal.entries.count != before {
      removeEmptyLevels()
      saveJournal()
      publish()
    }
    return []
  }

  /// An app ended. The entries of its zoomed windows become records for the
  /// correction at its next launch.
  ///
  /// - Parameters:
  ///   - endedBundle: Which bundle ended, when the caller knows it and the
  ///     process number may already have been reused.
  ///   - seen: Whether the end itself was reported (the event), and not found
  ///     out later by a restore. Only then is it known which other copies of
  ///     the app ran beside the one that ended (``ranBeside``).
  ///   - affectsRunningProcess: Whether pid-keyed live state belongs to the
  ///     ending process. It does not when the number is already reused.
  private func appDidTerminate(pid: Int32, bundleID endedBundle: String? = nil, seen: Bool = true, affectsRunningProcess: Bool = true, at now: Date) {
    // Which app the process was, asked before it is forgotten. A record of
    // an earlier run can carry the same process number for another app, so
    // the records alone do not say it.
    let ended = endedBundle ?? alive[pid]?.bundleID ?? journal.entries.first { $0.pid == pid && $0.state != .record }?.bundleID
    if affectsRunningProcess {
      alive[pid] = nil
      // What was lent to this process is over with it, and the records it
      // leaves now start without a loan, whatever an earlier process of the
      // same number left behind.
      lent = lent.filter { $0.key.pid != pid && $0.value.borrower.pid != pid }
      correctedInLaunch = correctedInLaunch.filter { $0.key.pid != pid }
      // A record that was bound to a window of this process is, from here on,
      // one that the process left behind, like the ones made below.
      bound = bound.filter { $0.pid != pid }
      for other in ranBeside.keys { ranBeside[other]?[pid] = nil }
    }
    // Whether this process itself leaves entries. Without one, its end says
    // nothing about an earlier process whose number it reused.
    let leavesEntries = journal.entries.contains { entryBelongsToEndedProcess($0, pid: pid, bundleID: ended) && $0.state != .record }
    makeRecords(ofEndedProcess: pid, bundleID: ended, at: now)
    // Records this process leaves, or entries a damaged journal may still
    // hide, make its end worth remembering. In particular a run whose
    // journal stayed unreachable can never adopt hidden entries later.
    let leavesRecords = journal.entries.contains { entryBelongsToEndedProcess($0, pid: pid, bundleID: ended) }
    let endKey = ended.map { EndedProcess(pid: pid, bundleID: $0) }
    let firstObservedEnd = endKey.map { ranBeside[$0] == nil } ?? true
    if seen, let ended, leavesEntries || (firstObservedEnd && leavesRecords) || damagedJournalPath != nil {
      var beside: [Int32: Bool] = [:]
      for (other, running) in alive where running.bundleID == ended {
        // Launched a moment ago: it may be the app coming back. Here from
        // the start, or for longer than a successor would be: a copy.
        beside[other] = running.since.map { now.timeIntervalSince($0) <= Self.successorWindow } ?? false
      }
      // A copy whose launch the engine never heard of is not in `alive` at
      // all — without this look it would pass for a new launch at the end.
      // One the system still shows is taken for a process that was there
      // (issue #34).
      for app in ports.apps.runningApps() where app.bundleID == ended && app.pid != pid && beside[app.pid] == nil {
        beside[app.pid] = alive[app.pid]?.since.map { now.timeIntervalSince($0) <= Self.successorWindow } ?? false
      }
      // Also when the damaged or unreachable journal hid this process's
      // entries: once repaired, they still need to know which copies were
      // already running at this end.
      if let endKey { ranBeside[endKey] = beside }
    }
    // What is known about ends whose records are all spent is of no use any
    // more. While the record is unreadable or damaged nobody knows whether
    // such records exist, so the facts are kept for the moment it is read.
    if !journalUnread, damagedJournalPath == nil {
      ranBeside = ranBeside.filter { gone, _ in
        journal.entries.contains { $0.pid == gone.pid && $0.bundleID == gone.bundleID && $0.state == .record }
      }
    }
    if affectsRunningProcess {
      apps[pid] = nil
      // A step whose picture was held back for further key presses: nobody
      // will show it now. Its stills go, and clicks where they were are no
      // longer held back. Left in place, they would swallow every click there
      // for the rest of the session.
      if heldReveals.removeValue(forKey: pid) != nil { ports.presentation.uncover() }
      covered[pid] = nil
      pendingRezoom[pid] = nil
      owedRezooms[pid] = nil
      placeOwed = placeOwed.filter { $0.pid != pid }
      leftBehind = leftBehind.filter { $0.value.pid != pid }
    }
    removeEmptyLevels()
    saveJournal()
    publish()
    if seen, let endKey { correctSuccessors(of: endKey) }
  }

  /// Gives the windows of an app's successor the real sizes that the process
  /// before it left, when they were taken in before that process was gone.
  ///
  /// An app can start its successor before it is gone itself. The successor
  /// opens its windows with the sizes that were saved, the shrunken ones, and
  /// no record says so yet: they are zoomed from those sizes. Once the old
  /// process has ended and left its records, a window that came with the
  /// size a record says was saved is the window coming back. It gets its real
  /// frame on record, and is placed anew at its app's percentage.
  ///
  /// The record is only lent, as it is to a window that was not zoomed yet
  /// (``isOnlyLent(_:to:)``): the process may as well be a second copy. A window
  /// that the user resized since has another size and is left alone.
  ///
  /// Called when the end of a process was reported (``appDidTerminate(pid:seen:)``).
  private func correctSuccessors(of ended: EndedProcess) {
    for (pid, isYoung) in ranBeside[ended] ?? [:] where isYoung {
      guard let state = apps[pid] else { continue }
      let records = journal.entries.filter { $0.pid == ended.pid && $0.bundleID == ended.bundleID && isRecord($0, for: state.app) }
      // The windows as they came: with the size they were zoomed from.
      let asTheyCame = journal.entries.filter { $0.pid == pid && $0.bundleID == ended.bundleID && $0.state == .active && $0.percent > ZoomSteps.base }.map {
        WindowInfo(id: $0.windowNumber, pid: pid, title: $0.title, frame: $0.realFrame)
      }
      let corrections = RestorePlanner.relaunchCorrections(records: records, windows: asTheyCame, isBound: isBound)
      guard !corrections.isEmpty else { continue }
      let displays = ports.displays.realDisplays()
      for correction in corrections {
        guard let index = entryIndex(pid: pid, window: correction.window.id) else { continue }
        let recordKey = WindowKey(pid: correction.record.pid, window: correction.record.windowNumber)
        lent[recordKey] = Loan(borrower: WindowKey(pid: pid, window: correction.window.id))
        let real = CGRect(origin: correction.origin ?? correction.window.frame.origin, size: correction.size)
        journal.entries[index].realFrame = real
        if let display = displays.first(where: { $0.id == journal.entries[index].realDisplayID }) {
          journal.entries[index].relativeFrame = relative(real, to: display)
        }
      }
      saveJournal()
      // The step that the app has, once more, from the real sizes. When it
      // cannot be made, the windows keep their places and the reset gives
      // them their real frames all the same.
      _ = zoom(state.app, to: state.requestedStep, repeatIsNoOp: false)
    }
  }

  /// Turns what a process that ended leaves zoomed into records of the sizes
  /// its windows had. Every entry that is not such a record is spent: its
  /// window went with the process.
  ///
  /// Called when the process's end is told, and when a repaired journal is
  /// taken over whose writer ended without a word (``damagedJournalIsAside()``).
  private func makeRecords(ofEndedProcess pid: Int32, bundleID: String?, at now: Date) {
    var ordinal: Int?
    for index in journal.entries.indices
    where entryBelongsToEndedProcess(journal.entries[index], pid: pid, bundleID: bundleID)
      && journal.entries[index].state != .record
    {
      if journal.entries[index].percent > ZoomSteps.base && journal.entries[index].zoomedFrame != nil {
        if ordinal == nil {
          ordinal = journal.nextEndOrdinal
          journal.nextEndOrdinal += 1
        }
        journal.entries[index].state = .record
        journal.entries[index].stateSince = now
        journal.entries[index].endOrdinal = ordinal
        journal.entries[index].preStep = nil
      }
    }
    journal.entries.removeAll { entryBelongsToEndedProcess($0, pid: pid, bundleID: bundleID) && $0.state != .record }
  }

  /// Whether an entry can belong to the process that ended. A missing bundle
  /// in an old entry cannot exclude it; a different known bundle always does.
  private func entryBelongsToEndedProcess(_ entry: JournalEntry, pid: Int32, bundleID: String?) -> Bool {
    guard entry.pid == pid else { return false }
    guard let bundleID else { return true }
    return entry.bundleID == bundleID || entry.bundleID.isEmpty
  }

  /// Zooms launched apps once they have a window, and ends the wait for
  /// windows that did not come back.
  ///
  /// The corrections of ``correctRelaunchedApps()`` come first, in the same
  /// reaction to an event: a window has its real size before it is zoomed.
  private func servePendingRezooms() -> [EngineNotice] {
    triedByALaunch = []
    guard !paused else { return [] }
    var notices: [EngineNotice] = []
    let now = ports.clock.now
    var changed = false
    for (pid, relaunch) in pendingRezoom {
      let owesSizes = hasRecords(of: relaunch.app)
      if now.timeIntervalSince(relaunch.since) > Self.rezoomPatience {
        // A window that is not back by now is not waited for: its record is
        // spent. A window that is back and has not taken its real size is
        // another matter: its record stays, and the size is given back
        // before the app is zoomed the next time (``correctAfterRelaunch(_:)``).
        // And an app that never answered in all that time was never looked
        // at: its windows may be there with the sizes it saved, so its
        // records stay as well, for the look before its next zoom.
        if owesSizes, relaunch.looked {
          // A visible window that is bound to its record is still being
          // retried: while it owes its size, late windows keep their records,
          // so none of them is zoomed from the size its app saved. A bound
          // window that is minimized or otherwise out of reach keeps only its
          // own record; it must not preserve windows that never came back.
          let answer = try? ports.windows.windows(of: relaunch.app.pid)
          if let answer {
            // This fresh look can be the first one to hold a returning window. Spend its record only after it was offered back.
            _ = correct(answer, of: relaunch.app, placing: false)
          }
          // Only a fresh successful look is evidence of which windows are back.
          // An app is not required to send a notice for every window it creates.
          let listed = answer
          let keepsUnclaimed =
            listed == nil
            || journal.entries.contains { entry in
              guard entry.state == .record, entry.pid == relaunch.app.pid else { return false }
              // A restart loses the in-memory binding, but the record itself was
              // rewritten to this process and window when the binding was made.
              let key = WindowKey(pid: entry.pid, window: entry.windowNumber)
              guard bound.contains(key) || listed?.contains(where: { $0.id == entry.windowNumber }) == true else { return false }
              return listed?.first(where: { $0.id == entry.windowNumber })?.isZoomable == true
            }
          journal.entries.removeAll { entry in
            guard maySpend(entry, for: relaunch.app) else { return false }
            let key = WindowKey(pid: entry.pid, window: entry.windowNumber)
            let isBound =
              entry.pid == relaunch.app.pid
              && (bound.contains(key) || listed?.contains(where: { $0.id == entry.windowNumber }) == true)
            if isBound { return !ports.windows.exists(window: entry.windowNumber) }
            // A window absent from the fresh listing can be on another desktop.
            // One that is listed but claims no record is spent as before.
            let isListed = listed?.contains(where: { $0.id == entry.windowNumber }) == true
            if !isListed, ports.windows.exists(window: entry.windowNumber) { return false }
            return !keepsUnclaimed
          }
          saveJournal()
        }
        pendingRezoom[pid] = nil
        changed = true
        // The app the tool found running without a window: its remembered
        // zoom is on from here, so that a window it opens later is zoomed.
        // That is what the start did for it before its records were given
        // this wait. Not while a size is still owed.
        let step = settings.step(for: relaunch.app.bundleID)
        if relaunch.zoomsWhenTheWaitEnds, !relaunch.served, !relaunch.sizeOwed, step > ZoomSteps.base, apps[pid] == nil {
          triedByALaunch.insert(pid)
          switch zoom(relaunch.app, to: step) {
          case .success(let outcome):
            notices.append(.rezoomed(outcome))
            // What the app was owed is over: a picture that fails later must
            // not be followed by a zoom that was refused before. The tool can
            // see a process at its start before the process's launch is told,
            // so the two can be there for one process.
            owedRezooms[pid] = nil
          case .failure(let failure) where !Self.isPassing(failure):
            // So is a refusal that a retry would meet again: a wake while the
            // event tap was off can have made the app owed meanwhile.
            owedRezooms[pid] = nil
          case .failure:
            break
          }
        }
        continue
      }
      if relaunch.served {
        // Zoomed already. Only the records of windows that are not back yet keep the app here.
        if !owesSizes {
          pendingRezoom[pid] = nil
          changed = true
        }
        continue
      }
      guard let windows = try? ports.windows.windows(of: pid), windows.contains(where: \.isZoomable) else { continue }
      // Its real size first (see ``correctRelaunchedApps()``); the next check looks again.
      guard !relaunch.sizeOwed else { continue }
      let step = settings.step(for: relaunch.app.bundleID)
      if step > ZoomSteps.base {
        switch zoom(relaunch.app, to: step) {
        case .success(let outcome):
          notices.append(.rezoomed(outcome))
          // What the app was owed is over (see below).
          owedRezooms[pid] = nil
        case .failure(let failure):
          // The zoom looked before the correction above could, and found a
          // window still at its saved size. That is the wait's own work, not
          // a refusal of the zoom: correct it at the next check, then try again.
          if failure.code == .sizeStillOwed {
            pendingRezoom[pid]?.sizeOwed = true
            continue
          }
          // A try that left a window away ends the wait, as a retry that left
          // one away ends what is owed: the window comes first, not the zoom.
          if let report = failure.restore, !report.isComplete {
            notices.append(.failure(failure))
          } else if Self.isPassing(failure) {
            // The launch stays unserved, and the next check tries again, until
            // the wait for the launch ends. Counted as served, the remembered
            // zoom would be lost for this run of the app.
            continue
          }
          // A reason that the next check would meet again. So would a retry
          // of the zoom refused at the tool's start: it ends too, rather than
          // move the windows out and back once more for nothing.
          owedRezooms[pid] = nil
        }
      }
      if hasRecords(of: relaunch.app) { pendingRezoom[pid]?.served = true } else { pendingRezoom[pid] = nil }
      changed = true
    }
    // The periodic check runs for as long as a launch is looked at.
    if changed { publish() }
    return notices
  }

  /// Whether the journal holds records of windows that this process's app
  /// left shrunken, and that this process can be the launch they wait for.
  private func hasRecords(of app: AppIdentity) -> Bool {
    journal.entries.contains { isRecord($0, for: app) }
  }

  /// Whether an entry is a record that a process's windows can be waited
  /// for by: a record of its app, left by a process that this one can be
  /// the next launch of.
  ///
  /// Not a record that is bound to a window of another running copy, and
  /// not one left by a process beside which this one had been running for
  /// a while (``ranBeside``): two copies of one app have one bundle id, and
  /// a copy would otherwise match its windows against the other copy's
  /// records. A process that was launched a moment before the other one
  /// ended may be the app coming back, and gets its sizes. A record of
  /// unknown origin (read from the journal file, or of a process that a
  /// restore found gone) is every copy's, as it was before.
  ///
  /// Every place that gives sizes back asks here; a place that drops
  /// records nobody claimed asks ``maySpend(_:for:)``.
  private func isRecord(_ entry: JournalEntry, for app: AppIdentity) -> Bool {
    guard entry.state == .record, entry.bundleID == app.bundleID else { return false }
    // Bound to a window of this very process, or left by a process whose number this one got.
    if entry.pid == app.pid { return true }
    let key = WindowKey(pid: entry.pid, window: entry.windowNumber)
    if bound.contains(key) { return false }
    // Already lent to this process. Only the same process can match it again,
    // and only while its bounded retry is not spent; another process may still
    // be the launch the record waits for.
    if let loan = lent[key], loan.borrower.pid == app.pid { return loan.attempts < Loan.maximumAttempts }
    // Not running at that end: launched since. Running then: only one that had just been launched.
    return ranBeside[EndedProcess(pid: entry.pid, bundleID: entry.bundleID)]?[app.pid] ?? true
  }

  /// Whether a record is bound to a window of a running process: one that
  /// did not take its size (see ``correct(_:of:placing:)``). Not every record
  /// with the number of a running process: the process can have got the
  /// number its predecessor had.
  private func isBound(_ entry: JournalEntry) -> Bool {
    bound.contains(WindowKey(pid: entry.pid, window: entry.windowNumber))
  }

  /// Takes the records that carry the number of a running process of their
  /// app for records that are bound to its windows, in a journal that was read
  /// from its file: a record is made when a process ends, and only binding it
  /// gives it the number of one that runs.
  private func bindRecordsOfRunningProcesses() {
    let running = ports.apps.runningApps()
    for entry in journal.entries where entry.state == .record && running.contains(where: { $0.pid == entry.pid && $0.bundleID == entry.bundleID }) {
      bound.insert(WindowKey(pid: entry.pid, window: entry.windowNumber))
    }
  }

  /// Whether a record is only lent to a process: the process was running
  /// when the record's process ended, so nobody knows whether it is the app
  /// coming back or a second copy.
  ///
  /// Such a process never takes a record away. It does not drop one that
  /// none of its windows claimed (``maySpend(_:for:)``), and one that a
  /// window of it did claim is neither spent nor bound to that window
  /// (``correct(_:of:placing:)``): the app that really comes back would find
  /// nothing, and keep its shrunken window for good.
  private func isOnlyLent(_ entry: JournalEntry, to app: AppIdentity) -> Bool {
    entry.pid != app.pid && ranBeside[EndedProcess(pid: entry.pid, bundleID: entry.bundleID)]?[app.pid] != nil
  }

  /// Whether a process may drop a record that none of its windows claimed:
  /// "every window it has is there, so the record is spent".
  ///
  /// Only a process that was not running when the record's process ended.
  /// One that was may be a second copy, however short it had been running,
  /// and the records it drops are the ones the app that comes back needs:
  /// that app would keep its shrunken windows for good. A record that such
  /// a process leaves unclaimed stays until that process ends or the tool
  /// is started again: the next process of the app is then the one that
  /// spends it.
  ///
  /// Called when the wait for a launch ends and before a zoom
  /// (``servePendingRezooms()``, ``correctAfterRelaunch(_:)``).
  private func maySpend(_ entry: JournalEntry, for app: AppIdentity) -> Bool {
    isRecord(entry, for: app) && !isOnlyLent(entry, to: app)
  }

  /// Gives the windows of apps that were launched a moment ago their real
  /// size back (decision R28), before anything else looks at them.
  ///
  /// An app brings its windows back one after another. Each window is
  /// corrected at the first check that sees it, and only its own record is
  /// spent: the records of windows that are not back yet wait for them, until
  /// the patience for the launch ends. A window that was taken in before its
  /// correction would be zoomed from its shrunken size, and shrink once more
  /// at every relaunch.
  private func correctRelaunchedApps() {
    guard !paused else { return }
    for (pid, relaunch) in pendingRezoom where hasRecords(of: relaunch.app) {
      // An app that does not answer keeps its records for the next check.
      guard let windows = try? ports.windows.windows(of: pid) else { continue }
      pendingRezoom[pid]?.looked = true
      // Only the first answered look gives a place back: later, one window and one
      // record can be what is left of a pair of look-alikes, and would only
      // seem to belong together (decision R28).
      let correction = correct(windows, of: relaunch.app, placing: !relaunch.placesOffered)
      pendingRezoom[pid]?.placesOffered = true
      // A window that is there and did not take its real size is not zoomed
      // yet: zoomed from its shrunken size, it would keep that size for good.
      // An empty match is not "the size is taken": minimized and otherwise
      // hidden windows cannot be asked, and a window on another desktop is
      // not listed at all. A minimized window is listed and can be asked.
      // Only a window the window server no longer has is
      // closed; one that is listed and simply matches no record is no longer
      // owed its size.
      if correction.matched {
        pendingRezoom[pid]?.sizeOwed = !correction.everySizeTaken
      } else if relaunch.sizeOwed {
        let records = journal.entries.filter { isRecord($0, for: relaunch.app) }
        let outOfReach = records.contains { record in
          guard record.pid == pid, record.windowNumber != 0 else { return false }
          if let listed = windows.first(where: { $0.id == record.windowNumber }) {
            return !listed.isZoomable
          }
          return ports.windows.exists(window: record.windowNumber)
        }
        pendingRezoom[pid]?.sizeOwed = outOfReach
      }
    }
  }

  /// Gives a running app's windows their real size back before the app is
  /// zoomed again, then drops its records (decisions R2 and R28).
  ///
  /// For an app that has been running for a while: every window it has is
  /// there, so a record that matches none is spent. An app that was launched
  /// a moment ago keeps the records of windows that are not back yet.
  ///
  /// - Returns: Whether the app may be zoomed now. Not when a window is
  ///   there and did not take its real size (its record stays), and not
  ///   when the app did not say which windows it has.
  @discardableResult
  private func correctAfterRelaunch(_ app: AppIdentity) -> RelaunchCorrection {
    guard hasRecords(of: app) else { return .done }
    // An app that does not answer keeps its records for the next look.
    let windows: [WindowInfo]
    do {
      windows = try ports.windows.windows(of: app.pid)
    } catch {
      return .noAnswer(error)
    }
    let correction = correct(windows, of: app, placing: true)
    // A bound window on another desktop is absent from this listing although
    // the window server still has it. It is not corrected, and its record is
    // not evidence of a closed window.
    let boundOutOfReach = journal.entries.contains { entry in
      guard entry.state == .record, entry.pid == app.pid, bound.contains(WindowKey(pid: entry.pid, window: entry.windowNumber))
      else { return false }
      if windows.contains(where: { $0.id == entry.windowNumber }) { return false }
      return ports.windows.exists(window: entry.windowNumber)
    }
    guard !boundOutOfReach else { return .sizeOwed }
    // A window that is there and refused its real size keeps its record.
    guard correction.everySizeTaken else { return .sizeOwed }
    guard pendingRezoom[app.pid] == nil else { return .done }
    journal.entries.removeAll { entry in
      guard maySpend(entry, for: app) else { return false }
      // A window absent from this listing can be on another desktop. One that
      // is listed but claims no record is spent as before.
      if !windows.contains(where: { $0.id == entry.windowNumber }), ports.windows.exists(window: entry.windowNumber) { return false }
      // A bound window that is listed but cannot be corrected, as one in full
      // screen, is no evidence that its record is spent. Leaving full screen
      // would otherwise expose the shrunken size with no real size on record.
      // The same identity evidence survives a restart: a bound record was
      // rewritten to the process and window it was bound to.
      if entry.pid == app.pid, let listed = windows.first(where: { $0.id == entry.windowNumber }), !listed.isCorrectable {
        return false
      }
      return true
    }
    saveJournal()
    return .done
  }

  /// What ``correctAfterRelaunch(_:)`` found.
  private enum RelaunchCorrection {
    /// Nothing is owed any more.
    case done
    /// A window is there and has not taken its real size.
    case sizeOwed
    /// The app did not say which windows it has.
    case noAnswer(Error)
  }

  /// Applies the corrections that match an app's windows, and spends the
  /// records that were used.
  ///
  /// - Parameters:
  ///   - windows: The app's windows now.
  ///   - app: The relaunched app.
  ///   - placing: Whether a window that matches exactly one record also gets
  ///     its real place back.
  /// - Returns: Whether a window matched a record, and whether every such
  ///   window took its real size. A record is spent only then; one whose
  ///   window refused stays for the next look.
  private func correct(_ windows: [WindowInfo], of app: AppIdentity, placing: Bool) -> (matched: Bool, everySizeTaken: Bool) {
    // A bound window whose size no longer matches what it was left with was
    // resized outside the correction. That size is the user's choice: keeping
    // the old record would restore a size the user superseded.
    var cancelled: [(record: JournalEntry, key: WindowKey)] = []
    for record in journal.entries.filter({ isRecord($0, for: app) }) where isBound(record) {
      let key = WindowKey(pid: record.pid, window: record.windowNumber)
      guard record.pid == app.pid,
        let window = windows.first(where: { $0.pid == app.pid && $0.id == record.windowNumber }),
        window.isCorrectable,
        !RestorePlanner.sizeMatchesRecord(window.frame.size, record: record)
      else { continue }
      cancelled.append((record, key))
    }
    for (record, key) in cancelled {
      journal.entries.removeAll { $0.state == .record && $0 == record }
      bound.remove(key)
      placeOwed.remove(key)
    }
    let records = journal.entries.filter { isRecord($0, for: app) }
    // A window the tool tracks has its size from the tool, not from what the app saved.
    let untracked = windows.filter { window in
      window.isCorrectable && !journal.entries.contains { $0.pid == window.pid && $0.windowNumber == window.id && $0.state != .record }
    }
    let corrections = RestorePlanner.relaunchCorrections(records: records, windows: untracked, isBound: isBound)
    guard !corrections.isEmpty else { return (matched: false, everySizeTaken: true) }
    var everySizeTaken = true
    let screens = ports.displays.realDisplays().map(\.bounds)
    // Whether a frame can be reached on a display that is connected now: a
    // piece of its title bar, 80 points wide, is on one. A place on a
    // display that is gone would put the window where nothing shows it,
    // with its record spent. The middle of the frame is not asked for: a
    // window that hung half over the edge of its display belongs there.
    func isOnScreen(_ origin: CGPoint, _ size: CGSize) -> Bool {
      let titleBar = CGRect(x: origin.x, y: origin.y, width: size.width, height: 30)
      return screens.contains { screen in
        let reachable = screen.intersection(titleBar)
        return !reachable.isNull && reachable.width >= 80 && reachable.height >= 20
      }
    }
    for correction in corrections {
      let key = WindowKey(pid: app.pid, window: correction.window.id)
      // A record that is only lent stays as it is, whatever the window does
      // with the size. Its loan belongs to this one borrower window: a second
      // look-alike record must not grow the same window again.
      let onLoan = isOnlyLent(correction.record, to: app)
      let recordKey = WindowKey(pid: correction.record.pid, window: correction.record.windowNumber)
      // One window is corrected with one record in a launch. A later record
      // whose shrunken size is the size this correction gives it must not grow it again.
      if let corrected = correctedInLaunch[key], corrected != recordKey { continue }
      if onLoan {
        if var existing = lent[recordKey] {
          guard existing.borrower == key, existing.attempts < Loan.maximumAttempts else { continue }
          existing.attempts += 1
          lent[recordKey] = existing
        } else {
          guard !lent.values.contains(where: { $0.borrower == key }) else { continue }
          lent[recordKey] = Loan(borrower: key, attempts: 1)
        }
      }
      var place = placing ? correction.origin : nil
      // A record that is bound to its window comes without a place: the
      // planner cannot know whether the first try was allowed one. It was
      // when the window is noted as owing its place, and the place is given
      // as long as the window is still where it was left. A window that
      // somebody moved since stays where it was put.
      let isBound = correction.record.pid == app.pid && correction.record.windowNumber == correction.window.id
      if isBound, placeOwed.contains(key), let left = correction.record.zoomedFrame {
        if RestorePlanner.framesMatch(correction.window.frame, left) {
          place = correction.record.realFrame.origin
        } else {
          // Somebody moved it. The place is no longer owed, also not at a
          // later try, when the frame on record is the one it was moved to.
          placeOwed.remove(key)
        }
      }
      if let wanted = place, !isOnScreen(wanted, correction.size) { place = nil }
      let origin = place ?? correction.window.frame.origin
      let taken = try? setFrame(CGRect(origin: origin, size: correction.size), window: correction.window.id, pid: app.pid)
      guard let taken, RestorePlanner.sizesMatch(taken.size, correction.size) else {
        // On loan: nothing is owed to a window that may be a copy's, and
        // the record is not made this window's.
        if onLoan { continue }
        everySizeTaken = false
        // The record is bound to this window from here on: it names the
        // window of this run and the frame the window was left with. The
        // next look tries this very window again, whatever else has that
        // size or title by then, and leaves it alone once somebody has
        // given it another size (see ``RestorePlanner/relaunchCorrections(records:windows:)``).
        // Without this a window that took a part of its size would lose its
        // record, and the part would pass for the real size.
        if let index = journal.entries.firstIndex(where: { $0.state == .record && $0 == correction.record }) {
          // The frame as the app reports it now, or the one it was listed
          // with when it did not answer.
          journal.entries[index].zoomedFrame = taken ?? correction.window.frame
          journal.entries[index].zoomedFrameUncertaintyLimit = nil
          // A window whose number could not be read cannot be named.
          if correction.window.id != 0 {
            journal.entries[index].pid = app.pid
            journal.entries[index].windowNumber = correction.window.id
            bound.insert(key)
            if place != nil { placeOwed.insert(key) }
          }
        }
        continue
      }
      placeOwed.remove(key)
      bound.remove(key)
      correctedInLaunch[key] = recordKey
      // On loan: the record waits on for the launch it may be meant for. The
      // borrower keeps only this loan, also now that its size was taken.
      if onLoan { continue }
      if let index = journal.entries.firstIndex(where: { $0.state == .record && $0 == correction.record }) {
        journal.entries.remove(at: index)
      }
    }
    saveJournal()
    return (matched: true, everySizeTaken: everySizeTaken)
  }

  // MARK: Helpers

  /// The levels of a display that stay in use when this app leaves them.
  private func levelsKept(on display: RealDisplay, without app: AppIdentity, moving windows: Set<WindowID>) -> [Int] {
    levels.keys.filter { $0.realDisplayID == display.id }.map(\.percent).filter { percent in
      journal.entries.contains {
        $0.state != .record && $0.realDisplayID == display.id && $0.percent == percent
          && !($0.pid == app.pid && windows.contains($0.windowNumber))
      }
    }
  }

  /// Whether one more level at `percent` may be made on `display`: a level
  /// that already exists costs nothing more, and one corner of every display
  /// stays spare for the moment a step needs two displays. The one rule of
  /// every path that makes a level — the step's (``capacityFailure``) and
  /// the following window's (``settle``): without it a window that follows
  /// its app's zoom would take the spare corner a step is kept for (the
  /// spare-corner finding of #30).
  private func hasRoomForLevel(on display: RealDisplay, percent: Int, app: AppIdentity, moving: Set<WindowID>) -> Bool {
    if levels[LevelKey(realDisplayID: display.id, percent: percent)] != nil { return true }
    let kept = levelsKept(on: display, without: app, moving: moving)
    let room = max(1, ports.displays.levelCapacity(on: display) - 1)
    return kept.count + 1 <= room
  }

  /// Refuses a step that would need more levels than a display has room for.
  ///
  /// - Returns: MS2006, or `nil` when there is room.
  private func capacityFailure(for members: [Member], app: AppIdentity, percent: Int) -> MSFailure? {
    let moving = Set(members.map(\.info.id))
    var seen: Set<UInt32> = []
    for display in members.map(\.display) where seen.insert(display.id).inserted {
      if !hasRoomForLevel(on: display, percent: percent, app: app, moving: moving) {
        let kept = levelsKept(on: display, without: app, moving: moving)
        return tooManyLevels(app, percent: percent, display: display, kept: kept)
      }
    }
    return nil
  }

  private func tooManyLevels(_ app: AppIdentity, percent: Int, display: RealDisplay, kept: [Int]? = nil, room: Int? = nil) -> MSFailure {
    let inUse = kept ?? levels.keys.filter { $0.realDisplayID == display.id }.map(\.percent)
    let space = room ?? max(1, ports.displays.levelCapacity(on: display) - 1)
    return MSFailure(
      .tooManyLevels, what: Strings.Failures.tooManyLevels(app, percent: percent, inUse: inUse, room: space),
      // The command takes steps only, and joins a level only at its own
      // percentage: a fitted level (148) cannot be asked for, and asking for
      // its step (150) would need a level of its own. So a step that is in
      // use is named, and without one only the reset.
      fix: inUse.filter(ZoomSteps.contains).max().map { Strings.Failures.useLevelInUse(app.bundleID, percent: $0) }
        ?? Strings.Failures.resetAnotherApp)
  }

  /// The percentage the remembered smallest sizes allow, when they rule out
  /// the one that was asked for, with the windows and sizes that say so.
  ///
  /// The pass at that percentage asks each of those windows for less than
  /// the size it once refused (``place(_:app:percent:asking:)``), and the
  /// step stays there only when they refuse again
  /// (``HintedFit/holds(in:)``): the memory alone decides nothing.
  ///
  /// Called by ``zoom(_:to:repeatIsNoOp:retrying:)`` before the first pass.
  ///
  /// - Parameters:
  ///   - members: The windows of the step.
  ///   - percent: The percentage that was asked for.
  ///   - previous: The percentage the app has now. A hint at or below it is
  ///     no gain, and one below the first step is none either.
  private func hintedFit(_ members: [Member], percent: Int, above previous: Int) -> HintedFit? {
    /// One remembered size on one axis, and the largest percentage it allows.
    struct Limit {
      let window: WindowID
      let isWidth: Bool
      let percent: Int
      let refused: CGFloat
      /// What the level that was asked for offers on this axis.
      let offer: CGFloat
    }
    var found: [Limit] = []
    for member in members {
      guard let hint = sizeHints[member.info.id] else { continue }
      let usable = member.display.usable.size
      let virtual = LevelGeometry.virtualUsableSize(forRealUsable: usable, percent: percent)
      if hint.width > virtual.width {
        let allowed = FitPlanner.largestPercent(minimumSize: hint, bindsWidth: true, bindsHeight: false, realUsable: usable, atMost: percent)
        found.append(Limit(window: member.info.id, isWidth: true, percent: allowed, refused: hint.width, offer: virtual.width))
      }
      if hint.height > virtual.height {
        let allowed = FitPlanner.largestPercent(minimumSize: hint, bindsWidth: false, bindsHeight: true, realUsable: usable, atMost: percent)
        found.append(Limit(window: member.info.id, isWidth: false, percent: allowed, refused: hint.height, offer: virtual.height))
      }
    }
    guard let fitted = found.map(\.percent).min(), fitted < percent, fitted > previous, fitted >= ZoomSteps.all[1] else { return nil }
    var limits: [WindowID: CGSize] = [:]
    var offers: [WindowID: CGSize] = [:]
    // Only the sizes that set the percentage: a window with room to spare there says nothing about it.
    for limit in found where limit.percent == fitted {
      if limit.isWidth {
        limits[limit.window, default: .zero].width = limit.refused
        offers[limit.window, default: .zero].width = limit.offer
      } else {
        limits[limit.window, default: .zero].height = limit.refused
        offers[limit.window, default: .zero].height = limit.offer
      }
    }
    return HintedFit(percent: fitted, limits: limits, offers: offers)
  }

  /// Where a window is on screen, on which real display, and its placement.
  private func locate(_ window: WindowInfo, displays: [RealDisplay]) -> (onScreen: CGRect, display: RealDisplay, pre: Placement) {
    let center = RestorePlanner.center(of: window.frame)
    let entry = journal.entries.first { $0.pid == window.pid && $0.windowNumber == window.id && $0.state != .record }

    // Tracked and still on its level's display.
    if let entry, entry.percent > ZoomSteps.base, let zoomed = entry.zoomedFrame,
      let record = levels[LevelKey(realDisplayID: entry.realDisplayID, percent: entry.percent)],
      record.geometry.virtualBounds.contains(center)
    {
      let onScreen = RestorePlanner.framesMatch(window.frame, zoomed) ? entry.realFrame : record.geometry.toReal(window.frame)
      let display = displays.first { $0.id == entry.realDisplayID } ?? self.display(for: onScreen, in: displays)
      return (onScreen, display, Placement(percent: entry.percent, frame: window.frame))
    }
    // Tracked, but no longer on its level's display. Only the system can put
    // it there: the display itself is off screen, so the user cannot drag a
    // window away from it. The frame it takes here is still its shrunken one,
    // never the real frame a later restore belongs to.
    if let entry, entry.percent > ZoomSteps.base, let zoomed = entry.zoomedFrame {
      // The system can put the window back with its shrunken size. A different
      // size is the user's own resize and replaces the frame the record knew.
      let kept = RestorePlanner.sizesMatch(window.frame.size, zoomed.size)
      let target = RestorePlanner.target(for: entry, currentFrame: window.frame, geometry: nil, displays: displays)
      // A size somebody chose while the window sits on another level is still
      // in that display's coordinates. Mapped as a real frame it would reset
      // far off screen; its picture's place is the real frame it stands for.
      let onAnotherLevel = levels.values.first { $0.geometry.virtualBounds.contains(center) }
      let chosen = onAnotherLevel?.geometry.toReal(window.frame) ?? window.frame
      let onScreen = kept ? target.frame : chosen
      let home =
        displays.first { !entry.realDisplayUUID.isEmpty && $0.uuid == entry.realDisplayUUID }
        ?? displays.first { entry.realDisplayUUID.isEmpty && $0.id == entry.realDisplayID }
      // A size the user chose belongs where the window is now. A size the
      // system kept belongs on its own display while that display exists;
      // with the display gone, RestorePlanner has moved it onto a survivor.
      let display = kept ? (home ?? self.display(for: onScreen, in: displays)) : self.display(for: onScreen, in: displays)
      return (onScreen, display, Placement(percent: entry.percent, frame: window.frame))
    }
    // Not tracked, but the app opened it on a level's display.
    if let record = levels.values.first(where: { $0.geometry.virtualBounds.contains(center) }) {
      let onScreen = record.geometry.toReal(window.frame)
      let display = displays.first { $0.id == record.realDisplayID } ?? self.display(for: onScreen, in: displays)
      return (onScreen, display, Placement(percent: record.percent, frame: window.frame))
    }
    // On a real display.
    return (window.frame, display(for: window.frame, in: displays), Placement(percent: ZoomSteps.base, frame: window.frame))
  }

  /// The real display a frame is on: the one holding its centre, else the main one.
  private func display(for frame: CGRect, in displays: [RealDisplay]) -> RealDisplay {
    let center = RestorePlanner.center(of: frame)
    return displays.first { $0.bounds.contains(center) } ?? displays.first(where: \.isMain) ?? displays[0]
  }

  private func relative(_ frame: CGRect, to display: RealDisplay) -> CGRect {
    CGRect(x: frame.minX - display.usable.minX, y: frame.minY - display.usable.minY, width: frame.width, height: frame.height)
  }

  private func entryIndex(pid: Int32, window: WindowID) -> Int? {
    journal.entries.firstIndex { $0.pid == pid && $0.windowNumber == window && $0.state != .record }
  }

  private func remember(_ app: AppIdentity, step: Int) {
    // The choice is the user's even while its file cannot be read: keep it
    // until it can be applied to what the file really holds. Only the latest
    // step of one app is replayed; every earlier one is superseded.
    pendingSettingsEdits.removeAll {
      if case .rememberedStep(let bundleID, _, _) = $0 { return bundleID == app.bundleID }
      return false
    }
    pendingSettingsEdits.append(.rememberedStep(bundleID: app.bundleID, name: app.name, step: step))
    saveSettings()
  }

  /// Whether nothing unreadable is at the journal's path any more.
  ///
  /// A damaged journal is moved aside when the engine starts. When that
  /// failed, the file is still where the next record would go, and it is the
  /// only record of windows that are away: a write over it would lose them
  /// for good. So nothing is written and no zoom starts until the file is
  /// out of the way. Whenever something wants to write, the file is read
  /// again, because somebody may have repaired or removed it, and only a file
  /// that still cannot be read is moved aside.
  /// Called by ``zoom(_:to:repeatIsNoOp:retrying:)``, ``saveJournal()`` and every restore.
  private func damagedJournalIsAside() -> Bool {
    guard damagedJournalPath != nil else { return true }
    // Somebody removed the file, or repaired it: then it can be read, and
    // what it holds is taken over. Nothing was recorded in the meantime.
    // This comes first: moving the file aside would take a repaired record
    // out of reach again.
    let reachable = ports.journal.folderIsReachable
    let readable = try? ports.journal.load()
    // "No file" says nothing of a folder that is gone: the damaged file is on
    // the volume, and comes back with it. Asked before and after the read, as
    // in ``journalFileIsCurrent()``: a read during which the volume came back
    // found no file on the folder above it. One that found a record did read
    // the file, as at the start.
    let held = reachable && ports.journal.folderIsReachable
    guard held || (readable ?? Journal()) != Journal() else { return false }
    if let readable {
      journal = readable
      journalOnFile = readable
      ports.journal.noteLastReadAsAdopted()
      for record in journal.levels { levels[record.key] = record }
      // The record comes from a run that ended without a word. A process it
      // still names as zoomed, and that is not running as that app any more,
      // ended meanwhile: what it leaves is a saved size, not a window to put
      // back. Made records here, the entries can correct the app's next
      // launch; left active, a retry would take the shrunken size the app
      // saved for the real one.
      let running = ports.apps.runningApps()
      var distinctEnds: [EndedProcess] = []
      for entry in journal.entries where entry.state != .record {
        let end = EndedProcess(pid: entry.pid, bundleID: entry.bundleID)
        if !distinctEnds.contains(end) { distinctEnds.append(end) }
      }
      let endedProcesses = distinctEnds.filter { end in
        !running.contains {
          $0.pid == end.pid && ($0.bundleID == end.bundleID || end.bundleID.isEmpty)
        }
      }
      for end in endedProcesses {
        // Nobody saw this process end, so nobody knows whether a running
        // process of its app is the relaunch or a copy that was there all
        // along. Lend the records to it once, but never let it spend them.
        let candidates = running.filter { $0.bundleID == end.bundleID && $0.pid != end.pid }
        // One running process is taken for the relaunch, as unknown records
        // always were: without a second copy there is no ownership conflict
        // to protect against, and lending it only once would keep the common
        // relaunch from its real size. With several copies nobody knows
        // which is which, so they are lent the records but cannot spend them.
        // Only an end nobody saw leaves this unknown. An observed map —
        // even an empty one — already says which copies ran beside it.
        if candidates.count > 1, ranBeside[end] == nil {
          for other in candidates {
            ranBeside[end, default: [:]][other.pid] = true
          }
        }
        makeRecords(ofEndedProcess: end.pid, bundleID: end.bundleID, at: ports.clock.now)
      }
      // Levels of the run whose journal was repaired are not this run's
      // levels. Once their entries are records nobody uses them, and keeping
      // one until the next zoom would move windows out of it at the worst
      // moment.
      removeEmptyLevels()
      bindRecordsOfRunningProcesses()
      damagedJournalPath = nil
      return true
    }
    guard ports.journal.quarantine() != nil else { return false }
    journalOnFile = Journal()
    damagedJournalPath = nil
    return true
  }

  /// Writes the journal to its file, and keeps what the file says from then
  /// on (``journalOnFile``).
  ///
  /// Every write goes through here, also the ones that a step makes ahead of
  /// a move: without its word, the engine would hold an older one for what
  /// the file says once the folder is out of reach, and take a record that
  /// names a window for one that names none.
  ///
  /// - Throws: What the file system said; what the engine kept is unchanged.
  private func write(_ journal: Journal, matching measurementVersion: JournalMeasurementVersion? = nil) throws {
    let folderWasReachable = ports.journal.folderIsReachable
    do {
      let written: Journal
      if let measurementVersion {
        written = try ports.journal.save(journal, matching: measurementVersion)
      } else {
        written = try ports.journal.save(journal)
      }
      if written != journal {
        // A replacement folder can contribute recovery evidence to the write.
        // What is on disk is then the journal this engine must know as well.
        self.journal = written
        for record in written.levels { levels[record.key] = record }
        publish()
      }
      journalOnFile = written
    } catch {
      // A write can reach the disk and still report failure. With the folder
      // already away the write reached nothing, and the earlier word on the
      // file still holds; otherwise the cache says nothing until the file is
      // read again.
      // An unchanged write leaves the file as the cache knows it whether it
      // reached the disk or not, so that word survives its failure too.
      if folderWasReachable, journalOnFile != journal { journalOnFile = nil }
      throw error
    }
  }

  /// Writes the journal. A write that fails is noted and tried again at the
  /// next periodic check.
  private func saveJournal() {
    // Nothing is written over a journal that the start could not reach. No
    // write is owed for it either: nothing was moved in this run, and no check
    // could ever make the write.
    guard !journalUnread else { return }
    // Nothing is written over a damaged journal that is still in place.
    guard damagedJournalIsAside() else {
      journalUnsaved = true
      // Not the cause of an earlier failure: this is why nothing is written now.
      journalWriteFailure = Strings.Failures.journalInTheWayOfAWrite
      return
    }
    do {
      try write(journal)
    } catch {
      // A write that failed over a file that says the same already is not
      // owed: nothing had changed since the write before. A restore writes
      // in any case, and its caller would be told of a record that could
      // not be written when the record is as it should be.
      guard journalFileIsCurrent() else {
        journalUnsaved = true
        // What the system says of a folder that is gone is about the folder
        // above it, which is not the user's to write to.
        journalWriteFailure = ports.journal.folderIsReachable ? Self.words(of: error) : Strings.Failures.journalFolderGone
        return
      }
    }
    // The file holds what the engine knows.
    journalOnFile = journal
    journalUnsaved = false
    journalFailureTold = false
    journalWriteFailure = nil
  }

  /// An error of the file system in the words the system has for it.
  private static func words(of error: Error) -> String {
    // The plain text of the number ("Permission denied"), without the
    // sentence Foundation wraps around it.
    if let posix = error as? POSIXError { return String(cString: strerror(posix.code.rawValue)) }
    return (error as NSError).localizedDescription
  }

  /// Writes the journal again after a write that failed, and tells the user
  /// once while it keeps failing.
  ///
  /// A journal on disk that still lists a window that is back is not
  /// harmless: the next start of the tool would "restore" that window to
  /// where it was before the zoom, wherever the user has moved it since.
  private func retryUnsavedJournal() -> [EngineNotice] {
    guard journalUnsaved else { return [] }
    saveJournal()
    guard journalUnsaved else {
      // Written: the periodic check is no longer needed for this.
      publish()
      return []
    }
    guard !journalFailureTold else { return [] }
    journalFailureTold = true
    return unwrittenRecordFailure().map { [.failure($0)] } ?? []
  }

  /// The failure to answer with while the journal on disk does not hold
  /// what the engine knows; `nil` when the last write went through, or
  /// failed over a file that says the same already (``saveJournal()``).
  ///
  /// The user is told of it once on screen (``retryUnsavedJournal()``). A
  /// restore that the running agent is asked for answers with it too: the
  /// windows are back, and "restored 1 of 1" with exit code 0 would let the
  /// caller take the record for written as well, when the same restore
  /// without an agent says that it is not.
  public func unwrittenRecordFailure() -> MSFailure? {
    guard journalUnsaved else { return nil }
    return MSFailure(
      .unexpected, what: Strings.Failures.journalNotWritten(cause: journalWriteFailure), leftChanged: Strings.Failures.journalNotWrittenLeft,
      fix: journalWriteFailure == Strings.Failures.journalFolderGone
        ? Strings.Failures.journalNotWrittenWhileFolderGoneFix : Strings.Failures.journalNotWrittenFix)
  }

  private func outcome(_ app: AppIdentity, requested: Int, applied: Int, previous: Int) -> ZoomOutcome {
    ZoomOutcome(app: app, requestedStep: requested, appliedPercent: applied, previousPercent: previous, isFittedMaximum: applied < requested)
  }

  private func windowFailure(_ error: Error, app: AppIdentity, percent: Int, leftChanged: String?) -> MSFailure {
    switch error {
    case WindowPortError.notPermitted:
      return MSFailure(.accessibilityNotGranted, what: Strings.Failures.accessibilityMissing, leftChanged: leftChanged)
    case WindowPortError.noAnswer, WindowPortError.windowGoneAfterMove:
      return MSFailure(.appDidNotAnswer, what: Strings.Failures.didNotAnswer(app, percent: percent), leftChanged: leftChanged)
    default:
      return MSFailure(.unexpected, what: Strings.Failures.unexpected("\(error)"), leftChanged: leftChanged)
    }
  }

  private func describe(_ error: Error) -> String {
    switch error {
    case DisplayPortError.unavailable(let detail), DisplayPortError.blocked(let detail, _): return detail
    case PresentationError.captureFailed(let detail): return detail
    default: return "\(error)"
    }
  }

  private func context(for displays: [RealDisplay]) -> String {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    var text = "multi-scale \(MultiScaleVersion.current), macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
    if let main = displays.first(where: \.isMain) ?? displays.first {
      text += ", display \(Int(main.bounds.width))x\(Int(main.bounds.height))"
    }
    return text
  }

  /// Finds a running app by bundle id or name.
  private func find(_ query: String) -> Result<AppIdentity, MSFailure> {
    let running = ports.apps.runningApps()
    let wanted = query.lowercased()
    // The id first, across all apps: an app whose name reads like another
    // app's bundle id must not take that app's place.
    if let byID = running.first(where: { $0.bundleID.lowercased() == wanted }) { return .success(byID) }
    if let byName = running.first(where: { $0.name.lowercased() == wanted }) { return .success(byName) }
    // A unique beginning of a name is accepted; anything vaguer is not guessed.
    let starting = running.filter { $0.name.lowercased().hasPrefix(wanted) }
    if starting.count == 1 { return .success(starting[0]) }

    let closest = running.min { distance($0.name.lowercased(), wanted) < distance($1.name.lowercased(), wanted) }
    return .failure(MSFailure(.noSuchApp, what: Strings.Failures.noSuchApp(query), fix: closest.map(Strings.Failures.closestApp)))
  }

  /// The edit distance between two short strings, for "the closest app".
  private func distance(_ a: String, _ b: String) -> Int {
    let a = Array(a)
    let b = Array(b)
    if a.isEmpty { return b.count }
    if b.isEmpty { return a.count }
    var row = Array(0...b.count)
    for i in 1...a.count {
      var previous = row[0]
      row[0] = i
      for j in 1...b.count {
        let current = row[j]
        row[j] = a[i - 1] == b[j - 1] ? previous : min(previous, row[j], row[j - 1]) + 1
        previous = current
      }
    }
    return row[b.count]
  }

  /// Builds the snapshot from the journal and tells the readers.
  private func publish() {
    revision += 1
    let levelSnapshots = levels.values.map { record -> LevelSnapshot in
      let members = journal.entries.filter {
        $0.state != .record && $0.state != .closing && $0.realDisplayID == record.realDisplayID && $0.percent == record.percent
      }
      return LevelSnapshot(
        key: record.key, virtualDisplayID: record.virtualDisplayID, geometry: record.geometry,
        pids: Set(members.map(\.pid)), windows: members.map(\.windowNumber).sorted())
    }.sorted { ($0.key.realDisplayID, $0.key.percent) < ($1.key.realDisplayID, $1.key.percent) }
    let appSnapshots = apps.values
      .map { AppZoomSnapshot(app: $0.app, requestedStep: $0.requestedStep, appliedPercent: $0.appliedPercent) }
      .sorted { ($0.app.name, $0.app.pid) < ($1.app.name, $1.app.pid) }
    let unresolved = journal.entries.contains { $0.state == .unresolved }
    snapshot = ZoomSnapshot(
      // Each app's own: a step of one app does not end the hold on another
      // app's stills, whose picture is still held back.
      revision: revision, levels: levelSnapshots, apps: appSnapshots, covered: covered.keys.sorted().flatMap { covered[$0] ?? [] },
      hasUnresolvedWindows: unresolved,
      hasWindowsAway: !journal.outstanding.isEmpty,
      // An entry that waits to be known as closed is ended by the check
      // alone (``expireClosingEntries()``), also when its app is no longer
      // zoomed: without it the window would count as away for good.
      needsPeriodicCheck: !apps.isEmpty || unresolved || !pendingRezoom.isEmpty || !owedRezooms.isEmpty || journalUnsaved || settingsUnread
        || rememberedReapplicationPending || settingsUnsaved || journal.entries.contains { $0.state == .closing } || hasRetainedEmptyLevels,
      pidsNeedingWindowObservation: Set(apps.keys).union(pendingRezoom.keys))
    onSnapshot?(snapshot)
  }
}
