import Foundation

/// The window-server number of a window. Stable for the life of the window.
public typealias WindowID = UInt32

/// The zoom steps a user moves through, in percent.
///
/// This is the only definition of the steps. The HUD's step dots, the popover's
/// stepper and the text of MS2004 all read it, so they cannot drift apart.
/// An *applied* percentage may lie between two steps: an app that cannot
/// shrink to a step gets the largest percentage that fits (see ``FitPlanner``).
public enum ZoomSteps {
  /// Every step, smallest first. 100 means "not zoomed".
  public static let all: [Int] = [100, 110, 125, 150, 175]

  /// The percentage of an app that is not zoomed.
  public static let base = 100

  /// The largest step.
  public static var maximum: Int { all[all.count - 1] }

  /// Whether a percentage is one of the steps.
  public static func contains(_ percent: Int) -> Bool {
    all.contains(percent)
  }

  /// The step a "zoom in" moves to.
  ///
  /// - Parameter percent: The percentage applied now. It may be a fitted value
  ///   such as 148.
  /// - Returns: The smallest step above `percent`, or `nil` at the top.
  public static func next(above percent: Int) -> Int? {
    all.first { $0 > percent }
  }

  /// The step a "zoom out" moves to.
  ///
  /// - Parameter percent: The percentage applied now.
  /// - Returns: The largest step below `percent`, or `nil` at 100.
  public static func previous(below percent: Int) -> Int? {
    all.last { $0 < percent }
  }

  /// The steps as text for messages, for example "100, 110, 125, 150, 175".
  public static var listed: String {
    all.map(String.init).joined(separator: ", ")
  }
}
