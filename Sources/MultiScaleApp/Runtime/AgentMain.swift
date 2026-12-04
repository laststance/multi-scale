import AppKit
import MultiScaleCore

/// Starts the menu bar agent.
enum AgentMain {
  /// Kept alive for the life of the process.
  nonisolated(unsafe) private static var runtime: AgentRuntime?
  nonisolated(unsafe) private static var signalSources: [DispatchSourceSignal] = []
  nonisolated(unsafe) private static var interface: Interface?
  nonisolated(unsafe) private static var automationDelegate: AutomationDelegate?

  /// Runs the agent until it quits.
  ///
  /// - Parameters:
  ///   - foreground: Run in this process even when started from a terminal.
  ///   - verbose: Print the log to stderr as well.
  static func run(foreground: Bool, verbose: Bool) -> Never {
    Log.verbose = verbose
    relaunchThroughLaunchServicesIfNeeded(foreground: foreground, verbose: verbose)

    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)

    let runtime = AgentRuntime()
    self.runtime = runtime
    let automationDelegate = AutomationDelegate(runtime: runtime)
    self.automationDelegate = automationDelegate
    application.delegate = automationDelegate
    // The interface owns the presenter and the event tap; the engine gets
    // them through the runtime before it starts.
    let interface = Interface(runtime: runtime)
    self.interface = interface

    do {
      guard try runtime.start() else {
        print("multi-scale is already running")
        exit(0)
      }
    } catch {
      // Not "already running": the state folder cannot be used, so nothing
      // could be recorded and nothing may be zoomed. Or the folder is fine
      // and the control socket is not: then
      // that is what is said, with the folder the socket lives in.
      let failure: MSFailure
      if case AgentRuntime.StartError.controlSocket(let reason) = error {
        let folder = URL(fileURLWithPath: PathLayout.current.agentSocketPath).deletingLastPathComponent().path
        failure = MSFailure(
          .unexpected, what: Strings.Failures.controlSocketUnusable("\(reason)"), leftChanged: Strings.Failures.didNotStart,
          fix: Strings.Failures.controlSocketUnusableFix(folder))
      } else {
        failure = MSFailure(
          .unexpected, what: Strings.Failures.stateFolderUnusable("\(error)"), leftChanged: Strings.Failures.didNotStart,
          fix: Strings.Failures.stateFolderUnusableFix(PathLayout.current.stateDirectory.path))
      }
      FileHandle.standardError.write(Data((failure.terminalLines().joined(separator: "\n") + "\n").utf8))
      Log.error("the agent could not start: \(error)")
      Log.flush()
      // Started from the Finder or at login, nobody reads this process's
      // output: there it is said on screen. In a terminal the lines above do.
      // Not with --foreground either: that is a terminal or a script (the
      // gates), whose output may go to a file, and an alert that waits for a
      // click would keep the process from ending with its exit code.
      if isatty(STDERR_FILENO) == 0, !foreground {
        let alert = NSAlert()
        alert.alertStyle = .critical
        alert.messageText = Strings.Failures.couldNotStart
        alert.informativeText = failure.what + "\n\n" + failure.fix
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
      }
      exit(failure.exitCode)
    }
    interface.start()

    // A termination signal restores every window before the process ends.
    for number in [SIGTERM, SIGINT, SIGHUP] {
      signal(number, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
      source.setEventHandler { runtime.quit() }
      source.resume()
      signalSources.append(source)
    }

    application.run()
    exit(0)
  }

  /// The running agent for Shortcuts actions, which execute inside this process.
  static var automationRuntime: AgentRuntime? { runtime }

  /// An installed app that is started from a terminal is started again
  /// through Launch Services, so that it runs under its own permission
  /// grants and not under the terminal's. A development build runs in place.
  private static func relaunchThroughLaunchServicesIfNeeded(foreground: Bool, verbose: Bool) {
    // A parent other than launchd means a shell or a script started us.
    guard !foreground, let bundlePath = AppLocation.bundlePath, getppid() != 1 else { return }
    if verbose {
      // The agent that Launch Services starts has no terminal: its lines
      // could not be seen here. Said instead of being dropped without a word.
      let note = "multi-scale: --verbose prints here only together with --foreground; the log is at \(Redaction.pathForReport(Log.fileURL.path))\n"
      FileHandle.standardError.write(Data(note.utf8))
    }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    process.arguments = AppLocation.stateFolderForOpen + ["-a", bundlePath]
    do {
      try process.run()
    } catch {
      // Nothing was started, so there is no exit status to hand on.
      let failure = MSFailure(.unexpected, what: Strings.Failures.launchServicesStartFailed(error.localizedDescription))
      FileHandle.standardError.write(Data((failure.terminalLines().joined(separator: "\n") + "\n").utf8))
      exit(failure.exitCode)
    }
    process.waitUntilExit()
    exit(process.terminationStatus)
  }
}
