import Foundation
import MultiScaleCore

/// The command line as a thin client.
///
/// It needs no permission of its own. When the agent runs it asks the agent
/// over the control socket. When no agent runs, `status` and `doctor` report
/// what can be known from here, and `restore` starts the app in restore-only
/// mode, so that the app's own Accessibility grant applies and not the
/// terminal's.
enum CommandLineClient {
  /// Runs one command and returns its exit code. Never prompts.
  static func run(_ command: CLICommand) -> Int32 {
    switch command {
    case .version:
      print("multi-scale \(MultiScaleVersion.current)")
      return 0
    case .help(let topic):
      return help(topic)
    case .status(let json):
      return finish(ask(ControlRequest(command: .status)) ?? offlineStatus(), json: json)
    case .zoom(let app, let action, let json):
      // A wrong action is a mistake of this command line. It is said at
      // once, also when no agent runs: "start the agent" would only lead to
      // the same mistake one step later.
      if case .failure(let failure) = ControlParsing.action(action) { return finish(.failed(failure), json: json) }
      return finish(ask(ControlRequest(command: .zoom, app: app, action: action)) ?? notRunning(), json: json)
    case .doctor(let json):
      return finish(ask(ControlRequest(command: .doctor)) ?? offlineDoctor(), json: json)
    case .quit(let json):
      return finish(ask(ControlRequest(command: .quit)) ?? notRunning(), json: json)
    case .restore(let json):
      return finish(ask(ControlRequest(command: .restore)) ?? offlineRestore(), json: json)
    case .agent, .restoreOnly, .gallery:
      // Handled by main before the client is reached.
      return 1
    }
  }

  /// Sends one request to the agent.
  ///
  /// - Returns: The reply, or `nil` when no agent listens.
  private static func ask(_ request: ControlRequest) -> ControlReply? {
    guard let connection = try? UnixSocket.connect(to: PathLayout.current.agentSocketPath, timeout: 5) else { return nil }
    defer { close(connection) }
    guard (try? UnixSocket.send(request, on: connection)) != nil else { return nil }
    // A zoom or a restore can take longer than the connect limit.
    UnixSocket.setTimeout(60, on: connection)
    return try? UnixSocket.receive(ControlReply.self, from: connection)
  }

  /// Prints a reply as text or JSON and returns its exit code.
  private static func finish(_ reply: ControlReply, json: Bool) -> Int32 {
    var reply = reply
    // Every failure says which build and which macOS it came from, unless it
    // already says more: a permission is granted to one exact build.
    if reply.failure != nil, reply.failure?.context == nil { reply.failure?.context = context() }
    if json {
      print(CLIRenderer.json(reply))
    } else {
      let text = CLIRenderer.text(reply)
      if !text.out.isEmpty { print(text.out.joined(separator: "\n")) }
      if !text.err.isEmpty { FileHandle.standardError.write(Data((text.err.joined(separator: "\n") + "\n").utf8)) }
    }
    return reply.exitCode
  }

  private static func help(_ topic: String?) -> Int32 {
    guard let topic else {
      print(CLI.help())
      return 0
    }
    guard let text = CLI.help(for: topic) else {
      let error = UsageError("unknown command \"\(topic)\"", fix: "run `multi-scale --help` to list the commands")
      FileHandle.standardError.write(Data((error.terminalLines().joined(separator: "\n") + "\n").utf8))
      return UsageError.exitCode
    }
    print(text)
    return 0
  }

  private static func notRunning() -> ControlReply {
    // An installed app is opened by its name. A build in a checkout is not
    // an app, so `open -a` would not find it: it is started from the checkout.
    let fix = AppLocation.bundlePath == nil ? Strings.Failures.startDevelopmentAgent : nil
    return .failed(MSFailure(.agentNotRunning, what: Strings.Failures.agentNotRunning, fix: fix))
  }

  /// The build and the macOS version, for a failure's context line.
  private static func context() -> String {
    let version = ProcessInfo.processInfo.operatingSystemVersion
    let build = AppLocation.bundlePath ?? "a development build"
    return "multi-scale \(MultiScaleVersion.current) (\(build)), macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"
  }

  /// What can be said about the tool's state while no agent runs.
  private static func offlineStatus() -> ControlReply {
    let journal = (try? FileJournalStore(url: PathLayout.current.journalURL).load()) ?? Journal()
    let status = StatusReport(
      agentRunning: false, windowsAwayFromHome: journal.outstanding.count,
      windowsWaitingForRestore: journal.entries.filter { $0.state == .unresolved }.count)
    return ControlReply(exitCode: MSCode.agentNotRunning.exitCode, status: status)
  }

  private static func offlineDoctor() -> ControlReply {
    let report = Doctor.report(agent: nil)
    return ControlReply(exitCode: report.isHealthy ? 0 : MSCode.accessibilityNotGranted.exitCode, doctor: report)
  }

  /// Restores without an agent: starts the app in restore-only mode and
  /// reads the journal afterwards to say what happened.
  private static func offlineRestore() -> ControlReply {
    let store = FileJournalStore(url: PathLayout.current.journalURL)
    let before: Journal
    do {
      before = try store.load()
    } catch JournalError.unreadable(let keptAt) {
      return .failed(MSFailure(.partialRestore, what: Strings.Failures.journalUnreadable(keptAt)))
    } catch {
      return .failed(MSFailure(.unexpected, what: Strings.Failures.unexpected("\(error)")))
    }
    guard !before.outstanding.isEmpty else { return ControlReply(restore: RestoreReport()) }

    let process = Process()
    if let bundlePath = AppLocation.bundlePath {
      // Through Launch Services, so that the app's own grant applies, also
      // when the command was started through the link on the PATH.
      process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      process.arguments = ["-W", "-n", "-a", bundlePath, "--args", "restore-only"]
    } else {
      process.executableURL = AppLocation.executableURL
      process.arguments = ["restore-only"]
    }
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      process.waitUntilExit()
    } catch {
      return .failed(MSFailure(.unexpected, what: Strings.Failures.unexpected("restore-only could not be started: \(error.localizedDescription)")))
    }

    let after = (try? store.load()) ?? Journal()
    let missing = after.outstanding.map { RestoreReport.Missing(appName: $0.appName, bundleID: $0.bundleID, title: "") }
    let report = RestoreReport(restored: before.outstanding.count - missing.count, missing: missing)
    if report.isComplete { return ControlReply(restore: report) }
    var reply = ControlReply.failed(MSFailure(.partialRestore, what: Strings.Failures.partialRestore(report)))
    reply.restore = report
    return reply
  }
}
