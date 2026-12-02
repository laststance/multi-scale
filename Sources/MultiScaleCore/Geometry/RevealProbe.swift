import Foundation

/// Where the reveal check probes a window's picture, as a pure function
/// (issue #18).
///
/// A window is taken for revealed once its live picture shows something where
/// the window is. Probing only the centre fails windows whose centre is
/// transparent — a window with a hole, an overlay that counts as a standard
/// window — so the probe looks at the centre first and then at points towards
/// the corners and the title bar, and any one of them showing content is
/// enough.
public enum RevealProbe {
  /// The points to probe for a window, most telling first.
  ///
  /// - Parameters:
  ///   - frame: The window's frame on the virtual display, in global coordinates.
  ///   - usable: The virtual display's usable area, inset by two points so a
  ///     probe never lands on the edge itself.
  /// - Returns: The centre, then points at a tenth of the way from each corner,
  ///   then the middle of the title bar's height — each clamped into the usable
  ///   area, each only while it lies inside the window's frame, without repeats.
  public static func points(for frame: CGRect, usable: CGRect) -> [CGPoint] {
    let inset = usable.insetBy(dx: 2, dy: 2)
    func clamped(_ point: CGPoint) -> CGPoint {
      CGPoint(
        x: min(max(point.x, inset.minX), inset.maxX),
        y: min(max(point.y, inset.minY), inset.maxY))
    }
    // AppKit's y grows upwards: the title bar is near the frame's maxY.
    let candidates = [
      CGPoint(x: frame.midX, y: frame.midY),
      CGPoint(x: frame.minX + frame.width / 10, y: frame.minY + frame.height / 10),
      CGPoint(x: frame.maxX - frame.width / 10, y: frame.maxY - frame.height / 10),
      CGPoint(x: frame.minX + frame.width / 10, y: frame.maxY - frame.height / 10),
      CGPoint(x: frame.maxX - frame.width / 10, y: frame.minY + frame.height / 10),
      CGPoint(x: frame.midX, y: frame.maxY - 12),
    ]
    var seen: Set<String> = []
    var points: [CGPoint] = []
    for candidate in candidates where frame.insetBy(dx: -1, dy: -1).contains(candidate) {
      let point = clamped(candidate)
      let key = "\(Int(point.x)),\(Int(point.y))"
      if seen.insert(key).inserted { points.append(point) }
    }
    return points
  }
}
