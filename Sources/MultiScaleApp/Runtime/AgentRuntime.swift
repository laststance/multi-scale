import AppKit
import MultiScaleCore

/// The running agent: the engine on its own queue, the system adapters, the
/// control socket, and the wiring between them.
///
/// Three lanes never wait for each other in the wrong direction
/// (decision R1): the engine queue may ask the main thread for something,
/// the main thread never waits for the engine, and the event tap's thread
/// waits for neither.
final class AgentRuntime {
  let layout: PathLayout
  /// The engine's lane. Every call into ``engine`` happens here.
  let engineQueue = DispatchQueue(label: "io.laststance.multi-scale.engine", qos: .userInteractive)
  let keeper: KeeperClient
  let displays: DisplayAdapter
  let windows = AccessibilityWindows()
  let apps = WorkspaceApps()
  let permissions = SystemPermissions()
  private(set) var engine: ZoomEngine!

  /// The picture. Replaced by the real presenter once the interface is up.
  var presentation: PresentationPort = NullPresentation()
  /// The pointer bridge, as far as the engine needs it.
  var pointer: PointerPort = RestoringPointer(levels: [])

  /// Called on the main thread with what the engine wants shown.
  var onNotices: (([EngineNotice]) -> Void)?
  /// Called on the main thread after each zoom command, for the HUD. The
  /// last value is the process the command was for, when it named one: a
  /// refusal must be shown for that app, not for whichever app is in front.
  /// The last value says whether the step began with a plain key (Command
  /// without Control) that the tool took. It travels with the reply: kept
  /// beside it, a second key pressed before the reply would change it.
  var onReply: ((Result<ZoomOutcome, MSFailure>, ZoomAction, Int32?, Bool) -> Void)?
  /// Called on the engine queue whenever the zoom state changed.
  var onSnapshot: ((ZoomSnapshot) -> Void)?
  /// Whether the event tap is enabled, for `status` and the heartbeat.
  var tapIsEnabled: () -> Bool = { false }

  private let validateStateStorage: (PinnedStateDirectory) throws -> Void
  private var lock: FileLock?
  private var pinnedStateDirectory: PinnedStateDirectory?
  private var server: ControlServer?
  private let stateLock = NSLock()
  private var merger = IntentMerger()
  /// Whether each running chain of presses is a plain zoom-in throughout. Guarded by `stateLock`.
  private var plainChains = PlainKeyChain()
  /// Apps whose zoom step is running or queued. Guarded by `stateLock`.
  private var inFlight: Set<Int32> = []
  /// Who waits for the result of a press that was folded into the step that
  /// is running. Guarded by `stateLock`.
  private var folded: [Int32: [(Result<ZoomOutcome, MSFailure>) -> Void]] = [:]
  /// Set once the agent is on its way out: no zoom starts any more, and a
  /// second quit does nothing. Guarded by `stateLock`.
  private var quitting = false
  /// Whether displays an earlier run left could not be let go at the start:
  /// a window still sits on one, or nobody could say. Then no remembered
  /// zoom is applied. Used on the engine's queue only.
  private var earlierDisplaysInTheWay = false
  /// Whether a periodic check waits for its turn on the engine's queue.
  /// Guarded by `stateLock`.
  private var tickWaiting = false

  init(
    layout: PathLayout = .current,
    validateStateStorage: @escaping (PinnedStateDirectory) throws -> Void = { try $0.validateCrashRecoveryAttributes() }
  ) {
    self.layout = layout
    self.validateStateStorage = validateStateStorage
    keeper = KeeperClient(layout: layout)
    displays = DisplayAdapter(keeper: keeper)
    // The heartbeat counts work done on this queue as a sign of life.
    engineQueue.setSpecific(key: EngineProgress.queueKey, value: true)
  }

  // MARK: Start and stop

  /// Takes the lock, builds the engine, opens the control socket, and
  /// restores what an earlier run left behind.
  ///
  /// - Returns: `false` when another agent already holds the lock.
  /// - Throws: ``FileLockError`` when the lock cannot be taken at all, because
  ///   the state folder cannot be written to (without the lock nobody owns
  ///   the journal, so nothing may be zoomed), or ``SocketError`` when the
  ///   control socket cannot be opened.
  func start() throws -> Bool {
    try? layout.ensureStateDirectory()
    // One lock makes one process the owner of the journal and the socket (decision R25).
    guard let lock = try FileLock.take(url: layout.agentLockURL, ownershipLockURL: layout.agentOwnershipLockURL) else { return false }
    guard let pinned = PinnedStateDirectory(lock: lock, url: layout.stateDirectory) else {
      throw FileLockError.unavailable(path: layout.agentLockURL.path, reason: "the state directory could not be pinned")
    }
    // A filesystem that cannot mark atomic recovery writes is unusable from the start.
    try validateStateStorage(pinned)
    // Writes that never committed left their hidden staging files behind.
    // With the lock taken, no writer is in flight, so they are reclaimed now.
    _ = try? pinned.withUsableFileDescriptor { AtomicFile.reclaimInterruptedWrites(inDirectory: $0) }
    self.lock = lock
    pinnedStateDirectory = pinned

    let ports = EnginePorts(
      apps: apps, windows: windows, displays: displays, presentation: presentation, pointer: pointer,
      permissions: permissions, journal: FileJournalStore(url: layout.journalURL, pinnedDirectory: pinned),
      settings: FileSettingsStore(url: layout.settingsURL, pinnedDirectory: pinned))
    engineQueue.sync {
      engine = ZoomEngine(ports: ports)
      displays.onLevelGeometry = { [weak self] measurements in self?.engine.updateLevelGeometry(measurements) }
      engine.onSnapshot = { [weak self] snapshot in self?.onSnapshot?(snapshot) }
      engine.shouldHoldReveal = { [weak self] pid in
        guard let self else { return false }
        self.stateLock.lock()
        defer { self.stateLock.unlock() }
        return self.merger.hasPending(for: pid)
      }
    }
    // The control socket first, before anything is restored or zoomed. An
    // agent whose socket cannot be opened would hold the lock and the keeper
    // while every client takes it for not running: `status` says so, `quit`
    // cannot reach it, and an install would replace the app under it. It is
    // a failure of the start, like a state folder that cannot be written to.
    let server = ControlServer(path: layout.agentSocketPath, installation: layout.installationIdentifier) { [weak self] request in
      guard let self else {
        return ControlServer.Answer(reply: .failed(MSFailure(.agentNotRunning, what: Strings.Failures.agentNotRunning)))
      }
      var afterwards: (() -> Void)?
      let reply = self.answer(request, afterwards: &afterwards)
      return ControlServer.Answer(reply: reply, afterwards: afterwards)
    }
    do {
      try server.start()
      self.server = server
    } catch {
      Log.error("the control socket could not be opened: \(error)")
      // Not the state folder's fault: the lock in it was taken a moment ago.
      throw StartError.controlSocket(error)
    }
    recoverFromEarlierRun()
    Log.info("agent \(MultiScaleVersion.current) started")
    return true
  }

  /// Windows that an earlier run left away from their real frames are put
  /// back before anything else happens.
  ///
  /// It runs on the engine queue without the main thread waiting for it: a
  /// restore asks the main thread for the screens, so the main thread must
  /// stay free.
  private func recoverFromEarlierRun() {
    engineQueue.async { [self] in
      let leftovers = engine.currentJournal.outstanding.count
      let keeperRunning = KeeperClient.isRunning(layout: layout)
      if keeperRunning { try? keeper.connect(role: .agent, startIfNeeded: false) }
      if let failure = engine.startupFailure {
        // The record could not be read, so nobody knows which windows are away.
        Log.error(failure.what)
        report([.failure(failure)])
      }
      guard leftovers > 0 || keeperRunning else { return }
      if leftovers > 0 {
        let outcome = engine.restoreAll(reason: .afterCrash)
        Log.info("restored \(outcome.restored) of \(outcome.total) windows left by an earlier run")
        report([.restored(outcome, .afterCrash)])
      }
      // The displays an earlier run left are looked at before they go,
      // whatever the record says: with the record lost, now or at an earlier
      // start, a window can still sit on one of them. They go only empty.
      guard engine.currentJournal.outstanding.isEmpty else { return }
      guard let result = DisplayAdapter.letGoOfDisplays(heldBy: keeper) else {
        // Nobody could say what a keeper that runs still holds.
        earlierDisplaysInTheWay = keeperRunning
        return
      }
      if result.moved > 0 || result.left > 0 {
        Log.info("brought \(result.moved) windows back from displays an earlier run left; \(result.left) are still there")
      }
      earlierDisplaysInTheWay = !result.removed
    }
    // The zoom is remembered across restarts of the tool as well as of the
    // apps. An app that was running all along sends no launch event, so its
    // remembered zoom is applied here, once what an earlier run left behind
    // is dealt with. With a window still away, or a record that could not be
    // read, nothing new is zoomed.
    engineQueue.async { [self] in
      // A window that is on no record and still sits on a display of an
      // earlier run is away too: nothing new is zoomed beside it.
      guard engine.startupFailure == nil, engine.currentJournal.outstanding.isEmpty, !earlierDisplaysInTheWay else { return }
      report(engine.reapplyRemembered())
    }
    // The first zoom's display creation is paid while the agent is idle, not
    // after the key press. The engine queue is deliberately not used: a user
    // can zoom while this is still starting, and commands must not queue behind it.
    DispatchQueue.global(qos: .utility).async { [displays] in
      displays.prewarmSlots()
    }
  }

  /// Restores every window and ends the process.
  ///
  /// The restore runs on the engine queue and the process ends from there, so
  /// the main thread never waits for the engine.
  ///
  /// - Parameter code: The exit code.
  func quit(code: Int32 = 0) {
    guard beginQuit() else { return }
    engineQueue.async { [self] in
      finishQuit(restoreForQuit(), code: code)
    }
  }

  /// What a quit did before the process ends.
  private struct QuitOutcome {
    /// What the restore of the windows on record did.
    let report: RestoreReport
    /// What became of the displays. `nil` when they were not let go at all,
    /// because a window on record is still away, or because the record
    /// could not be written and the keeper's restore can try it again
    /// (``ZoomEngine/displaysGoAtQuit(after:recordWritten:)``).
    let displays: DisplayAdapter.Release?
    /// Whether the journal file says what the restore did.
    let journalWritten: Bool
    /// What the system said about the write that failed, when it did.
    var journalCause: String?
    /// The failure of a record that could not be read and is still in its
    /// place, when there is one: then nobody knows which windows it named.
    var unreadableRecord: MSFailure?

    /// Whether the keeper is told goodbye: every window is back, the
    /// displays are gone, and nothing is left that it could try. The record
    /// says so, or it is owed in a folder that is gone.
    var isClean: Bool { displays == .gone }
    /// Whether the record is all that is owed: every window on record is
    /// back, the record could be read, and it could not be written. The
    /// keeper is told so, and its restore-only run tells of no crash.
    var onlyTheRecordIsOwed: Bool { displays == nil && report.isComplete && !journalWritten && unreadableRecord == nil }
  }

  /// How often the journal is written at a quit before the quit gives up,
  /// and how long it waits in between, in microseconds: one second in all.
  private static let journalTriesAtQuit = 5
  private static let journalPauseAtQuit: useconds_t = 250_000

  /// Puts every window back for a quit and lets go of the displays, in that
  /// order and both before anybody is answered: the answer to `multi-scale
  /// quit` says what became of both. Runs on the engine's queue.
  private func restoreForQuit() -> QuitOutcome {
    let report = engine.restoreAll(reason: .quit)
    // The record of what is back has to be in the file before the process
    // ends. A write that failed is tried again at the periodic check, and a
    // process that ends has none: left as it is, the file would still name
    // the windows, and the next start would move them once more.
    let written = engine.writeJournalNow(tries: Self.journalTriesAtQuit) { usleep(Self.journalPauseAtQuit) }
    let cause = written ? nil : engine.journalWriteFailure
    // Only a complete restore is a clean end. Otherwise the keeper keeps the
    // displays and starts restore-only mode, which tries again: the windows
    // that are still away, and a record that could not be written. The
    // journal as it is now decides, not only the restore's report, and so do
    // the displays themselves: a window that is on no record can sit on one
    // (a window of another app, or one an earlier run could not bring back),
    // and a display that goes takes its windows along.
    let displaysGo = engine.displaysGoAtQuit(after: report, recordWritten: written)
    if !written {
      let next = displaysGo ? "its folder is gone, and the next start puts the windows back once more" : "the keeper's restore tries it again"
      Log.error("the record of moved windows could not be written at the quit; \(next)")
    }
    guard displaysGo else {
      return QuitOutcome(
        report: report, displays: nil, journalWritten: written, journalCause: cause, unreadableRecord: engine.unreadableRecordFailure())
    }
    return QuitOutcome(
      report: report, displays: displays.removeAllSlots(), journalWritten: written, journalCause: cause,
      unreadableRecord: written ? nil : engine.unreadableRecordFailure())
  }

  /// Marks the agent as quitting.
  ///
  /// - Returns: `false` when it already was: a quit is carried out once.
  private func beginQuit() -> Bool {
    stateLock.lock()
    defer { stateLock.unlock() }
    if quitting { return false }
    quitting = true
    return true
  }

  /// Says goodbye to the keeper after a clean quit, and ends the process.
  /// Runs on the engine's queue.
  private func finishQuit(_ outcome: QuitOutcome, code: Int32) -> Never {
    Log.info("quitting; restored \(outcome.report.restored) of \(outcome.report.total) windows")
    // Without a goodbye the keeper takes the end of the connection for a
    // crash, keeps the displays and starts restore-only mode. A quit that
    // only owes its record, or that left a window or a display, says so: the
    // keeper does the same, and tells restore-only mode that no crash happened.
    if outcome.isClean {
      _ = try? keeper.request(.goodbye)
    } else if outcome.onlyTheRecordIsOwed {
      _ = try? keeper.request(.quitWithRecordOwed)
    } else {
      _ = try? keeper.request(.quitWithSomethingLeft)
    }
    keeper.disconnect()
    server?.stop()
    Log.flush()
    exit(code)
  }

  // MARK: Commands

  /// Runs a zoom command on the engine queue and reports the result.
  ///
  /// Presses that arrive while a step for the same app is still running are
  /// merged into one final step, so an in-between picture is never shown.
  ///
  /// - Parameters:
  ///   - target: Which app.
  ///   - action: In, out, reset or a step.
  ///   - plainKey: Whether this is a plain key (Command without Control)
  ///     that the tool took. Handed on to ``onReply`` with the step's result.
  ///   - completion: Called on the engine queue with the final result. A
  ///     press that is folded into the step that is running gets that step's
  ///     final result, which includes the press.
  func submit(
    _ target: AppTarget, _ action: ZoomAction, plainKey: Bool = false, completion: ((Result<ZoomOutcome, MSFailure>) -> Void)? = nil
  ) {
    // An agent that is quitting has put the windows back, or is about to. A
    // zoom that started now would move one away again, behind the restore.
    stateLock.lock()
    let leaving = quitting
    stateLock.unlock()
    if leaving {
      completion?(.failure(MSFailure(.agentNotRunning, what: Strings.Failures.agentQuitting)))
      return
    }
    // Resolve the app now: "frontmost" must mean the app in front at the press.
    let pid: Int32? = {
      switch target {
      case .frontmost: return apps.frontmostApp()?.pid
      case .pid(let pid): return pid
      default: return nil
      }
    }()
    if case .frontmost = target, pid == nil {
      // No app is in front now. Left as "frontmost", the engine would pick
      // whichever app is in front when it gets to the request.
      completion?(.failure(MSFailure(.noSuchApp, what: Strings.Failures.noFrontmostApp)))
      return
    }
    if let pid {
      stateLock.lock()
      if inFlight.contains(pid) {
        // A step for this app is running: fold this press into what follows it.
        merger.push(action, for: pid)
        plainChains.fold(for: pid, plainKey: plainKey, action: action)
        if let completion { folded[pid, default: []].append(completion) }
        stateLock.unlock()
        return
      }
      inFlight.insert(pid)
      plainChains.begin(for: pid, plainKey: plainKey, action: action)
      stateLock.unlock()
    }

    engineQueue.async { [self] in
      // A quit that began while this press waited comes right behind it on
      // this queue. A step taken now would move windows only for the quit to
      // bring them back, and hold the quit up.
      stateLock.lock()
      let leaving = quitting
      var dropped: [(Result<ZoomOutcome, MSFailure>) -> Void] = []
      if leaving, let pid {
        inFlight.remove(pid)
        _ = merger.merged(for: pid, appliedPercent: ZoomSteps.base)
        dropped = folded.removeValue(forKey: pid) ?? []
      }
      stateLock.unlock()
      if leaving {
        let refused: Result<ZoomOutcome, MSFailure> = .failure(MSFailure(.agentNotRunning, what: Strings.Failures.agentQuitting))
        completion?(refused)
        for done in dropped { done(refused) }
        return
      }
      let fixed = pid.map(AppTarget.pid) ?? target
      var result = engine.apply(fixed, action)
      var lastAction = action
      // No folding at all: the press itself is the whole chain.
      var wasPlainZoomIn = pid == nil ? false : plainKey && action == .zoomIn
      var waiting: [(Result<ZoomOutcome, MSFailure>) -> Void] = []
      // Fold the presses that arrived meanwhile into one more step, and repeat.
      while let pid {
        stateLock.lock()
        let applied = engine.snapshot.zoom(ofPID: pid)?.appliedPercent ?? ZoomSteps.base
        let next = merger.merged(for: pid, appliedPercent: applied)
        if next == nil {
          inFlight.remove(pid)
          // The presses that were folded into this step end with it. Taken
          // under the same lock: a press that comes later belongs to the next step.
          waiting = folded.removeValue(forKey: pid) ?? []
          // The chain's plainness travels with the step itself: a burst that
          // folds into a percentage still says it began as a plain Command-plus.
          wasPlainZoomIn = plainChains.end(for: pid)
        }
        stateLock.unlock()
        guard let next else { break }
        lastAction = next
        result = engine.apply(.pid(pid), next)
      }
      // A reveal that was held back for presses that changed nothing is shown now.
      if let pid, engine.hasHeldReveal(pid: pid), let failure = engine.completeHeldReveal(pid: pid) {
        result = .failure(failure)
      }
      if case .failure(let failure) = result { Log.info("\(failure.code.rawValue): \(failure.what)") }
      completion?(result)
      // A vacated level's evacuation scan is not part of the answer: the
      // picture is already live. It still runs before any command queued later.
      engineQueue.async { [self] in engine.removeVacatedLevels() }
      for done in waiting { done(result) }
      // The app the command was about, for whoever shows the result. A
      // command by name or bundle id is not about the app in front: without
      // this a failure would be told over that one, under its name.
      let about = pid ?? (try? engine.resolve(target).get())?.pid
      DispatchQueue.main.async { self.onReply?(result, lastAction, about, wasPlainZoomIn) }
    }
  }

  /// Feeds a system event to the engine.
  ///
  /// - Parameters:
  ///   - event: What happened.
  ///   - quiet: Leave the event out of the log. For events that come many
  ///     times a second, like a window that is being dragged.
  ///   - completion: Called on the engine's queue once the engine has dealt
  ///     with the event. Not called for a periodic check that was left out
  ///     because one is waiting already.
  func send(_ event: SystemEvent, quiet: Bool = false, completion: (() -> Void)? = nil) {
    // When the event happened, not when the engine gets to it: a busy queue
    // handles a launch and an end back to back, and only this moment keeps
    // a long-running copy from passing for a fresh successor (issue #34).
    let happened = Date()
    if event == .tick {
      // The periodic check is worth nothing twice in a row. While the engine
      // is still busy with the last one (an app that does not answer costs a
      // second per request), one check waits its turn; more of them would
      // queue up without end, in front of every key the user presses.
      stateLock.lock()
      let waiting = tickWaiting
      tickWaiting = true
      stateLock.unlock()
      if waiting { return }
    }
    engineQueue.async { [self] in
      if event == .tick {
        stateLock.lock()
        tickWaiting = false
        stateLock.unlock()
      }
      // The periodic check would flood the log; everything else is worth a line.
      if event != .tick, !quiet { Log.info("event: \(Self.name(of: event))") }
      report(engine.handle(event, at: happened))
      completion?()
    }
  }

  /// An event's name for the log, without anything that identifies a window.
  private static func name(of event: SystemEvent) -> String {
    switch event {
    case .windowsChanged(let pid): return "windows changed in process \(pid)"
    case .tick: return "tick"
    case .appActivated(let pid): return "process \(pid) came to the front"
    case .appLaunched(let app): return "\(app.bundleID) launched"
    case .appTerminated(let pid): return "process \(pid) ended"
    case .desktopChanged: return "the desktop changed"
    case .displaysChanging: return "a real display changed"
    case .displaysSettled: return "the displays settled"
    case .sessionWillPause: return "the session pauses"
    case .sessionResumed: return "the session resumed"
    case .captureFailed(let key): return "the capture of the \(key.percent)% level stopped"
    }
  }

  /// Puts every window back, on request.
  ///
  /// - Parameters:
  ///   - retry: When a window could not be put back, bring its app forward
  ///     and try that window once more. For "Restore all windows" and its
  ///     shortcut, where the user is there to see apps come forward.
  ///   - completion: Called on the engine's queue with what the restore
  ///     did, what became of displays that carry no level, and the failure
  ///     to answer with when a damaged record is still in the way. All three
  ///     come from the restore's own turn on the queue: asked for afterwards,
  ///     the last one would wait behind whatever was queued meanwhile.
  func restoreAll(retry: Bool, completion: ((RestoreReport, DisplayAdapter.Release, MSFailure?) -> Void)? = nil) {
    engineQueue.async { [self] in
      var outcome = engine.restoreAll(reason: .userRequest)
      if retry && !outcome.isComplete {
        let second = engine.retryUnresolved()
        outcome = RestoreReport(restored: outcome.restored + second.restored, missing: second.missing)
      }
      finishRestore(outcome, completion: completion)
    }
  }

  /// Tries again what is owed its place, and nothing else. "Try again" of a
  /// notice: it names windows that could not be put back. An app that is
  /// zoomed (it may have been zoomed since the notice came up) is none of
  /// its business and stays zoomed; ``restoreAll(retry:completion:)`` would
  /// reset it.
  func retryOwedWindows() {
    engineQueue.async { [self] in
      finishRestore(engine.retryUnresolved(), completion: nil)
    }
  }

  /// What a restore the user asked for ends with: a look at the displays
  /// that carry no level, and the report. On the engine's queue.
  private func finishRestore(
    _ restored: RestoreReport, completion: ((RestoreReport, DisplayAdapter.Release, MSFailure?) -> Void)?
  ) {
    var outcome = restored
    // With every window on record back, displays that an earlier run left
    // are tried once more: a window that could not be brought off them
    // keeps zoom from starting, and its refusal sends the user here.
    var leftover = DisplayAdapter.Release.gone
    if outcome.isComplete, engine.currentJournal.outstanding.isEmpty {
      let looked = displays.letGoOfLeftoverDisplays()
      leftover = looked.release
      if leftover == .gone || leftover == .empty { earlierDisplaysInTheWay = false }
      // A window that was on no record and came back from a display is a
      // window this restore brought back: counted, so that the answer is
      // not "nothing to restore" after one was moved onto the screen.
      if looked.moved > 0 { outcome = RestoreReport(restored: outcome.restored + looked.moved, missing: outcome.missing) }
    }
    report([.restored(outcome, .userRequest)])
    // What the answer has to say about the record: that it cannot be read,
    // or, with every window back, that it could not be written.
    completion?(outcome, leftover, engine.unreadableRecordFailure() ?? engine.unwrittenRecordFailure())
  }

  /// The failure to answer with when displays were kept, or `nil` when
  /// they are gone or empty. Used for a quit and for a restore.
  private static func failure(for displays: DisplayAdapter.Release) -> MSFailure? {
    switch displays {
    case .gone, .empty:
      // Every window is back. Displays the keeper may still hold are empty.
      return nil
    case .occupied(let count):
      return MSFailure(
        .partialRestore, what: Strings.Failures.windowsLeftOnDisplays(count), leftChanged: Strings.Failures.windowsLeftOnDisplaysLeft,
        fix: Strings.Failures.windowsLeftOnDisplaysFix)
    case .unknown:
      return MSFailure(
        .partialRestore, what: Strings.Failures.displaysNotLookedAt, leftChanged: Strings.Failures.displaysNotLookedAtLeft,
        fix: Strings.Failures.windowsLeftOnDisplaysFix)
    }
  }

  private func report(_ notices: [EngineNotice]) {
    guard !notices.isEmpty else { return }
    DispatchQueue.main.async { self.onNotices?(notices) }
  }

  // MARK: Control socket

  /// Why the agent could not start, when the state folder itself is fine.
  enum StartError: Error {
    /// The socket the command line talks to could not be opened.
    case controlSocket(Error)
  }

  /// Answers one request from the command line.
  ///
  /// - Parameters:
  ///   - request: What was asked.
  ///   - afterwards: Set to what has to happen once the reply is written:
  ///     the end of the process, for a quit.
  private func answer(_ request: ControlRequest, afterwards: inout (() -> Void)?) -> ControlReply {
    switch request.command {
    case .status:
      return ControlReply(status: status())

    case .zoom:
      guard let app = request.app, let text = request.action else {
        return .failed(MSFailure(.notAZoomStep, what: Strings.Failures.notAStep("")))
      }
      let action: ZoomAction
      switch ControlParsing.action(text) {
      case .success(let parsed): action = parsed
      case .failure(let failure): return .failed(failure)
      }
      let done = DispatchSemaphore(value: 0)
      var result: Result<ZoomOutcome, MSFailure>?
      submit(ControlParsing.target(app), action) {
        result = $0
        done.signal()
      }
      // Thirty seconds without a result is not a success: the step may
      // still end either way, and the caller is told so.
      guard done.wait(timeout: .now() + 30) == .success, let result else {
        return .failed(
          MSFailure(
            .unexpected, what: Strings.Failures.zoomDidNotFinish, leftChanged: Strings.Failures.zoomDidNotFinishLeft,
            fix: Strings.Failures.zoomDidNotFinishFix))
      }
      switch result {
      case .success(let outcome): return ControlReply(zoom: outcome)
      case .failure(let failure): return .failed(failure)
      }

    case .restore:
      let done = DispatchSemaphore(value: 0)
      var outcome = RestoreReport()
      var leftover = DisplayAdapter.Release.gone
      var record: MSFailure?
      restoreAll(retry: false) {
        outcome = $0
        leftover = $1
        record = $2
        done.signal()
      }
      // The command line gives up after 60 seconds, and asks again. Without
      // a limit here every such request would keep a thread and a socket
      // for as long as the engine is busy. The restore itself goes on.
      guard done.wait(timeout: .now() + 60) == .success else {
        return .failed(
          MSFailure(
            .unexpected, what: Strings.Failures.restoreDidNotFinish, leftChanged: Strings.Failures.restoreDidNotFinishLeft,
            fix: Strings.Failures.restoreDidNotFinishFix))
      }
      // Complete means: every window on record is back, and no display of
      // an earlier run still holds one that is on no record.
      var failure = outcome.isComplete ? Self.failure(for: leftover) : MSFailure(.partialRestore, what: Strings.Failures.partialRestore(outcome))
      // Side evidence that would not decode can be the only record of a
      // window still away: the same answer the restore without an agent gives.
      if let unreadable = outcome.unreadableEvidence, !unreadable.isEmpty {
        failure = MSFailure(
          .partialRestore, what: Strings.Failures.displacedEvidenceUnreadable(names: unreadable, restored: outcome.restored),
          leftChanged: Strings.Failures.recordUnreadableLeft, fix: Strings.Failures.recordUnreadableStatusFix)
      }
      // A contested frame is not proven right by moving every window: the same
      // answer the restore without an agent gives.
      if let conflicted = outcome.conflictedEvidence, !conflicted.isEmpty {
        failure = MSFailure(
          .partialRestore, what: Strings.Failures.displacedEvidenceConflicting(names: conflicted, restored: outcome.restored),
          leftChanged: Strings.Failures.recordUnreadableLeft, fix: Strings.Failures.recordUnreadableStatusFix)
      }
      // "0 of 0" beside a record that cannot be read is not "every window
      // is back": nobody knows which windows the record named. And with
      // every window back, a record that could not be written is still
      // owed: the same restore without an agent says so too.
      if failure == nil { failure = record }
      guard let failure else { return ControlReply(restore: outcome) }
      var reply = ControlReply.failed(failure)
      reply.restore = outcome
      return reply

    case .doctor:
      let report = Doctor.report(agent: self)
      return ControlReply(exitCode: report.isHealthy ? 0 : MSCode.accessibilityNotGranted.exitCode, doctor: report)

    case .quit:
      // A second quit while the first is under way has nothing left to do,
      // and nothing to report: "restored 0 of 0, exit 0" would say that
      // every window is back, which only the first quit can know.
      guard beginQuit() else {
        return .failed(
          MSFailure(
            .agentNotRunning, what: Strings.Failures.quitUnderWay, leftChanged: Strings.Failures.quitUnderWayLeft,
            fix: Strings.Failures.quitUnderWayFix))
      }
      let outcome = engineQueue.sync { restoreForQuit() }
      // Reply first, then end: the client must get its answer, so the end
      // waits for the reply to be written and not for a fixed moment, which
      // a busy Mac can outlast. The end runs on the engine's queue, so that
      // it never cuts into anything there.
      afterwards = { [self] in engineQueue.async { self.finishQuit(outcome, code: 0) } }
      // "Every window is back" is said only when the displays are gone too:
      // a window that is on no record can still sit on one, and then the
      // displays stay for the keeper's restore.
      let failure: MSFailure?
      if let displays = outcome.displays, let kept = Self.failure(for: displays) {
        failure = kept
      } else if let unreadable = outcome.unreadableRecord {
        // "0 of 0" beside a record that cannot be read is not "the windows
        // on record are back": nobody knows which windows it named.
        failure = unreadable
      } else if outcome.report.isComplete, !outcome.journalWritten {
        // Every window is back, and the file does not say so. The displays
        // went all the same when its folder is gone: no helper is left to
        // put the windows back once more, only the next start.
        let folderGone = outcome.displays != nil
        failure = MSFailure(
          .unexpected, what: Strings.Failures.journalNotWrittenAtQuit(path: layout.journalURL.path, cause: outcome.journalCause),
          leftChanged: folderGone ? Strings.Failures.journalNotWrittenAfterRestoreLeft : Strings.Failures.journalNotWrittenAtQuitLeft,
          fix: folderGone ? Strings.Failures.journalNotWrittenFolderGoneFix : Strings.Failures.journalNotWrittenAtQuitFix,
          logPath: Log.fileURL.path)
      } else if outcome.displays == nil {
        failure = MSFailure(.partialRestore, what: Strings.Failures.partialRestore(outcome.report))
      } else {
        failure = nil
      }
      guard let failure else { return ControlReply(restore: outcome.report) }
      var reply = ControlReply.failed(failure)
      reply.restore = outcome.report
      return reply
    }
  }

  /// What `multi-scale status` reports about the running agent.
  func status() -> StatusReport {
    engineQueue.sync {
      let snapshot = engine.snapshot
      let journal = engine.currentJournal
      return StatusReport(
        agentRunning: true, pid: getpid(), accessibility: permissions.accessibilityGranted(),
        screenRecording: permissions.screenRecordingGranted(), tapEnabled: tapIsEnabled(), keeperRunning: keeper.isConnected,
        apps: snapshot.apps.map {
          AppStatus(name: $0.app.name, bundleID: $0.app.bundleID, requestedStep: $0.requestedStep, appliedPercent: $0.appliedPercent)
        },
        levels: snapshot.levels.map {
          LevelStatus(
            display: $0.key.realDisplayID, percent: $0.key.percent, windows: $0.windows.count,
            pictureMemoryMB: LevelStatus.pictureMemoryMB(
              width: Double($0.geometry.virtualBounds.width), height: Double($0.geometry.virtualBounds.height)))
        },
        windowsAwayFromHome: journal.outstanding.count,
        windowsWaitingForRestore: journal.entries.filter { $0.state == .unresolved }.count)
    }
  }
}
