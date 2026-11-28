import AppKit
import MultiScaleCore

/// Restore-only mode: put every window back from the journal, then exit.
///
/// The keeper starts the tool in this mode when the agent ended without
/// restoring, and `multi-scale restore` starts it when no agent runs. It
/// needs Accessibility only. It uses the same engine and the same restore
/// path as an ordinary reset; it just has no picture and no event tap.
enum RestoreOnly {
  /// Runs the restore and ends the process.
  ///
  /// - Parameter afterCrash: Whether the agent ended unexpectedly, which
  ///   decides the wording of the notice.
  static func run(afterCrash: Bool) -> Never {
    let layout = PathLayout.current
    // The same lock as the agent's: a running agent owns the journal and
    // restores at its own start, so this process has nothing to do.
    guard let lock = FileLock(url: layout.agentLockURL) else { exit(0) }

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
    if let failure = engine.startupFailure { return .failure(failure) }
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
      FileHandle.standardError.write(Data((failure.terminalLines().joined(separator: "\n") + "\n").utf8))
      Log.flush()
      exit(failure.exitCode)
    case .success(let report):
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
    keeper.disconnect()
    return outcome
  }
}
