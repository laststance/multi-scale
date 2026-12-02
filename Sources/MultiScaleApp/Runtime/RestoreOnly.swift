import AppKit
import MultiScaleCore

/// Restore-only mode: put every window back from the journal, then exit.
///
/// The keeper starts the tool in this mode when the agent ended without
/// restoring, and `multi-scale restore` starts it when no agent runs. It
/// needs Accessibility only. It uses the same engine and the same restore
/// path as an ordinary reset; it just has no picture and no event tap.
enum RestoreOnly {
  /// The exit code when another process owns the journal and this run did
  /// nothing. Not 0: the keeper reads 0 as "every window is back" and lets
  /// its displays go, and the other process may be an agent whose windows
  /// are on them.
  static let lockBusyExitCode: Int32 = 75

  /// How long a run the keeper started waits for the agent's lock, in seconds.
  static let lockWait = 5.0

  /// The agent's lock, held until the process ends.
  ///
  /// A local of ``run(afterCrash:)`` would not do: a local may be let go
  /// after its last use, which is long before the notice with "Try again"
  /// closes, and the second try writes the journal too.
  nonisolated(unsafe) private static var journalLock: FileLock?
  nonisolated(unsafe) private static var pinnedStateDirectory: PinnedStateDirectory?

  /// The engine and the keeper's connection of the first try, for the second
  /// one ("Try again" in its notice).
  ///
  /// A record that could not be written still names, on disk, the windows
  /// that the first try put back. A second engine that read it again would
  /// put them back once more, from wherever the user has moved them while the
  /// notice was up. The engine of the first try knows which are still away.
  nonisolated(unsafe) private static var firstTry: (engine: ZoomEngine, keeper: KeeperClient)?

  /// What one try of the restore did, with what the notice needs to say it
  /// as it was.
  private struct Outcome {
    var result: Result<RestoreReport, MSFailure>
    /// Whether the record is the only thing that is owed: every window is
    /// where it belongs, and the journal could not be written.
    var onlyTheRecordIsOwed = false
  }

  /// Runs the restore and ends the process.
  ///
  /// - Parameters:
  ///   - afterCrash: Whether the agent ended unexpectedly, which decides the
  ///     wording of the notice.
  ///   - afterQuit: Whether the agent quit because the user chose so, with
  ///     every window back and its record unwritten, and said so to the
  ///     keeper before it ended. Then no crash is told of: the run finishes
  ///     the record, and has something to say only when it cannot. That a
  ///     quit happened is never concluded from where the windows are: a
  ///     crash in the middle of a step leaves them in place as well.
  ///   - askedBy: The `multi-scale restore` that started this run, when one
  ///     did: the result is left for that caller.
  static func run(afterCrash: Bool, afterQuit: Bool = false, askedBy: RestoreAsker? = nil) -> Never {
    // The notice's buttons are the only way to close it here: the agent is
    // not running, the popover does not exist. They must be reachable from
    // the keyboard (issue #29).
    NoticePresenter.shared.acceptsKeyboardFocus = true
    // Either way the keeper started this run, and nobody reads its output.
    let byKeeper = afterCrash || afterQuit
    resultURL = PathLayout.current.restoreResultURL(askedBy: askedBy)
    resultFallbackURL = askedBy.flatMap { PathLayout.current.restoreResultFallbackURL(askedBy: $0) }
    let layout = PathLayout.current
    // The same lock as the agent's: a running agent owns the journal and
    // restores at its own start, so this process has nothing to do.
    do {
      var taken = try FileLock.take(url: layout.agentLockURL, ownershipLockURL: layout.agentOwnershipLockURL)
      // Started by the keeper, this run can be ahead of the agent's end: an
      // agent whose quit left windows away closes its connection first and
      // lets go of the lock only when its process is gone. A few seconds
      // cover that. An agent that is really alive keeps the lock, and this
      // run ends as before.
      var waited = 0.0
      while taken == nil, byKeeper, waited < lockWait {
        usleep(100_000)
        waited += 0.1
        taken = try FileLock.take(url: layout.agentLockURL, ownershipLockURL: layout.agentOwnershipLockURL)
      }
      guard let taken else { exit(lockBusyExitCode) }
      guard let pinned = PinnedStateDirectory(lock: taken, url: layout.stateDirectory) else {
        throw FileLockError.unavailable(path: layout.agentLockURL.path, reason: "the state directory could not be pinned")
      }
      // Restore would depend on the same atomic recovery writes as the agent.
      try pinned.validateCrashRecoveryAttributes()
      journalLock = taken
      pinnedStateDirectory = pinned
    } catch {
      // Not "an agent is at work": the lock cannot be taken by anybody, so
      // the journal cannot be owned and nothing can be restored from here.
      let failure = MSFailure(
        .unexpected, what: Strings.Failures.stateFolderUnusable("\(error)"),
        leftChanged: Strings.Failures.recordNotClaimed,
        fix: Strings.Failures.stateFolderUnusableFix(layout.stateDirectory.path))
      leaveResult(.failed(failure))
      FileHandle.standardError.write(Data((failure.terminalLines().joined(separator: "\n") + "\n").utf8))
      Log.error("restore-only could not start: \(error)")
      Log.flush()
      exit(failure.exitCode)
    }

    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)

    DispatchQueue.global(qos: .userInitiated).async {
      let outcome = restore(layout: layout, reason: afterCrash ? .afterCrash : (afterQuit ? .quit : .userRequest))
      // Without the keeper behind it, this run was started by `multi-scale restore`.
      DispatchQueue.main.async { finish(outcome, afterCrash: afterCrash, byCommandLine: !byKeeper) }
    }
    application.run()
    exit(0)
  }

  /// The restore itself, off the main thread.
  private static func restore(layout: PathLayout, reason: RestoreReason) -> Outcome {
    guard AXIsProcessTrusted() else {
      return Outcome(result: .failure(MSFailure(.accessibilityNotGranted, what: Strings.Failures.accessibilityMissing)))
    }
    let keeper = KeeperClient(layout: layout)
    try? keeper.connect(role: .restore, startIfNeeded: false)
    let journal = FileJournalStore(url: layout.journalURL, pinnedDirectory: pinnedStateDirectory)
    let levels = (try? journal.load())?.levels ?? []
    let pointer = RestoringPointer(levels: levels)
    // The pointer first: on a virtual display nobody can see it.
    for record in levels { pointer.leave(level: record.key) }

    let engine = ZoomEngine(
      ports: EnginePorts(
        apps: WorkspaceApps(), windows: AccessibilityWindows(), displays: DisplayAdapter(keeper: keeper),
        presentation: NullPresentation(), pointer: pointer, permissions: SystemPermissions(), journal: journal,
        settings: FileSettingsStore(url: layout.settingsURL, pinnedDirectory: pinnedStateDirectory)))
    if let failure = engine.startupFailure {
      // The record could not be read, so nobody knows which windows are
      // away. Those on this state folder's displays come back onto the
      // screen, and only then do the displays go: a display that goes with a
      // window on it sends that window to the first desktop. A window that
      // would not move keeps its display.
      let result = DisplayAdapter.letGoOfDisplays(heldBy: keeper)
      Log.info(
        "restore-only: brought \(result?.moved ?? 0) windows back from the tool's displays, without their record; "
          + "\(result.map { String($0.left) } ?? "an unknown number") are still there")
      keeper.disconnect()
      return Outcome(result: .failure(failure))
    }
    let outcome = engine.restoreAll(reason: reason)
    firstTry = (engine, keeper)
    Log.info("restore-only: restored \(outcome.restored) of \(outcome.total) windows")
    // The last write can itself import replacement evidence. Serve that
    // evidence before displays are released or the report is made final.
    let settlement = engine.writeJournalNowRestoringImportedEntries(tries: 5, pause: { usleep(250_000) })
    let unwritten = journalNotWritten(by: engine, written: settlement.written)
    // With every window of the record back, the displays are looked at
    // before they go. A window without a record can still sit on one: the
    // record was lost in an earlier run and its app did not answer then, or
    // it is a window of another app. This is the retry for such a window.
    let looked: (failure: MSFailure?, moved: Int) = engine.currentJournal.outstanding.isEmpty ? lookAtDisplays(heldBy: keeper, layout: layout) : (nil, 0)
    keeper.disconnect()
    if let stranded = looked.failure { return Outcome(result: .failure(stranded)) }
    let report = merged(outcome, settlement: settlement.report, movedFromDisplays: looked.moved)
    // The answer for a record that could not be written says that the
    // windows are back. With one still away that is untrue, and the window
    // is what the user has to hear of first: the report below names it, and
    // the restore that brings it back writes the record as well.
    // Recovery evidence that would not decode is still on disk, so nothing is
    // lost; what it alone held is missing from every count above. That is not
    // a completed restore whatever the report says, and the user has to know.
    if !journal.unreadableDisplacedEvidenceNames.isEmpty {
      return Outcome(
        result: .failure(
          MSFailure(
            .partialRestore, what: Strings.Failures.displacedEvidenceUnreadable(names: journal.unreadableDisplacedEvidenceNames, restored: report.restored),
            leftChanged: Strings.Failures.recordUnreadableLeft, fix: Strings.Failures.recordUnreadableFix,
            logPath: Log.fileURL.path)))
    }
    // Contested frames won by nothing stronger than a file's time cannot be
    // reported as a completed restore either: one of them may be wrong.
    if !journal.conflictedDisplacedEvidenceNames.isEmpty {
      return Outcome(
        result: .failure(
          MSFailure(
            .partialRestore, what: Strings.Failures.displacedEvidenceConflicting(names: journal.conflictedDisplacedEvidenceNames, restored: report.restored),
            leftChanged: Strings.Failures.recordUnreadableLeft, fix: Strings.Failures.recordConflictedFix,
            logPath: Log.fileURL.path)))
    }
    if let unwritten, report.isComplete { return Outcome(result: .failure(unwritten), onlyTheRecordIsOwed: true) }
    // A window without a record that came back from a display was brought
    // back by this restore, and is counted: "nothing to restore" would not
    // be what happened.
    return Outcome(result: .success(report))
  }

  /// The failure to report when the journal on disk does not hold what the
  /// restore did, or `nil` when it does.
  ///
  /// The agent writes a journal that could not be written again at its
  /// periodic check. This mode has no such check and ends right after the
  /// restore: a file that still names a window that is back would have the
  /// next start move that window once more, from wherever the user has put
  /// it since. Called by both tries of a restore.
  private static func journalNotWritten(by engine: ZoomEngine, written: Bool) -> MSFailure? {
    // Tried for a second: this process ends right after, as the agent does at its quit.
    guard !written else { return nil }
    Log.error("restore-only: the journal could not be written after the restore")
    // In this mode's own words: nothing writes the record "again every two
    // seconds" here, and there is no Quit command to use until then.
    return MSFailure(
      .unexpected, what: Strings.Failures.journalNotWrittenAfterRestore(path: PathLayout.current.journalURL.path, cause: engine.journalWriteFailure),
      leftChanged: Strings.Failures.journalNotWrittenAfterRestoreLeft, fix: Strings.Failures.journalNotWrittenAtQuitFix,
      logPath: Log.fileURL.path)
  }

  /// Combines the first restore with evidence served by its final write.
  ///
  /// A settlement report's missing list is final for every selected window,
  /// while its restored count covers only the extra passes. Without such a
  /// pass the first restore's own report is still the final one.
  private static func merged(_ first: RestoreReport, settlement: RestoreReport?, movedFromDisplays: Int) -> RestoreReport {
    let unreadable = (first.unreadableEvidence ?? []) + (settlement?.unreadableEvidence ?? [])
    let conflicted = (first.conflictedEvidence ?? []) + (settlement?.conflictedEvidence ?? [])
    guard let settlement else {
      return RestoreReport(
        restored: first.restored + movedFromDisplays, missing: first.missing, unreadableEvidence: first.unreadableEvidence,
        conflictedEvidence: first.conflictedEvidence)
    }
    return RestoreReport(
      restored: first.restored + settlement.restored + movedFromDisplays, missing: settlement.missing,
      unreadableEvidence: unreadable.isEmpty ? nil : unreadable, conflictedEvidence: conflicted.isEmpty ? nil : conflicted)
  }

  /// Looks at the keeper's displays once every window on record is back,
  /// and lets them go when nothing sits on them. Called by both tries of a
  /// restore.
  ///
  /// - Returns: No failure when the displays are gone, or there were none.
  ///   Otherwise what to report: a window is still on one of them, or nobody
  ///   could say what is on them. Either way the displays are kept, and
  ///   "every window is back" must not be the answer. With it, how many
  ///   windows without a record came back from the displays.
  private static func lookAtDisplays(heldBy keeper: KeeperClient, layout: PathLayout) -> (failure: MSFailure?, moved: Int) {
    guard let result = DisplayAdapter.letGoOfDisplays(heldBy: keeper) else {
      // No keeper, no displays: they went with it, and nothing is left to look at.
      guard KeeperClient.isRunning(layout: layout) else { return (nil, 0) }
      // A keeper that runs and did not say what it holds, or a window list
      // that could not be read: an unknown number of windows is not zero.
      Log.error("restore-only: nobody could say what is on the tool's displays; they are kept")
      let unknown = MSFailure(
        .partialRestore, what: Strings.Failures.displaysNotLookedAt, leftChanged: Strings.Failures.displaysNotLookedAtLeft,
        fix: Strings.Failures.windowsLeftOnDisplaysFix)
      return (unknown, 0)
    }
    if result.moved > 0 || result.left > 0 {
      Log.info("restore-only: brought \(result.moved) windows without a record back from the tool's displays; \(result.left) are still there")
    }
    guard result.left > 0 else {
      // Nothing is left on them. They are gone when the keeper said so, or
      // when no keeper runs any more: they went with it. A keeper that runs
      // and did not confirm may still hold them, and "the displays are gone"
      // is not known.
      guard !result.removed, KeeperClient.isRunning(layout: layout) else { return (nil, result.moved) }
      Log.error("restore-only: the keeper did not confirm that the empty displays are gone")
      let unconfirmed = MSFailure(
        .partialRestore, what: Strings.Failures.displaysNotConfirmedGone, leftChanged: Strings.Failures.displaysNotConfirmedGoneLeft,
        fix: Strings.Failures.displaysNotConfirmedGoneFix)
      return (unconfirmed, result.moved)
    }
    let stillThere = MSFailure(
      .partialRestore, what: Strings.Failures.windowsLeftOnDisplays(result.left), leftChanged: Strings.Failures.windowsLeftOnDisplaysLeft,
      fix: Strings.Failures.windowsLeftOnDisplaysFix)
    return (stillThere, result.moved)
  }

  /// Tells the user what happened; the process ends when the notice closes.
  ///
  /// It returns to the run loop that ``run(afterCrash:)`` started. It must
  /// not start a run loop of its own: it is called from a block of the main
  /// queue, and the main queue runs no further block (the timer that closes
  /// the notice among them) until that block returns.
  ///
  /// - Parameters:
  ///   - outcome: What the restore did.
  ///   - afterCrash: Whether the notice speaks of an agent that ended
  ///     unexpectedly. `false` for the second try of such a run.
  ///   - byCommandLine: Whether `multi-scale restore` started this run. Its
  ///     answer is the terminal's, so nothing is shown on screen and the
  ///     process ends at once.
  private static func finish(_ outcome: Outcome, afterCrash: Bool, byCommandLine: Bool) {
    switch outcome.result {
    case .failure(let failure):
      leaveResult(.failed(failure))
      FileHandle.standardError.write(Data((failure.terminalLines().joined(separator: "\n") + "\n").utf8))
      Log.error("restore-only: \(failure.code.rawValue): \(failure.what)")
      Log.flush()
      // Started by the keeper after a crash, nobody reads this process's
      // output: the user is told on screen, and the process ends with the
      // notice. That also holds for the second try of such a run.
      guard !byCommandLine else { exit(failure.exitCode) }
      // With every window where it belongs and only the record unwritten,
      // "could not put your windows back" would be untrue: the notice is
      // about the record. Any other failure is told as an unexpected end
      // only by the run after a crash: not after a quit the user chose, and
      // not a second time by the second try.
      let content =
        outcome.onlyTheRecordIsOwed
        ? NoticeContent(text: Strings.Notices.recordNotSaved, detail: Strings.Notices.recordNotSavedDetail, action: nil, isSticky: true)
        : NoticeContent(
          text: Strings.Notices.restoreFailed(afterCrash: afterCrash), detail: Strings.Notices.restoreFailedDetail(failure.code), action: nil,
          isSticky: true)
      NoticePresenter.shared.show(content) { _ in exit(failure.exitCode) }
    case .success(let report):
      leaveResult(reply(for: report))
      print(CLIRenderer.text(ControlReply(restore: report)).out.joined(separator: "\n"))
      // A restore that the command line asked for needs no notice, complete
      // or not: the terminal says it, with the windows that are still away.
      // A notice would also keep this process, and with it `multi-scale
      // restore` and the scripts that call it, waiting for somebody to
      // close it.
      guard !byCommandLine else {
        Log.flush()
        exit(report.isComplete ? 0 : MSCode.partialRestore.exitCode)
      }
      // A second try that brought every window back has nothing left to
      // say. Neither has the run after a quit whose record could not be
      // written: the agent put the windows back itself before it ended, and
      // what it could not do, the record, is done now. "multi-scale quit
      // unexpectedly. Your windows are back." would tell of a crash to a
      // user who chose Quit. Only a run after a crash tells of one, whatever
      // it found: where the windows are says nothing about how the agent ended.
      guard afterCrash || !report.isComplete else {
        Log.info("restore-only: every window is back and the record is written; nothing to tell")
        Log.flush()
        exit(0)
      }
      // After a crash the user is told, on screen, that the windows are back.
      Log.info("restore-only: showing the notice")
      NoticePresenter.shared.showRestoreNotice(report, afterCrash: afterCrash) { retry in
        if retry {
          // "Try again": bring each app forward, restore, and tell again.
          DispatchQueue.global(qos: .userInitiated).async {
            let second = retryStranded()
            DispatchQueue.main.async { finish(second, afterCrash: false, byCommandLine: false) }
          }
        } else {
          Log.info("restore-only: ending")
          Log.flush()
          exit(report.isComplete ? 0 : MSCode.partialRestore.exitCode)
        }
      }
    }
  }

  /// Brings each app with a stranded window forward and restores again.
  ///
  /// By the engine of the first try (``firstTry``), which knows which windows
  /// are still away, whatever the record on disk says.
  ///
  /// - Returns: What the second try did.
  private static func retryStranded() -> Outcome {
    let layout = PathLayout.current
    // "Try again" is offered only after a first try that read the record.
    guard let (engine, keeper) = firstTry else {
      return Outcome(result: .failure(MSFailure(.partialRestore, what: Strings.Failures.displaysNotLookedAt)))
    }
    try? keeper.connect(role: .restore, startIfNeeded: false)
    defer { keeper.disconnect() }
    // In this mode no app is zoomed and every entry is owed, also one whose
    // "waiting" mark the first try could not write.
    let outcome = engine.retryUnresolved(includingActive: true)
    // As at the first try, evidence imported by the last write is served
    // before either the displays or the answer are final.
    let settlement = engine.writeJournalNowRestoringImportedEntries(tries: 5, pause: { usleep(250_000) })
    let unwritten = journalNotWritten(by: engine, written: settlement.written)
    // With every window back, the displays go, once nothing sits on them. A
    // window that is on no record and still sits there keeps them, and is
    // told like at the first try: "every window is back" would be wrong.
    let looked: (failure: MSFailure?, moved: Int) = engine.currentJournal.outstanding.isEmpty ? lookAtDisplays(heldBy: keeper, layout: layout) : (nil, 0)
    if let stranded = looked.failure { return Outcome(result: .failure(stranded)) }
    let report = merged(outcome, settlement: settlement.report, movedFromDisplays: looked.moved)
    // As at the first try: a window that is still away comes before the record.
    if let unreadable = report.unreadableEvidence, !unreadable.isEmpty {
      return Outcome(
        result: .failure(
          MSFailure(
            .partialRestore, what: Strings.Failures.displacedEvidenceUnreadable(names: unreadable, restored: report.restored),
            leftChanged: Strings.Failures.recordUnreadableLeft, fix: Strings.Failures.recordUnreadableFix,
            logPath: Log.fileURL.path)))
    }
    if let conflicted = report.conflictedEvidence, !conflicted.isEmpty {
      return Outcome(
        result: .failure(
          MSFailure(
            .partialRestore, what: Strings.Failures.displacedEvidenceConflicting(names: conflicted, restored: report.restored),
            leftChanged: Strings.Failures.recordUnreadableLeft, fix: Strings.Failures.recordConflictedFix,
            logPath: Log.fileURL.path)))
    }
    if let unwritten, report.isComplete { return Outcome(result: .failure(unwritten), onlyTheRecordIsOwed: true) }
    return Outcome(result: .success(report))
  }

  /// A restore's report as the reply the command line prints: a failure with
  /// MS5001 when a window is still away.
  private static func reply(for report: RestoreReport) -> ControlReply {
    guard !report.isComplete else { return ControlReply(restore: report) }
    var reply = ControlReply.failed(MSFailure(.partialRestore, what: Strings.Failures.partialRestore(report)))
    reply.restore = report
    return reply
  }

  /// Leaves this run's result where `multi-scale restore` reads it.
  ///
  /// That command starts this run through Launch Services, where it sees
  /// neither the exit code nor the output. The file holds no window title.
  private static func leaveResult(_ reply: ControlReply) {
    let data = Data(CLIRenderer.json(reply).utf8)
    // The command trusts only the private temporary file. Write it whenever
    // it exists, not only when the state folder refuses the public copy.
    if let resultFallbackURL { try? AtomicFile.write(data, to: resultFallbackURL) }
    try? AtomicFile.write(data, to: resultURL)
  }

  /// The file this run's result goes to. Set once, before anything else runs.
  nonisolated(unsafe) private static var resultURL = PathLayout.current.restoreResultURL
  /// Where the result goes when ``resultURL`` cannot be written, for a run
  /// that `multi-scale restore` asked for. Set once, with ``resultURL``.
  nonisolated(unsafe) private static var resultFallbackURL: URL?
}
