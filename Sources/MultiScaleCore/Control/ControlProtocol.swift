import Foundation

/// One request from the command line to the running agent.
///
/// These are wire types: the agent parses them into engine commands at the
/// socket. A request can only ask for status, zoom, restore, doctor or quit;
/// there is no request that captures the screen or sends input.
public struct ControlRequest: Codable, Equatable, Sendable {
  public enum Command: String, Codable, Sendable {
    case status, zoom, restore, doctor, quit
  }

  public var command: Command
  /// For `zoom`: "frontmost", a bundle id or an app name.
  public var app: String?
  /// For `zoom`: "in", "out", "reset" or a percentage.
  public var action: String?
  /// The collision-resistant state-folder identity the request is meant for.
  /// Old clients omit it; the modern endpoint requires it.
  public var installation: String?

  public init(command: Command, app: String? = nil, action: String? = nil, installation: String? = nil) {
    self.command = command
    self.app = app
    self.action = action
    self.installation = installation
  }
}

/// One zoomed app in `status`.
public struct AppStatus: Codable, Equatable, Sendable {
  public var name: String
  public var bundleID: String
  /// The step the user asked for.
  public var requestedStep: Int
  /// The percentage in effect.
  public var appliedPercent: Int

  public init(name: String, bundleID: String, requestedStep: Int, appliedPercent: Int) {
    self.name = name
    self.bundleID = bundleID
    self.requestedStep = requestedStep
    self.appliedPercent = appliedPercent
  }
}

/// One level in `status`.
public struct LevelStatus: Codable, Equatable, Sendable {
  public var display: UInt32
  public var percent: Int
  public var windows: Int
  /// Memory the level's picture can hold, in megabytes: one frame of its
  /// display times the stream's queue.
  public var pictureMemoryMB: Int

  public init(display: UInt32, percent: Int, windows: Int, pictureMemoryMB: Int) {
    self.display = display
    self.percent = percent
    self.windows = windows
    self.pictureMemoryMB = pictureMemoryMB
  }

  /// The memory a level's picture can hold.
  ///
  /// - Parameters:
  ///   - width: The virtual display's width in points.
  ///   - height: Its height in points.
  ///   - queueDepth: How many frames the stream keeps.
  public static func pictureMemoryMB(width: Double, height: Double, queueDepth: Int = 3) -> Int {
    // HiDPI: two pixels per point on each axis, four bytes per pixel.
    let megabytes = (width * 2 * height * 2 * 4 * Double(queueDepth) / 1_000_000).rounded()
    // A size that is not a number, as a damaged record can hold one, has no
    // memory to speak of. Turned into a whole number as it is, it would end
    // the process that was only asked for its status.
    guard megabytes.isFinite, megabytes >= 0, megabytes < 1_000_000_000 else { return 0 }
    return Int(megabytes)
  }
}

/// What `multi-scale status` reports.
public struct StatusReport: Codable, Equatable, Sendable {
  public var agentRunning: Bool
  public var version: String
  public var pid: Int32?
  public var accessibility: Bool?
  public var screenRecording: Bool?
  /// Whether the event tap is enabled. `nil` when the agent is not running.
  public var tapEnabled: Bool?
  public var keeperRunning: Bool?
  public var apps: [AppStatus]
  public var levels: [LevelStatus]
  /// Windows in the journal that are not at their real frames.
  public var windowsAwayFromHome: Int
  /// Windows a restore could not put back yet.
  public var windowsWaitingForRestore: Int

  public init(
    agentRunning: Bool, version: String = MultiScaleVersion.current, pid: Int32? = nil, accessibility: Bool? = nil,
    screenRecording: Bool? = nil, tapEnabled: Bool? = nil, keeperRunning: Bool? = nil, apps: [AppStatus] = [],
    levels: [LevelStatus] = [], windowsAwayFromHome: Int = 0, windowsWaitingForRestore: Int = 0
  ) {
    self.agentRunning = agentRunning
    self.version = version
    self.pid = pid
    self.accessibility = accessibility
    self.screenRecording = screenRecording
    self.tapEnabled = tapEnabled
    self.keeperRunning = keeperRunning
    self.apps = apps
    self.levels = levels
    self.windowsAwayFromHome = windowsAwayFromHome
    self.windowsWaitingForRestore = windowsWaitingForRestore
  }
}

/// One line of `multi-scale doctor`.
public struct DoctorCheck: Codable, Equatable, Sendable {
  public var name: String
  public var ok: Bool
  /// What was found, with the real values.
  public var detail: String
  /// What to do when the check failed.
  public var fix: String?
  /// The code of the failure this check stands for, when it has one.
  public var code: String?

  public init(name: String, ok: Bool, detail: String, fix: String? = nil, code: String? = nil) {
    self.name = name
    self.ok = ok
    self.detail = detail
    self.fix = fix
    self.code = code
  }
}

extension DoctorCheck {
  /// The check of the event tap, the thing that hands the zoom keys and the
  /// pointer to the tool.
  ///
  /// An event tap that is off has two causes with two ways out. Without
  /// Accessibility there can be no tap: the grant is what is missing
  /// (MS1001). With Accessibility granted and the tap off all the same, a
  /// zoom is refused with MS1003, and the refusal sends the user here: the
  /// check then names the same code and the same way out as the refusal.
  /// Saying "grant Accessibility" beside a line that reads "Accessibility:
  /// granted" would contradict both.
  ///
  /// Called by `multi-scale doctor` with what the running agent reports.
  ///
  /// - Parameters:
  ///   - isOn: Whether macOS delivers events to the tap.
  ///   - accessibilityGranted: Whether Accessibility is granted.
  public static func eventTap(isOn: Bool, accessibilityGranted: Bool) -> DoctorCheck {
    // Off although the grant is there: the refused zoom's code and its fix.
    if !isOn, accessibilityGranted {
      return DoctorCheck(
        name: Strings.Doctor.eventTap, ok: false, detail: Strings.Doctor.eventTapOffAlthoughGranted, fix: Strings.Failures.inputNotFollowedFix,
        code: MSCode.grantRefusedForThisBuild.rawValue)
    }
    return DoctorCheck(
      name: Strings.Doctor.eventTap, ok: isOn, detail: isOn ? Strings.Doctor.on : Strings.Doctor.off, fix: Strings.Doctor.eventTapNeedsAccessibility,
      code: MSCode.accessibilityNotGranted.rawValue)
  }
}

/// What `multi-scale doctor` reports.
public struct DoctorReport: Codable, Equatable, Sendable {
  public var version: String
  public var macOS: String
  /// The configurations the tool was tested on.
  public var testedOn: String
  public var checks: [DoctorCheck]

  public init(version: String = MultiScaleVersion.current, macOS: String, testedOn: String = DoctorReport.testedConfiguration, checks: [DoctorCheck]) {
    self.version = version
    self.macOS = macOS
    self.testedOn = testedOn
    self.checks = checks
  }

  public static let testedConfiguration = "macOS 27, and macOS 26 in a virtual machine; Apple silicon, one display"
  /// The major versions of macOS the live gates passed on.
  public static let testedMajorVersions: Set<Int> = [26, 27]

  /// Whether every check passed.
  public var isHealthy: Bool { checks.allSatisfy(\.ok) }
}

/// The agent's answer to a request.
///
/// One payload is set, with one exception: a restore or a quit that put
/// windows back and still has something to report (a window left on one of
/// the tool's displays) carries both `restore` and `failure`. A reader that
/// drops `restore` when it sees a failure loses the count of windows that
/// are back.
public struct ControlReply: Codable, Equatable, Sendable {
  public var exitCode: Int32
  public var status: StatusReport?
  public var zoom: ZoomOutcome?
  public var restore: RestoreReport?
  public var doctor: DoctorReport?
  public var failure: MSFailure?

  public init(
    exitCode: Int32 = 0, status: StatusReport? = nil, zoom: ZoomOutcome? = nil, restore: RestoreReport? = nil,
    doctor: DoctorReport? = nil, failure: MSFailure? = nil
  ) {
    self.exitCode = exitCode
    self.status = status
    self.zoom = zoom
    self.restore = restore
    self.doctor = doctor
    self.failure = failure
  }

  /// A reply that carries a failure and its exit code.
  public static func failed(_ failure: MSFailure) -> ControlReply {
    ControlReply(exitCode: failure.exitCode, failure: failure)
  }
}

/// Turns the text of a zoom request into engine commands.
public enum ControlParsing {
  /// - Parameter text: "frontmost", "pid:" followed by a process number, a
  ///   bundle id or an app name.
  public static func target(_ text: String) -> AppTarget {
    if text.lowercased() == "frontmost" { return .frontmost }
    // A process number tells two running copies of one app apart.
    if text.lowercased().hasPrefix("pid:"), let pid = Int32(text.dropFirst(4)) { return .pid(pid) }
    // A bundle id has dots and no spaces; anything else is a name.
    if text.contains(".") && !text.contains(" ") { return .bundleID(text) }
    return .name(text)
  }

  /// - Parameter text: "in", "out", "reset" or a percentage such as "125" or "125%".
  /// - Returns: The action, or MS2004 when the text is none of these.
  public static func action(_ text: String) -> Result<ZoomAction, MSFailure> {
    switch text.lowercased() {
    case "in": return .success(.zoomIn)
    case "out": return .success(.zoomOut)
    case "reset": return .success(.reset)
    default:
      let digits = text.hasSuffix("%") ? String(text.dropLast()) : text
      if let value = Int(digits), ZoomSteps.contains(value) { return .success(.percent(value)) }
      return .failure(MSFailure(.notAZoomStep, what: Strings.Failures.notAStep(text)))
    }
  }
}
