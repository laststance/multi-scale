import CoreGraphics
import Foundation

/// The fit rule: shrink, then grow, then stop at the true maximum.
///
/// A window shrinks as far as its app allows. If it cannot shrink all the way,
/// its picture grows instead, as long as it still fits the screen. An app's
/// zoom stops at the largest percentage at which every one of its windows
/// fits. The planner only computes; ``ZoomEngine`` places the windows and
/// feeds the frames they actually took back in.
///
/// Minimum sizes are never trusted from memory: the verdict is always made
/// from the frames read back in the current step (decision R30).
public enum FitPlanner {
  /// What the frames that windows actually took mean for a step.
  public enum Verdict: Equatable, Sendable {
    /// Every window is inside the usable area, after moving the listed
    /// windows to the given frames. A grown window keeps its top-left corner
    /// and is moved left or up only as far as needed.
    case fits(shifted: [WindowID: CGRect])
    /// At least one window is larger than the virtual display. The value is
    /// the largest percentage at which all of them fit.
    case tooLarge(fittedPercent: Int)
  }

  /// The frame each window should take on a level's virtual display.
  ///
  /// - Parameters:
  ///   - onScreenFrames: Each window's frame as the user sees it now, on the
  ///     real display.
  ///   - geometry: The level the windows move to.
  /// - Returns: The virtual frames, in whole points.
  public static func targets(onScreenFrames: [WindowID: CGRect], geometry: LevelGeometry) -> [WindowID: CGRect] {
    onScreenFrames.mapValues { geometry.toVirtual($0) }
  }

  /// Judges the frames windows took after they were placed.
  ///
  /// - Parameters:
  ///   - actual: The frame each window reports on the virtual display.
  ///   - geometry: The level the windows were placed on.
  /// - Returns: ``Verdict/fits(shifted:)`` or ``Verdict/tooLarge(fittedPercent:)``.
  /// How far a frame may reach over the usable area and still fit, in
  /// points: sizes come back from apps with fractions, and the usable area
  /// of a level is a whole number.
  static let slack: CGFloat = 0.5

  public static func verdict(actual: [WindowID: CGRect], geometry: LevelGeometry) -> Verdict {
    let usable = geometry.virtualUsable
    var fitted = geometry.percent
    var tooLarge = false
    var shifted: [WindowID: CGRect] = [:]

    // Sorted so that the result does not depend on dictionary order.
    for (window, frame) in actual.sorted(by: { $0.key < $1.key }) {
      let wide = frame.width > usable.width + slack
      let tall = frame.height > usable.height + slack
      if wide || tall {
        // The window refused to get small enough for this display.
        tooLarge = true
        let limit = largestPercent(
          minimumSize: frame.size, bindsWidth: wide, bindsHeight: tall,
          realUsable: geometry.realUsable.size, atMost: geometry.percent)
        fitted = min(fitted, limit)
        continue
      }
      // The window fits by size. Keep its corner unless it sticks out.
      var moved = frame
      if moved.maxX > usable.maxX { moved.origin.x = max(usable.minX, usable.maxX - moved.width) }
      if moved.maxY > usable.maxY { moved.origin.y = max(usable.minY, usable.maxY - moved.height) }
      if moved.minX < usable.minX { moved.origin.x = usable.minX }
      if moved.minY < usable.minY { moved.origin.y = usable.minY }
      if moved != frame { shifted[window] = moved }
    }
    return tooLarge ? .tooLarge(fittedPercent: fitted) : .fits(shifted: shifted)
  }

  /// The largest whole percentage at which a window with a minimum size
  /// still fits on the virtual display.
  ///
  /// - Parameters:
  ///   - minimumSize: The size the window refused to go below.
  ///   - bindsWidth: Whether the width was the problem.
  ///   - bindsHeight: Whether the height was the problem.
  ///   - realUsable: The real display's usable size.
  ///   - atMost: The percentage that was tried.
  /// - Returns: A percentage between 100 and `atMost`. 100 means the window
  ///   cannot be zoomed at all.
  ///
  /// ```swift
  /// // A window that will not be shorter than 732 points on a 1084-point screen.
  /// FitPlanner.largestPercent(
  ///   minimumSize: CGSize(width: 1152, height: 732), bindsWidth: false, bindsHeight: true,
  ///   realUsable: CGSize(width: 1728, height: 1084), atMost: 150)  // 148
  /// ```
  public static func largestPercent(
    minimumSize: CGSize, bindsWidth: Bool, bindsHeight: Bool, realUsable: CGSize, atMost: Int
  ) -> Int {
    var percent = atMost
    // Walk down one percent at a time: the rounding of the virtual size makes
    // a closed formula off by one in some cases.
    while percent > ZoomSteps.base {
      let virtual = LevelGeometry.virtualUsableSize(forRealUsable: realUsable, percent: percent)
      // The same half point as in ``verdict(actual:geometry:)``: a percentage
      // that passes there when it is asked for must not be ruled out here.
      let widthFits = !bindsWidth || minimumSize.width <= virtual.width + slack
      let heightFits = !bindsHeight || minimumSize.height <= virtual.height + slack
      if widthFits && heightFits { return percent }
      percent -= 1
    }
    return ZoomSteps.base
  }
}
