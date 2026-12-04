import Foundation

/// The version of the tool, in one place.
public enum MultiScaleVersion {
  public static let current = "0.2.0"
  /// The bundle identifier of the app. Used for permission resets and logs.
  public static let bundleIdentifier = "io.laststance.multi-scale"
  /// Where the documents live. Error messages link to anchors below it.
  public static let repositoryURL = "https://github.com/laststance/multi-scale"
}

/// Every failure the tool can report, with a stable code.
///
/// This enum is the only definition of the codes. The HUD, the command line
/// and `docs/errors.md` all read it, and a unit test fails when a code has no
/// fix line or no anchor in the document.
public enum MSCode: String, CaseIterable, Codable, Sendable {
  case buildToolTooOld = "MS0001"
  case accessibilityNotGranted = "MS1001"
  case screenRecordingNotGranted = "MS1002"
  case grantRefusedForThisBuild = "MS1003"
  case usage = "MS2000"
  case appWillNotShrink = "MS2001"
  case windowInFullScreen = "MS2002"
  case noSuchApp = "MS2003"
  case notAZoomStep = "MS2004"
  case appDidNotAnswer = "MS2005"
  case tooManyLevels = "MS2006"
  case sizeStillOwed = "MS2007"
  case virtualDisplayUnavailable = "MS3001"
  case captureFailed = "MS3002"
  case displaysChanging = "MS3003"
  case agentNotRunning = "MS4001"
  case agentUnreachableAfterUpgrade = "MS4002"
  case partialRestore = "MS5001"
  case unexpected = "MS9001"

  /// The failure in a few words. The heading of its entry in `docs/errors.md`.
  public var title: String {
    switch self {
    case .buildToolTooOld: return L10n.text("Build tool missing or too old")
    case .accessibilityNotGranted: return L10n.text("Accessibility not granted")
    case .screenRecordingNotGranted: return L10n.text("Screen Recording not granted")
    case .grantRefusedForThisBuild: return L10n.text("Enabled in System Settings but still refused")
    case .usage: return L10n.text("Not a command line multi-scale understands")
    case .appWillNotShrink: return L10n.text("The app will not shrink enough for this step")
    case .windowInFullScreen: return L10n.text("The window is in native full screen")
    case .noSuchApp: return L10n.text("No running app matches the name")
    case .notAZoomStep: return L10n.text("Not a zoom step")
    case .appDidNotAnswer: return L10n.text("The app did not answer within the time limit")
    case .tooManyLevels: return L10n.text("Too many different zoom percentages at once")
    case .sizeStillOwed: return L10n.text("A window did not take its real size back")
    case .virtualDisplayUnavailable: return L10n.text("A virtual display could not be created on this macOS")
    case .captureFailed: return L10n.text("The capture stream failed")
    case .displaysChanging: return L10n.text("The displays or the session are changing")
    case .agentNotRunning: return L10n.text("The agent is not running")
    case .agentUnreachableAfterUpgrade: return L10n.text("A previous-version agent cannot be reached")
    case .partialRestore: return L10n.text("Restore finished for some windows only")
    case .unexpected: return L10n.text("Unexpected failure")
    }
  }

  /// The fix the reader is given when a failure carries no more specific one.
  public var defaultFix: String {
    switch self {
    case .buildToolTooOld:
      return
        "update the Command Line Tools in Software Update, or install Xcode 16 or later and run `sudo xcode-select -s /Applications/Xcode.app`, then rerun `make install`"
    case .accessibilityNotGranted:
      return
        "run `open \"x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility\"`, enable multi-scale, then rerun"
    case .screenRecordingNotGranted:
      return
        "run `open \"x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture\"`, enable multi-scale, then restart it"
    case .grantRefusedForThisBuild:
      return
        "reset the one service that was refused, `tccutil reset Accessibility \(MultiScaleVersion.bundleIdentifier)` or `tccutil reset ScreenCapture \(MultiScaleVersion.bundleIdentifier)`, then enable it again"
    case .usage:
      return "run `multi-scale --help`"
    case .appWillNotShrink:
      return "use a smaller step; when none fits, the app's window is too large to be zoomed on this display"
    case .windowInFullScreen:
      return "leave full screen, then zoom"
    case .noSuchApp:
      return "use a bundle id, an app name as shown in the Dock, or `frontmost`"
    case .notAZoomStep:
      return "use one of \(ZoomSteps.listed), or `in`, `out` or `reset`"
    case .appDidNotAnswer:
      return "wait until the app responds, then zoom again"
    case .tooManyLevels:
      return "reset another zoomed app, or use a percentage that is already in use"
    case .sizeStillOwed:
      return "zoom again in a moment; if the window keeps its small size, resize it by hand, then zoom"
    case .virtualDisplayUnavailable:
      return
        "run `multi-scale doctor --json` and open an issue with its output at \(MultiScaleVersion.repositoryURL)/issues/new"
    case .captureFailed:
      return "check Screen Recording in System Settings, then zoom again; if it is on and the zoom keeps failing, "
        + "see \"A zoom gets no picture\" in docs/troubleshooting.md"
    case .displaysChanging:
      return "wait a moment until the displays have settled, then zoom again"
    case .agentNotRunning:
      return "run `open -a multi-scale`, then rerun"
    case .agentUnreachableAfterUpgrade:
      return "quit the previous multi-scale agent from its menu bar item, then run `multi-scale status` again"
    case .partialRestore:
      return
        "run `multi-scale status` to see which windows are left, bring that app forward and run `multi-scale restore` again, up to three times"
    case .unexpected:
      return "run `multi-scale restore`, which is always safe, and attach the log to an issue"
    }
  }

  /// What a failure leaves changed when it carries no more specific statement.
  public var defaultLeftChanged: String {
    switch self {
    case .appWillNotShrink: return "nothing; the window is back at its size"
    case .appDidNotAnswer: return "nothing; every window is where it was"
    case .sizeStillOwed: return "nothing was zoomed; windows that took their real size back keep it"
    case .virtualDisplayUnavailable: return "nothing; no window was moved"
    case .captureFailed: return "nothing; the windows were restored"
    case .partialRestore: return "the windows named above are not restored yet"
    case .unexpected: return "windows were restored where possible"
    default: return "nothing"
    }
  }

  /// The command line's exit code for this failure.
  ///
  /// 1 unexpected, 2 usage, 3 a precondition is not met, 4 the agent is not
  /// running, 5 the target app refused. 0 is success and never a failure.
  public var exitCode: Int32 {
    switch self {
    case .usage, .noSuchApp, .notAZoomStep: return 2
    case .buildToolTooOld, .accessibilityNotGranted, .screenRecordingNotGranted, .grantRefusedForThisBuild,
      .virtualDisplayUnavailable, .captureFailed, .displaysChanging, .tooManyLevels:
      return 3
    case .agentNotRunning, .agentUnreachableAfterUpgrade: return 4
    case .appWillNotShrink, .windowInFullScreen, .appDidNotAnswer, .sizeStillOwed: return 5
    case .partialRestore, .unexpected: return 1
    }
  }

  /// The anchor of this code in `docs/errors.md`.
  public var docsAnchor: String { rawValue.lowercased() }

  /// The link printed with every failure.
  public var docsURL: String {
    "\(MultiScaleVersion.repositoryURL)/blob/main/docs/errors.md#\(docsAnchor)"
  }
}

/// One failure, ready to show: what failed with the real values, the stable
/// code, what was left changed, and the fix.
///
/// The same value is shown in the HUD, printed on stderr and encoded in
/// `--json`, so the three cannot disagree.
public struct MSFailure: Error, Equatable, Codable, Sendable {
  public var code: MSCode
  /// What failed, with the real values. No code and no trailing period.
  public var what: String
  /// What the failure left changed on the user's screen.
  public var leftChanged: String
  /// What the reader should do next.
  public var fix: String
  /// Versions and sizes that help reproduce the failure.
  public var context: String?
  /// The log of an unexpected failure.
  public var logPath: String?
  /// What a restore did, when the failure put windows back. The interface
  /// needs it to say which window is still away instead of "your windows are
  /// back". It holds window titles, so it never leaves the process: it is not
  /// part of the encoded failure that travels to the command line.
  public var restore: RestoreReport?

  private enum CodingKeys: String, CodingKey {
    case code, what, leftChanged, fix, context, logPath, docs
  }

  /// Decodes a failure. The link to the code's entry is not read: it
  /// follows from the code.
  public init(from decoder: Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    code = try values.decode(MSCode.self, forKey: .code)
    what = try values.decode(String.self, forKey: .what)
    leftChanged = try values.decode(String.self, forKey: .leftChanged)
    fix = try values.decode(String.self, forKey: .fix)
    context = try values.decodeIfPresent(String.self, forKey: .context)
    logPath = try values.decodeIfPresent(String.self, forKey: .logPath)
    restore = nil
  }

  /// Encodes a failure with the same fields the terminal shows, the link to
  /// the code's entry included: `--json` is for scripts and must not say less.
  public func encode(to encoder: Encoder) throws {
    var values = encoder.container(keyedBy: CodingKeys.self)
    try values.encode(code, forKey: .code)
    try values.encode(what, forKey: .what)
    try values.encode(leftChanged, forKey: .leftChanged)
    try values.encode(fix, forKey: .fix)
    try values.encodeIfPresent(context, forKey: .context)
    try values.encodeIfPresent(logPath, forKey: .logPath)
    try values.encode(code.docsURL, forKey: .docs)
  }

  /// Creates a failure.
  ///
  /// - Parameters:
  ///   - code: The stable code.
  ///   - what: What failed, with the real values.
  ///   - leftChanged: Defaults to the code's standard statement.
  ///   - fix: Defaults to the code's standard fix.
  ///   - context: Versions and sizes, when known.
  ///   - logPath: Set for unexpected failures.
  ///   - restore: What a restore did, when the failure put windows back.
  public init(
    _ code: MSCode, what: String, leftChanged: String? = nil, fix: String? = nil, context: String? = nil,
    logPath: String? = nil, restore: RestoreReport? = nil
  ) {
    self.code = code
    self.what = what
    self.leftChanged = leftChanged ?? code.defaultLeftChanged
    self.fix = fix ?? code.defaultFix
    self.context = context
    self.logPath = logPath
    self.restore = restore
  }

  /// The command line's exit code.
  public var exitCode: Int32 { code.exitCode }

  /// The failure as the command line prints it: with the build and the macOS
  /// it came from, and, for an unexpected failure, with the log.
  ///
  /// The fix of MS9001 asks to "attach the log named in the message". Only
  /// the command line knows where the log is, so it names it here for every
  /// unexpected failure that does not name one itself. A failure that
  /// already says more keeps what it says.
  ///
  /// Called by the command line client for every reply it prints.
  ///
  /// - Parameters:
  ///   - context: The build and the macOS version.
  ///   - logPath: The log file of the tool.
  public func completed(context: String, logPath: String) -> MSFailure {
    var failure = self
    if failure.context == nil { failure.context = context }
    // Only an unexpected failure: the others say all there is to say.
    if failure.code == .unexpected, failure.logPath == nil { failure.logPath = logPath }
    return failure
  }

  /// The failure as lines for a terminal, in the order of the error contract.
  ///
  /// ```
  /// multi-scale: zoom Homebrew (sh.brew.app) to 150% refused: ... (MS2001)
  ///   left changed: nothing; the window is back at 1728x1084
  ///   context: multi-scale 0.1.0, macOS 27.2.1, display 1728x1117
  ///   fix: run `multi-scale zoom sh.brew.app 125`, the largest step at which the window fits
  ///   docs: https://github.com/laststance/multi-scale/blob/main/docs/errors.md#ms2001
  /// ```
  public func terminalLines() -> [String] {
    terminalLines(home: Redaction.homeDirectory)
  }

  /// ``terminalLines()`` for a given home folder.
  func terminalLines(home: String) -> [String] {
    var lines = ["multi-scale: \(what) (\(code.rawValue))", "  left changed: \(leftChanged)"]
    if let context { lines.append("  context: \(context)") }
    lines.append("  fix: \(fix)")
    lines.append("  docs: \(code.docsURL)")
    if let logPath { lines.append("  log: \(logPath)") }
    return lines.map { Redaction.shorten($0, home: home) }
  }
}
