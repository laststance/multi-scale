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

/// The three moments of the demo, as pure data.
public enum DemoState: Equatable, Sendable {
  /// "Press ⌘ +" with the body text.
  case before
  /// After the first zoom: "That's it." with the two rule lines and "Done".
  case after
  /// The zoom failed here: the error line with its code and the doctor hint.
  case failed(code: String)
  /// The zoom worked, but "Done" could not put the window back. The window
  /// stays open and says so; "Done" tries again.
  case notPutBack
}

/// What the demo shows when a permission comes back, as a pure decision.
///
/// The permission rows replace the demo while a permission is missing, but
/// the outcome is not theirs to take: a failure's explanation, or the demo's
/// end, is still what the demo shows when the permission is back. Before the
/// finding of #30 was fixed, the returning permission began the demo again at
/// "Press ⌘ +" and the explanation was lost for good.
public enum DemoOutcome {
  /// Decides the demo's state at the permission's return.
  ///
  /// - Parameters:
  ///   - restoreOwed: Whether the window still owes its place — then the
  ///     not-put-back state is what the demo shows, whatever came before.
  ///   - interrupted: The outcome the permission loss interrupted, if any.
  public static func atReturn(restoreOwed: Bool, interrupted: DemoState?) -> DemoState {
    if restoreOwed { return .notPutBack }
    return interrupted ?? .before
  }
}
