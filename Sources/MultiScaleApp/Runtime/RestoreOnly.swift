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

  /// Runs the restore and ends the process.
  ///
  /// - Parameter afterCrash: Whether the agent ended unexpectedly, which
  ///   decides the wording of the notice.
  static func run(afterCrash: Bool) -> Never {
    let layout = PathLayout.current
    // The same lock as the agent's: a running agent owns the journal and
    // restores at its own start, so this process has nothing to do.
    let lock: FileLock
    do {
      var taken = try FileLock.take(url: layout.agentLockURL)
      // Started by the keeper, this run can be ahead of the agent's end: an
      // agent whose quit left windows away closes its connection first and
      // lets go of the lock only when its process is gone. A few seconds
      // cover that. An agent that is really alive keeps the lock, and this
      // run ends as before.
      var waited = 0.0
      while taken == nil, afterCrash, waited < lockWait {
        usleep(100_000)
        waited += 0.1
        taken = try FileLock.take(url: layout.agentLockURL)
      }
      guard let taken else { exit(lockBusyExitCode) }
      lock = taken
    } catch {
      // Not "an agent is at work": the lock cannot be taken by anybody, so
      // the journal cannot be owned and nothing can be restored from here.
      let failure = MSFailure(
        .unexpected, what: Strings.Failures.stateFolderUnusable("\(error)"),
        leftChanged: "unknown; the record of moved windows could not be claimed",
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
      let outcome = restore(layout: layout, afterCrash: afterCrash)
      DispatchQueue.main.async {
        _ = lock
        finish(outcome, afterCrash: afterCrash)
      }
    }
    application.run()
    exit(0)
  }

  /// The restore itself, off the main thread.
  private static func restore(layout: PathLayout, afterCrash: Bool) -> Result<RestoreReport, MSFailure> {
    guard AXIsProcessTrusted() else {
      return .failure(MSFailure(.accessibilityNotGranted, what: Strings.Failures.accessibilityMissing))
    }
    let keeper = KeeperClient(layout: layout)
    try? keeper.connect(role: .restore, startIfNeeded: false)
    let journal = FileJournalStore(url: layout.journalURL)
    let levels = (try? journal.load())?.levels ?? []
    let pointer = RestoringPointer(levels: levels)
    // The pointer first: on a virtual display nobody can see it.
    for record in levels { pointer.leave(level: record.key) }

    let engine = ZoomEngine(
      ports: EnginePorts(
        apps: WorkspaceApps(), windows: AccessibilityWindows(), displays: DisplayAdapter(keeper: keeper),
        presentation: NullPresentation(), pointer: pointer, permissions: SystemPermissions(), journal: journal,
        settings: FileSettingsStore(url: layout.settingsURL)))
    if let failure = engine.startupFailure {
      // The record could not be read, so nobody knows which windows are
      // away. Those on the tool's displays come back onto the screen, and
      // only then do the displays go: a display that goes with a window on
      // it sends that window to the first desktop.
      let moved = DisplayAdapter.evacuateAllVirtualDisplays()
      Log.info("restore-only: brought \(moved) windows back from the tool's displays, without their record")
      _ = try? keeper.request(.removeAllDisplays)
      keeper.disconnect()
      return .failure(failure)
    }
    let outcome = engine.restoreAll(reason: afterCrash ? .afterCrash : .userRequest)
    // With every window back, displays that are still held are of no use.
    if engine.currentJournal.outstanding.isEmpty { _ = try? keeper.request(.removeAllDisplays) }
    keeper.disconnect()
    Log.info("restore-only: restored \(outcome.restored) of \(outcome.total) windows")
    return .success(outcome)
  }

  /// Tells the user what happened; the process ends when the notice closes.
  ///
  /// It returns to the run loop that ``run(afterCrash:)`` started. It must
  /// not start a run loop of its own: it is called from a block of the main
  /// queue, and the main queue runs no further block (the timer that closes
  /// the notice among them) until that block returns.
  private static func finish(_ outcome: Result<RestoreReport, MSFailure>, afterCrash: Bool) {
    switch outcome {
    case .failure(let failure):
      leaveResult(.failed(failure))
      FileHandle.standardError.write(Data((failure.terminalLines().joined(separator: "\n") + "\n").utf8))
      Log.error("restore-only: \(failure.code.rawValue): \(failure.what)")
      Log.flush()
      // Started by the keeper after a crash, nobody reads this process's
      // output: the user is told on screen, and the process ends with the notice.
      guard afterCrash else { exit(failure.exitCode) }
      let content = NoticeContent(
        text: Strings.Notices.restoreFailed, detail: Strings.Notices.restoreFailedDetail(failure.code), action: nil, isSticky: true)
      NoticePresenter.shared.show(content) { _ in exit(failure.exitCode) }
    case .success(let report):
      leaveResult(reply(for: report))
      print(CLIRenderer.text(ControlReply(restore: report)).out.joined(separator: "\n"))
      // A complete restore that the user asked for needs no notice: the terminal said it.
      guard afterCrash || !report.isComplete else {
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
            DispatchQueue.main.async { finish(.success(second), afterCrash: false) }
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
  private static func retryStranded() -> RestoreReport {
    let layout = PathLayout.current
    let keeper = KeeperClient(layout: layout)
    try? keeper.connect(role: .restore, startIfNeeded: false)
    let engine = ZoomEngine(
      ports: EnginePorts(
        apps: WorkspaceApps(), windows: AccessibilityWindows(), displays: DisplayAdapter(keeper: keeper),
        presentation: NullPresentation(), pointer: RestoringPointer(levels: []), permissions: SystemPermissions(),
        journal: FileJournalStore(url: layout.journalURL), settings: FileSettingsStore(url: layout.settingsURL)))
    let outcome = engine.retryUnresolved()
    // With every window back, displays that are still held are of no use.
    if engine.currentJournal.outstanding.isEmpty { _ = try? keeper.request(.removeAllDisplays) }
    keeper.disconnect()
    return outcome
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
    try? AtomicFile.write(Data(CLIRenderer.json(reply).utf8), to: PathLayout.current.restoreResultURL)
  }
}
