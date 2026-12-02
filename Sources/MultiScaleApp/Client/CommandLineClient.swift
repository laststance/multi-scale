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
      return finish(ask(ControlRequest(command: .status), offline: offlineStatus), json: json)
    case .zoom(let app, let action, let json):
      // A wrong action is a mistake of this command line. It is said at
      // once, also when no agent runs: "start the agent" would only lead to
      // the same mistake one step later.
      if case .failure(let failure) = ControlParsing.action(action) { return finish(.failed(failure), json: json) }
      return finish(ask(ControlRequest(command: .zoom, app: app, action: action), offline: notRunning), json: json)
    case .doctor(let json):
      return finish(ask(ControlRequest(command: .doctor), offline: offlineDoctor), json: json)
    case .quit(let json):
      return finish(ask(ControlRequest(command: .quit), offline: notRunning), json: json)
    case .restore(let json):
      return finish(ask(ControlRequest(command: .restore), offline: offlineRestore), json: json)
    case .agent, .restoreOnly, .gallery:
      // Handled by main before the client is reached.
      return 1
    }
  }

  /// Sends one request to the agent.
  ///
  /// "Nobody listens" and "an agent took the request and did not answer" are
  /// two things. Only the first may fall back to what can be done without an
  /// agent: the second means that an agent is at work, with the journal in
  /// its hands, and a second process must not start on the same windows.
  ///
  /// - Parameters:
  ///   - request: What to ask.
  ///   - offline: What to answer when no agent listens.
  /// - Returns: The agent's reply, the offline answer, or MS9001 when an
  ///   agent took the request and no reply could be read.
  private static func ask(_ request: ControlRequest, offline: () -> ControlReply) -> ControlReply {
    let layout = PathLayout.current
    guard let connection = connectToAgent(layout: layout) else { return offlineReplyWhenNoAgent(layout: layout, offline: offline) }
    defer { close(connection) }
    var request = request
    request.installation = layout.installationIdentifier
    // Somebody took the connection, so an agent is there. A request that
    // cannot be written is then not "nobody listens": the agent may have
    // answered already (it turns a caller away when it is busy) and closed.
    // What it said is read; without it the answer is "did not answer".
    if (try? UnixSocket.send(request, on: connection)) != nil {
      // A zoom or a restore can take longer than the connect limit.
      UnixSocket.setTimeout(60, on: connection)
    }
    if let reply = try? UnixSocket.receive(ControlReply.self, from: connection) { return reply }
    return .failed(
      MSFailure(
        .unexpected, what: Strings.Failures.agentDidNotAnswer, leftChanged: Strings.Failures.agentMayStillWork,
        fix: Strings.Failures.agentDidNotAnswerFix))
  }

  /// Connects to the modern endpoint first and to the endpoint of a surviving
  /// previous-version agent second.
  static func connectToAgent(layout: PathLayout) -> Int32? {
    for path in layout.agentSocketPaths {
      // The in-folder legacy endpoint names this installation only when its
      // ownership lock is held and the endpoint is really its socket. A link
      // there can otherwise deliver quit or restore to another installation.
      let expectedVerification = path == layout.legacyAgentSocketPath ? layout.legacyEndpointVerification(at: path, lockURL: layout.agentLockURL) : nil
      if path == layout.legacyAgentSocketPath, expectedVerification == nil { continue }
      guard let connection = try? UnixSocket.connect(to: path, timeout: 5) else { continue }
      if let expectedVerification,
        layout.legacyEndpointVerification(at: path, lockURL: layout.agentLockURL) != expectedVerification
      {
        close(connection)
        continue
      }
      return connection
    }
    return nil
  }

  /// What a command answers when no endpoint accepted a connection.
  ///
  /// A surviving previous-version agent whose only endpoint cannot be trusted
  /// is not "no agent": no offline restore or status may speak over its lock.
  static func offlineReplyWhenNoAgent(layout: PathLayout, offline: () -> ControlReply) -> ControlReply {
    if let unreachable = unreachableAgentAfterUpgrade(layout: layout) { return unreachable }
    return offline()
  }

  /// Prints a reply as text or JSON and returns its exit code.
  private static func finish(_ reply: ControlReply, json: Bool) -> Int32 {
    var reply = reply
    // Every failure says which build and which macOS it came from, unless it
    // already says more: a permission is granted to one exact build. And an
    // unexpected one names the log, which its fix asks the reader to attach.
    if let failure = reply.failure { reply.failure = failure.completed(context: context(), logPath: Log.fileURL.path) }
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
      let error = UsageError(Strings.Failures.unknownCommand(topic), fix: Strings.Failures.unknownCommandFix)
      FileHandle.standardError.write(Data((error.terminalLines().joined(separator: "\n") + "\n").utf8))
      return UsageError.exitCode
    }
    print(text)
    return 0
  }

  private static func notRunning() -> ControlReply {
    if let unreachable = unreachableAgentAfterUpgrade(layout: .current) { return unreachable }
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

  /// Whether the lock proves that a previous-version agent survives at an
  /// endpoint this version must not trust. `nil` from the lock probe is held
  /// for this purpose: claiming that nobody runs would be a guess.
  static func unreachableAgentAfterUpgrade(layout: PathLayout) -> ControlReply? {
    guard FileLock.isHeld(url: layout.agentLockURL) != false else { return nil }
    return .failed(
      MSFailure(
        .agentUnreachableAfterUpgrade, what: Strings.Failures.agentUnreachableAfterUpgrade,
        leftChanged: "nothing; the previous-version agent keeps running"))
  }

  /// What can be said about the tool's state while no agent runs.
  private static func offlineStatus() -> ControlReply {
    if let unreachable = unreachableAgentAfterUpgrade(layout: .current) { return unreachable }
    let journal: Journal
    let store = FileJournalStore(url: PathLayout.current.journalURL)
    do {
      journal = try store.load()
      // Side evidence that would not decode can be the only record of a
      // window still away: an empty count here would be a guess.
      if !store.unreadableDisplacedEvidenceNames.isEmpty {
        return .failed(
          MSFailure(
            .partialRestore, what: Strings.Failures.displacedEvidenceUnreadable(names: store.unreadableDisplacedEvidenceNames, restored: 0),
            leftChanged: Strings.Failures.recordUnreadableLeft, fix: Strings.Failures.recordUnreadableStatusFix))
      }
    } catch JournalError.unreadable(let path) {
      // "0 windows away" would be a guess. This command only reads, so the
      // file stays where it is for `multi-scale restore`.
      return .failed(
        MSFailure(
          .partialRestore, what: Strings.Failures.journalUnreadableInPlace(path), leftChanged: Strings.Failures.recordUnreadableLeft,
          fix: Strings.Failures.recordUnreadableStatusFix))
    } catch {
      return .failed(MSFailure(.unexpected, what: Strings.Failures.unexpected("\(error)")))
    }
    let status = StatusReport(
      agentRunning: false, windowsAwayFromHome: journal.outstanding.count,
      windowsWaitingForRestore: journal.entries.filter { $0.state == .unresolved }.count)
    return ControlReply(exitCode: MSCode.agentNotRunning.exitCode, status: status)
  }

  private static func offlineDoctor() -> ControlReply {
    let report = Doctor.report(agent: nil)
    return ControlReply(exitCode: report.isHealthy ? 0 : MSCode.accessibilityNotGranted.exitCode, doctor: report)
  }

  /// Removes one result file without ever descending into a directory.
  ///
  /// `unlinkat` without `AT_REMOVEDIR` unlinks a regular file or a symbolic
  /// link itself and refuses a directory. The parent is opened first so the
  /// operation names one entry inside the intended directory rather than
  /// recursively deleting whatever a replacement path now holds.
  static func removeFileIfPresent(at url: URL) {
    let directory = open(url.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
    guard directory >= 0 else { return }
    defer { close(directory) }
    unlinkat(directory, url.lastPathComponent, 0)
  }

  /// A bounded read of a regular file, never following a link at its name.
  ///
  /// The restore result is small state, and reading it must not turn a link or
  /// endless special file into the command's answer.
  private static func boundedRegularFileData(at url: URL) -> Data? {
    let descriptor = open(url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
    guard descriptor >= 0 else { return nil }
    defer { close(descriptor) }
    var info = stat()
    guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_size >= 0,
      info.st_size <= 1_048_576
    else { return nil }
    var data = Data()
    data.reserveCapacity(Int(info.st_size))
    var buffer = [UInt8](repeating: 0, count: 8192)
    while data.count < Int(info.st_size) {
      let count = read(descriptor, &buffer, min(buffer.count, Int(info.st_size) - data.count))
      guard count > 0 else { return nil }
      data.append(contentsOf: buffer.prefix(count))
    }
    return data
  }

  /// Restores without an agent: starts the app in restore-only mode and
  /// reads the journal afterwards to say what happened.
  private static func offlineRestore() -> ControlReply {
    let layout = PathLayout.current
    let store = FileJournalStore(url: layout.journalURL)
    var before = Journal()
    var unreadable = false
    do {
      before = try store.load()
      // Side evidence that would not decode can be the only sign of a window
      // still away: the restore has to run even when the record reads empty.
      if !store.unreadableDisplacedEvidenceNames.isEmpty { unreadable = true }
    } catch JournalError.unreadable {
      // Restore-only owns the journal: it moves the file aside and brings
      // back what it finds on the tool's displays. It still has to run.
      unreadable = true
    } catch {
      return .failed(MSFailure(.unexpected, what: Strings.Failures.unexpected("\(error)")))
    }
    // A keeper that runs without an agent holds displays, and they are the
    // lasting sign that a window may still be away, also when the record
    // names none: the record of such a window can have been lost in an
    // earlier run. Restore-only looks at the displays before they go.
    guard unreadable || !before.outstanding.isEmpty || KeeperClient.isRunning(layout: layout) else {
      return ControlReply(restore: RestoreReport())
    }
    // Whether the run is for the keeper's displays alone: the record can be
    // read and names no window.
    let forDisplaysAlone = !unreadable && before.outstanding.isEmpty

    // The run leaves its result in a file of this command's own: a second
    // `multi-scale restore` has another, whenever it is started, and neither
    // reads or removes the other's. What is found there is this run's answer.
    let asker = RestoreAsker()
    // The sole trusted channel is the verified per-user temporary file. The
    // state folder can be writable by another account, so even a file with
    // this run's unique name there proves nothing about the restore.
    let trustedAnswer = layout.restoreResultFallbackURL(askedBy: asker)
    let cleanup = [layout.restoreResultURL(askedBy: asker), trustedAnswer].compactMap { $0 }
    defer { for file in cleanup { removeFileIfPresent(at: file) } }
    let process = Process()
    if let bundlePath = AppLocation.bundlePath {
      // Through Launch Services, so that the app's own grant applies, also
      // when the command was started through the link on the PATH.
      process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
      process.arguments = ["-W", "-n"] + AppLocation.stateFolderForOpen + ["-a", bundlePath, "--args", "restore-only", asker.name]
    } else {
      process.executableURL = AppLocation.executableURL
      process.arguments = ["restore-only", asker.name]
    }
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    do {
      try process.run()
      process.waitUntilExit()
    } catch {
      return .failed(MSFailure(.unexpected, what: Strings.Failures.unexpected("restore-only could not be started: \(error.localizedDescription)")))
    }

    // What the run itself said: the real failure and its fix, for example
    // Accessibility that is not granted to the app.
    if let trustedAnswer, let data = boundedRegularFileData(at: trustedAnswer),
      let reply = try? JSONDecoder().decode(ControlReply.self, from: data)
    {
      return reply
    }
    // It left no result: it found the lock taken (another restore is at
    // work, or its notice is still on the screen), or it was stopped.
    if forDisplaysAlone {
      // The run was to look at the keeper's displays, and did not say what
      // it found on them. The record, empty before and after, says nothing
      // about a window that is on no record: "every window is back" would
      // be read from it, and would be a guess.
      return .failed(
        MSFailure(
          .partialRestore, what: Strings.Failures.restoreLeftNoResult, leftChanged: Strings.Failures.restoreLeftNoResultLeft,
          fix: Strings.Failures.restoreLeftNoResultFix))
    }
    // The journal says what is left.
    let after: Journal
    do {
      after = try store.load()
    } catch {
      // Still not readable, so nothing was restored. "Nothing to restore"
      // would be a guess, and the wrong one.
      return .failed(
        MSFailure(
          .partialRestore, what: Strings.Failures.journalUnreadableInPlace(layout.journalURL.path),
          leftChanged: Strings.Failures.recordUnreadableNoRestoreLeft, fix: Strings.Failures.restoreLeftNoResultFix))
    }
    if unreadable {
      // It could not be read before the run and can be read now: the run
      // moved the damaged file aside, and then ended without a result. What
      // was away is known to that file alone. "Every window is back" would
      // be the same guess as above.
      return .failed(
        MSFailure(
          .partialRestore, what: Strings.Failures.journalSetAsideNoResult, leftChanged: Strings.Failures.journalSetAsideNoResultLeft,
          fix: Strings.Failures.journalUnreadableFix))
    }
    // Side evidence that this second read could not decode is unresolved
    // recovery: "every window is back" must not be answered over it.
    let sideEvidenceUnreadable = store.unreadableDisplacedEvidenceNames
    if !sideEvidenceUnreadable.isEmpty {
      var reply = ControlReply.failed(
        MSFailure(
          .partialRestore,
          what: Strings.Failures.displacedEvidenceUnreadable(names: sideEvidenceUnreadable, restored: 0),
          leftChanged: Strings.Failures.restoreLeftNoResultLeft, fix: Strings.Failures.recordUnreadableFix))
      reply.restore = RestoreReport(
        restored: 0, missing: before.outstanding.map { RestoreReport.Missing(appName: $0.appName, bundleID: $0.bundleID, title: "") })
      return reply
    }
    let sideEvidenceConflicted = store.conflictedDisplacedEvidenceNames
    if !sideEvidenceConflicted.isEmpty {
      var reply = ControlReply.failed(
        MSFailure(
          .partialRestore,
          what: Strings.Failures.displacedEvidenceConflicting(names: sideEvidenceConflicted, restored: 0),
          leftChanged: Strings.Failures.restoreLeftNoResultLeft, fix: Strings.Failures.recordConflictedFix))
      reply.restore = RestoreReport(
        restored: 0, missing: before.outstanding.map { RestoreReport.Missing(appName: $0.appName, bundleID: $0.bundleID, title: "") })
      return reply
    }
    let missing = after.outstanding.map { RestoreReport.Missing(appName: $0.appName, bundleID: $0.bundleID, title: "") }
    let report = RestoreReport(restored: max(0, before.outstanding.count - missing.count), missing: missing)
    guard report.isComplete else {
      var reply = ControlReply.failed(MSFailure(.partialRestore, what: Strings.Failures.partialRestore(report)))
      reply.restore = report
      return reply
    }
    // Every window on record is back. Whether one that is on no record still
    // sits on a display the keeper holds, only the run could say, and it did
    // not. With a keeper still there, "complete" would be a guess.
    guard KeeperClient.isRunning(layout: layout) else { return ControlReply(restore: report) }
    var reply = ControlReply.failed(
      MSFailure(
        .partialRestore, what: Strings.Failures.restoreLeftNoResult, leftChanged: Strings.Failures.restoreLeftNoResultLeft,
        fix: Strings.Failures.restoreLeftNoResultFix))
    reply.restore = report
    return reply
  }
}
