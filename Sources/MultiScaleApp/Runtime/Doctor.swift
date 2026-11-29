import AppKit
import CPrivateAPI
import CoreGraphics
import MultiScaleCore

/// `multi-scale doctor`: every precondition, with the fix for each failure.
///
/// The report holds versions, sizes and yes-or-no answers. It holds no window
/// title, and paths are printed with the home folder as `~`, so the output
/// is safe to paste into a public issue.
enum Doctor {
  /// The checks that need the running agent, because they are about its
  /// identity: permissions and the event tap.
  ///
  /// - Parameter agent: The running agent, or `nil` from the command line
  ///   when no agent runs.
  static func report(agent: AgentRuntime?) -> DoctorReport {
    var checks: [DoctorCheck] = []
    let version = ProcessInfo.processInfo.operatingSystemVersion
    let macOS = "\(version.majorVersion).\(version.minorVersion).\(version.patchVersion)"

    checks.append(
      DoctorCheck(
        name: "macOS version", ok: true,
        detail: DoctorReport.testedMajorVersions.contains(version.majorVersion)
          ? "\(macOS), a tested version" : "\(macOS), untested: \(DoctorReport.testedConfiguration) is tested"))

    if let agent {
      let status = agent.status()
      checks.append(DoctorCheck(name: "Agent", ok: true, detail: "running as process \(status.pid ?? 0)"))
      checks.append(
        DoctorCheck(
          name: "Accessibility", ok: status.accessibility == true,
          detail: status.accessibility == true ? "granted" : "not granted", fix: MSCode.accessibilityNotGranted.defaultFix,
          code: MSCode.accessibilityNotGranted.rawValue))
      checks.append(
        DoctorCheck(
          name: "Screen Recording", ok: status.screenRecording == true,
          detail: status.screenRecording == true ? "granted" : "not granted",
          fix: MSCode.screenRecordingNotGranted.defaultFix, code: MSCode.screenRecordingNotGranted.rawValue))
      checks.append(
        DoctorCheck(
          name: "Event tap", ok: status.tapEnabled == true, detail: status.tapEnabled == true ? "on" : "off",
          fix: "grant Accessibility, then restart multi-scale", code: MSCode.accessibilityNotGranted.rawValue))
      checks.append(
        DoctorCheck(
          name: "Windows away from their real frames", ok: status.windowsWaitingForRestore == 0,
          detail: "\(status.windowsAwayFromHome) zoomed, \(status.windowsWaitingForRestore) waiting to be restored",
          fix: MSCode.partialRestore.defaultFix, code: MSCode.partialRestore.rawValue))
    } else {
      checks.append(
        DoctorCheck(
          name: "Agent", ok: false, detail: "not running, so its permissions cannot be checked from here",
          // A build in a checkout is not an app that `open -a` could find.
          fix: AppLocation.bundlePath == nil ? Strings.Failures.startDevelopmentAgent : MSCode.agentNotRunning.defaultFix,
          code: MSCode.agentNotRunning.rawValue))
    }

    let missing = PrivateDisplayAPI.missingClasses()
    checks.append(
      DoctorCheck(
        name: "Virtual displays", ok: missing.isEmpty,
        detail: missing.isEmpty ? "the private classes are present" : "missing: \(missing.joined(separator: ", "))",
        fix: MSCode.virtualDisplayUnavailable.defaultFix, code: MSCode.virtualDisplayUnavailable.rawValue))

    // Without it no window has a number, and a window without a number is
    // not zoomed: said here, where the missing classes are said too.
    checks.append(
      DoctorCheck(
        name: "Window numbers", ok: MSCanReadWindowNumbers(),
        detail: MSCanReadWindowNumbers() ? "the private function is present" : "missing: _AXUIElementGetWindow",
        fix: MSCode.virtualDisplayUnavailable.defaultFix, code: MSCode.virtualDisplayUnavailable.rawValue))

    let keeper = KeeperClient.keeperExecutablePath()
    checks.append(
      DoctorCheck(
        name: "Keeper", ok: keeper != nil,
        detail: keeper.map { "\(Redaction.pathForReport($0)), \(KeeperClient.isRunning(layout: .current) ? "running" : "not running")" }
          ?? "multi-scale-keeper was not found beside the tool",
        fix: "run `make install` again", code: MSCode.virtualDisplayUnavailable.rawValue))

    let main = CGDisplayBounds(CGMainDisplayID())
    let mainSize = "\(Int(main.width))x\(Int(main.height))"
    // Both numbers from one list: counted one after the other, a display of
    // the tool's that appears in between made the report say "-1 real".
    let counts = DisplayAdapter.displayCounts()
    checks.append(
      DoctorCheck(
        name: "Displays", ok: true,
        detail: counts.map { Strings.Doctor.displays(real: $0.real, virtual: $0.virtual, main: mainSize) }
          ?? Strings.Doctor.displaysNotListed(main: mainSize)))

    let spansDisplays = CFPreferencesCopyAppValue("spans-displays" as CFString, "com.apple.spaces" as CFString) as? Bool ?? false
    checks.append(
      DoctorCheck(
        name: "Displays have separate Spaces", ok: true,
        detail: spansDisplays ? "off, untested: the tool is tested with this setting on" : "on, the tested setting"))

    let hotCorners = DisplayAdapter.hotCorners()
    let corner = DisplayPlacement.corner(avoiding: hotCorners)
    // With an action at every corner there is no corner without one: the
    // first of the order is used then, and the report says so.
    let everyCornerIsHot = DisplayPlacement.hasNoFreeCorner(avoiding: hotCorners)
    checks.append(
      DoctorCheck(
        name: "Virtual display corner", ok: true,
        detail: everyCornerIsHot
          ? Strings.Doctor.cornerAlthoughAllHaveActions(corner.rawValue) : Strings.Doctor.cornerWithoutAction(corner.rawValue)))

    // This report is pasted into issues: a folder outside the home folder is
    // named by its last part only (``Redaction/pathForReport(_:)``).
    checks.append(DoctorCheck(name: "State folder", ok: true, detail: Redaction.pathForReport(PathLayout.current.stateDirectory.path)))
    checks.append(DoctorCheck(name: "Log", ok: true, detail: Redaction.pathForReport(Log.fileURL.path)))
    return DoctorReport(macOS: macOS, checks: checks)
  }
}
