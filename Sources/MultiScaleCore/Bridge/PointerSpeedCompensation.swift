import Foundation

/// Whether this run applies the "keep the pointer's speed" setting.
///
/// Keeping the speed needs the pointer warped while it moves. On real
/// hardware macOS answers a warp by holding movement back and by adding the
/// warp's jump to a movement it reports later: the cursor froze in 0.3.0,
/// and in 0.3.1 it was thrown into a corner of the screen and snapped back
/// about every 64 points. Posted events, which the gates use, show neither,
/// so both versions passed them. Until the bridge has a way that holds on
/// real hardware, the setting is kept on disk but not applied.
///
/// The interface asks this when it prepares the bridge's world, and the
/// Settings window asks it to say why the switch does nothing.
public enum PointerSpeedCompensation {
  /// The environment variable that applies the setting anyway, to trace the defect.
  public static let experimentalSwitch = "MULTI_SCALE_EXPERIMENTAL_KEEP_POINTER_SPEED"

  /// Whether this run applies the setting at all.
  ///
  /// - Parameter environment: The process environment; the experimental switch is read from it.
  /// - Returns: `true` only when the experimental switch is `1`.
  public static func isAvailable(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
    environment[experimentalSwitch] == "1"
  }

  /// What the bridge is told to do, from what the user chose.
  ///
  /// - Parameters:
  ///   - setting: The user's "keep the pointer's speed" setting.
  ///   - environment: The process environment; the experimental switch is read from it.
  /// - Returns: Whether the bridge keeps the pointer's speed in this run.
  public static func applied(setting: Bool, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
    setting && isAvailable(environment: environment)
  }
}
