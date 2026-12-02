import Foundation

/// What the command line was asked to do.
public enum CLICommand: Equatable, Sendable {
  /// Run the menu bar agent in this process.
  case agent(foreground: Bool, verbose: Bool)
  case status(json: Bool)
  case zoom(app: String, action: String, json: Bool)
  case restore(json: Bool)
  case doctor(json: Bool)
  case quit(json: Bool)
  /// Print help, for everything or for one command.
  case help(String?)
  case version
  /// Internal: restore from the journal in this process, then exit. The
  /// keeper and `restore` start the app in this mode.
  /// - Parameters:
  ///   - afterCrash: The keeper started the run because the agent ended
  ///     without a word.
  ///   - afterQuit: The keeper started it because the agent quit with its
  ///     record owed (``KeeperRequest/quitWithRecordOwed``): no crash.
  ///   - askedBy: The `multi-scale restore` that started the run, when one
  ///     did. The run leaves its result in a
  ///     file of that caller's own, so that two restores started at nearly the
  ///     same time do not read, or remove, each other's.
  case restoreOnly(afterCrash: Bool, afterQuit: Bool = false, askedBy: RestoreAsker?)
  /// Developer command: draw every surface to PNG files in a folder.
  case gallery(directory: String)
}

/// A command line that could not be understood. Exit code 2.
public struct UsageError: Error, Equatable, Sendable {
  public let message: String
  public let fix: String

  public init(_ message: String, fix: String = MSCode.usage.defaultFix) {
    self.message = message
    self.fix = fix
  }

  /// The error as lines for stderr: what was wrong with its code, the fix,
  /// and where the code is explained. Nothing was started, so nothing is
  /// left changed and there is no such line.
  public func terminalLines() -> [String] {
    terminalLines(home: Redaction.homeDirectory)
  }

  /// ``terminalLines()`` for a given home folder. The message repeats what
  /// was typed, and that can be a path: it is shortened like every other line.
  func terminalLines(home: String) -> [String] {
    ["multi-scale: \(message) (\(MSCode.usage.rawValue))", "  fix: \(fix)", "  docs: \(MSCode.usage.docsURL)"]
      .map { Redaction.shorten($0, home: home) }
  }

  public static let exitCode: Int32 = MSCode.usage.exitCode

  /// The error as a failure of the usual shape, so that `--json` answers can
  /// carry it: a command line that could not be understood is a failure of the
  /// usage code, and nothing was started, so nothing is left changed.
  public var failure: MSFailure {
    MSFailure(.usage, what: message, fix: fix)
  }
}

/// The command line: one table of commands, from which the parser, the help
/// text and the README's command list all come.
public enum CLI {
  /// One command as the help shows it.
  public struct CommandInfo: Equatable, Sendable {
    public let name: String
    public let usage: String
    public let summary: String
    public let details: [String]
  }

  /// Every public command. The order is the order of the help.
  public static let commands: [CommandInfo] = [
    CommandInfo(
      name: "status", usage: "multi-scale status [--json]",
      summary: "is the agent running, permissions, zoomed apps and steps",
      details: ["Exits 0 when the agent is running and 4 when it is not."]),
    CommandInfo(
      name: "zoom", usage: "multi-scale zoom <app> <in|out|reset|PERCENT> [--json]",
      summary: "change one app's zoom",
      details: [
        "<app> is \"frontmost\", a bundle id, an app name, or pid:<number> for one running copy.",
        "PERCENT is one of \(ZoomSteps.listed). A percentage is safe to repeat; `in` and `out` are not.",
        "Every reply states the resulting percentage.",
      ]),
    CommandInfo(
      name: "restore", usage: "multi-scale restore [--json]",
      summary: "put every window back from the journal; works without the agent",
      details: ["Safe to repeat. Needs Accessibility only, which the app holds, not your terminal."]),
    CommandInfo(
      name: "doctor", usage: "multi-scale doctor [--json]",
      summary: "permissions, private API, displays, versions, and the fix for each failure",
      details: ["The output contains no window titles and shows your home folder as ~."]),
    CommandInfo(
      name: "quit", usage: "multi-scale quit [--json]", summary: "restore windows and stop the agent", details: []),
  ]

  /// Parses the arguments after the program name.
  ///
  /// - Parameter arguments: `CommandLine.arguments` without its first element.
  /// - Returns: The command, or the usage error to print with exit code 2.
  ///
  /// ```swift
  /// CLI.parse(["zoom", "frontmost", "125"])  // .success(.zoom(app: "frontmost", action: "125", json: false))
  /// ```
  public static func parse(_ arguments: [String]) -> Result<CLICommand, UsageError> {
    var flags: Set<String> = []
    var words: [String] = []
    for argument in arguments {
      // "-" alone and a number with a sign ("-50") are words, not flags.
      let isNumber = argument.count > 1 && argument.dropFirst().allSatisfy(\.isNumber)
      if argument.hasPrefix("-") && argument.count > 1 && !isNumber {
        flags.insert(argument)
      } else {
        words.append(argument)
      }
    }
    let known: Set<String> = ["--json", "--help", "-h", "--version", "--foreground", "--verbose", "--after-crash", "--after-quit"]
    if let unknown = flags.subtracting(known).sorted().first {
      return .failure(UsageError("unknown option \(unknown)"))
    }
    let json = flags.contains("--json")
    let wantsHelp = flags.contains("--help") || flags.contains("-h")

    if flags.contains("--version") { return .success(.version) }
    // Each flag belongs to some commands. A flag given to another one is a
    // mistake, and with no command at all it must not start the agent:
    // `multi-scale --json` from a script would otherwise open a menu bar tool.
    let command = words.first ?? "agent"
    let allowed: [String: Set<String>] = [
      "--json": ["status", "zoom", "restore", "doctor", "quit"],
      "--foreground": ["agent"], "--verbose": ["agent"], "--after-crash": ["restore-only"], "--after-quit": ["restore-only"],
    ]
    if !wantsHelp, let misplaced = flags.sorted().first(where: { allowed[$0].map { !$0.contains(command) } ?? false }) {
      let owners = (allowed[misplaced] ?? []).sorted().joined(separator: ", ")
      let given = words.isEmpty ? "starting the agent" : "`\(command)`"
      return .failure(UsageError("\(misplaced) does not go with \(given)", fix: "use \(misplaced) with: \(owners)"))
    }
    guard let name = words.first else {
      if wantsHelp { return .success(.help(nil)) }
      return .success(.agent(foreground: flags.contains("--foreground"), verbose: flags.contains("--verbose")))
    }
    if wantsHelp { return .success(.help(name)) }
    let rest = Array(words.dropFirst())

    switch name {
    case "agent":
      return expectNone(rest, name).map { .agent(foreground: flags.contains("--foreground"), verbose: flags.contains("--verbose")) }
    case "status":
      return expectNone(rest, name).map { .status(json: json) }
    case "zoom":
      guard rest.count == 2 else {
        return .failure(UsageError("zoom needs an app and an action", fix: "run `multi-scale zoom frontmost in`, or `multi-scale zoom --help`"))
      }
      return .success(.zoom(app: rest[0], action: rest[1], json: json))
    case "restore":
      return expectNone(rest, name).map { .restore(json: json) }
    case "doctor":
      return expectNone(rest, name).map { .doctor(json: json) }
    case "quit":
      return expectNone(rest, name).map { .quit(json: json) }
    case "help":
      return .success(.help(rest.first))
    case "restore-only":
      // At most one word: the name of the command that asked.
      guard rest.count <= 1 else { return expectNone(Array(rest.dropFirst()), name).map { .restoreOnly(afterCrash: false, askedBy: nil) } }
      // Started by the keeper: after a crash, or after a quit that said it was one.
      let afterCrash = flags.contains("--after-crash")
      let afterQuit = flags.contains("--after-quit")
      guard let word = rest.first else { return .success(.restoreOnly(afterCrash: afterCrash, afterQuit: afterQuit, askedBy: nil)) }
      guard let asker = RestoreAsker(word) else {
        return .failure(UsageError("restore-only takes the name of the restore that started it, got \"\(word)\"", fix: "run `multi-scale restore` instead"))
      }
      return .success(.restoreOnly(afterCrash: afterCrash, afterQuit: afterQuit, askedBy: asker))
    case "gallery":
      guard rest.count == 1 else { return .failure(UsageError("gallery needs a folder", fix: "run `multi-scale gallery ./screenshots`")) }
      return .success(.gallery(directory: rest[0]))
    default:
      return .failure(UsageError(Strings.Failures.unknownCommand(name), fix: Strings.Failures.unknownCommandFix))
    }
  }

  private static func expectNone(_ rest: [String], _ name: String) -> Result<Void, UsageError> {
    rest.isEmpty ? .success(()) : .failure(UsageError("\(name) takes no argument, got \"\(rest[0])\"", fix: "run `multi-scale \(name) --help`"))
  }

  /// A usage padded to the width of the summaries' column. A usage wider than
  /// the column is kept whole and followed by two spaces.
  private static func column(_ usage: String) -> String {
    usage.count < 42 ? usage.padding(toLength: 44, withPad: " ", startingAt: 0) : usage + "  "
  }

  /// The help for everything.
  public static func help() -> String {
    var lines = [
      "multi-scale \(MultiScaleVersion.current): per-app zoom for native Mac apps",
      "",
      column("  multi-scale") + "start the menu bar agent (what opening the app does)",
    ]
    for command in commands {
      lines.append(column("  " + command.usage) + command.summary)
    }
    lines += [
      "  multi-scale --help | <command> --help | --version",
      "",
      "Never prompts. Text is for people; --json is for scripts and has the same fields.",
      "Exit codes: 0 done, 1 unexpected failure, 2 usage, 3 a precondition is not met,",
      "            4 the agent is not running, 5 the target app refused.",
      "Keys: \(Strings.Keys.zoomIn) and \(Strings.Keys.zoomOut) zoom the app in front; \(Strings.Keys.alwaysZoomIn) works in every app;",
      "      \(Strings.Keys.restoreAll) puts every window back.",
      "Documents: \(MultiScaleVersion.repositoryURL)",
    ]
    return lines.joined(separator: "\n")
  }

  /// The help for one command, or `nil` when there is no such command.
  public static func help(for name: String) -> String? {
    guard let command = commands.first(where: { $0.name == name }) else { return nil }
    return ([command.usage, "", "  " + command.summary] + command.details.map { "  " + $0 }).joined(separator: "\n")
  }
}

/// Turns a reply into what the command line prints.
///
/// Text and `--json` are rendered from the same reply value, so they carry
/// the same facts.
public enum CLIRenderer {
  /// The reply as JSON, with sorted keys so that output is stable.
  public static func json(_ reply: ControlReply) -> String {
    json(reply, home: Redaction.homeDirectory)
  }

  /// ``json(_:)`` for a given home folder.
  static func json(_ reply: ControlReply, home: String) -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    let data = (try? encoder.encode(reply)) ?? Data("{}".utf8)
    return Redaction.shorten(String(decoding: data, as: UTF8.self), home: home)
  }

  /// The reply as lines for a terminal.
  ///
  /// - Returns: Lines for stdout and lines for stderr. A failure goes to stderr.
  public static func text(_ reply: ControlReply) -> (out: [String], err: [String]) {
    text(reply, home: Redaction.homeDirectory)
  }

  /// ``text(_:)`` for a given home folder.
  static func text(_ reply: ControlReply, home: String) -> (out: [String], err: [String]) {
    var out: [String] = []
    if let status = reply.status { out += lines(for: status) }
    if let zoom = reply.zoom { out.append(line(for: zoom)) }
    if let restore = reply.restore {
      // With a failure beside it, the count is said here unless the failure
      // says it itself: a quit that brought every window on record back and
      // left one of another app on a display is both things.
      let saidByTheFailure = reply.failure.map { $0.what == Strings.Failures.partialRestore(restore) } ?? false
      if reply.failure == nil || (restore.total > 0 && !saidByTheFailure) { out.append(line(for: restore)) }
    }
    if let doctor = reply.doctor { out += lines(for: doctor) }
    let err = reply.failure?.terminalLines(home: home) ?? []
    return (out.map { Redaction.shorten($0, home: home) }, err)
  }

  static func line(for zoom: ZoomOutcome) -> String {
    let app = Strings.Failures.named(zoom.app)
    if zoom.isFittedMaximum {
      return "\(app): \(zoom.appliedPercent)%, the largest zoom its windows allow (asked for \(zoom.requestedStep)%)"
    }
    return "\(app): \(zoom.appliedPercent)%"
  }

  static func line(for restore: RestoreReport) -> String {
    restore.total == 0 ? "nothing to restore" : "restored \(restore.restored) of \(restore.total) windows"
  }

  static func lines(for status: StatusReport) -> [String] {
    guard status.agentRunning else {
      var lines = ["multi-scale \(status.version): the agent is not running"]
      lines.append("windows away from their real frames: \(status.windowsAwayFromHome)")
      // Another count, as in the JSON: windows that an earlier restore could not put back.
      if status.windowsWaitingForRestore > 0 { lines.append("windows that a restore could not put back yet: \(status.windowsWaitingForRestore)") }
      if status.windowsAwayFromHome > 0 || status.windowsWaitingForRestore > 0 {
        lines.append("  fix: run `multi-scale restore` to put them back")
      }
      return lines
    }
    var lines = ["multi-scale \(status.version): the agent is running" + (status.pid.map { " (pid \($0))" } ?? "")]
    lines.append(
      "permissions: Accessibility \(granted(status.accessibility)), Screen Recording \(granted(status.screenRecording))")
    lines.append("event tap: \(status.tapEnabled == true ? "on" : "off"); keeper: \(status.keeperRunning == true ? "running" : "not running")")
    if status.apps.isEmpty {
      lines.append("zoomed apps: none")
    } else {
      lines.append("zoomed apps:")
      for app in status.apps {
        let asked = app.requestedStep != app.appliedPercent ? ", asked for \(app.requestedStep)%" : ""
        lines.append("  \(app.name) (\(app.bundleID)): \(app.appliedPercent)%\(asked)")
      }
    }
    if !status.levels.isEmpty {
      lines.append("levels:")
      for level in status.levels {
        let windows = level.windows == 1 ? "1 window" : "\(level.windows) windows"
        lines.append("  display \(level.display) at \(level.percent)%: \(windows), about \(level.pictureMemoryMB) MB for its picture")
      }
    }
    lines.append(
      "windows away from their real frames: \(status.windowsAwayFromHome); waiting to be restored: \(status.windowsWaitingForRestore)")
    return lines
  }

  static func lines(for doctor: DoctorReport) -> [String] {
    var lines = ["multi-scale \(doctor.version) on macOS \(doctor.macOS) (tested on: \(doctor.testedOn))"]
    for check in doctor.checks {
      let code = check.code.map { " (\($0))" } ?? ""
      lines.append("\(check.ok ? "ok  " : "FAIL")  \(check.name): \(check.detail)\(check.ok ? "" : code)")
      if !check.ok, let fix = check.fix { lines.append("        fix: \(fix)") }
    }
    return lines
  }

  private static func granted(_ value: Bool?) -> String {
    switch value {
    case true?: return "granted"
    case false?: return "not granted"
    case nil: return "unknown"
    }
  }
}
