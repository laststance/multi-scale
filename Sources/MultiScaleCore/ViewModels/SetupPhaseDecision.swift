/// Which phase the setup window is in, as a pure function (issues #21, #33).
///
/// "Press ⌘ +" must never be on screen while the key cannot reach the tool:
/// not while a permission is missing, and not while the event tap is off
/// although both permissions are granted (MS1003). The tap-off state says so
/// and offers the restart the menu bar popover offers.
public enum SetupPhaseDecision {
  /// What the window shows while the tap is off.
  public enum Phase: Equatable, Sendable {
    /// The two permission rows.
    case permissions
    /// The demo, in its own moments.
    case demo
    /// Both permissions granted, but keys and clicks do not reach the tool.
    case tapOff
  }

  /// Decides the phase.
  ///
  /// - Parameters:
  ///   - accessibilityGranted: Whether Accessibility is granted.
  ///   - screenRecordingGranted: Whether Screen Recording is granted and in effect.
  ///   - tapRunning: Whether the event tap is running.
  public static func make(accessibilityGranted: Bool, screenRecordingGranted: Bool, tapRunning: Bool) -> Phase {
    guard accessibilityGranted, screenRecordingGranted else { return .permissions }
    return tapRunning ? .demo : .tapOff
  }
}
