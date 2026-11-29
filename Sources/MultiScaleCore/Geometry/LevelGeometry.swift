import CoreGraphics
import Foundation

extension CGRect {
  /// Whether all four numbers are finite: neither infinite nor "not a number".
  ///
  /// Asked wherever a frame comes from outside (an app's answer through
  /// Accessibility) before it is computed with or put on record.
  var isFinite: Bool { origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite }
}

/// The one mapping between a real display and the virtual display of a level.
///
/// A level is one real display at one applied percentage. Its virtual display
/// is smaller by that percentage, and the picture of the virtual display's
/// usable area is drawn over the real display's usable area. Everything that
/// needs to convert between the two (placing windows, cropping the capture,
/// moving the pointer) takes the conversion from here, so the rounding rules
/// exist once.
///
/// All rectangles are in global display coordinates: origin at the top-left of
/// the main display, y growing downwards, in points. "Usable" means the display
/// without its menu bar and Dock.
///
/// Sizes are whole points, so the factor on each axis is *measured* from the
/// two usable sizes instead of being assumed equal to the percentage. It
/// differs from it by at most half a point divided by the virtual size.
public struct LevelGeometry: Equatable, Codable, Sendable {
  /// The applied percentage, for example 125 or a fitted 148.
  public let percent: Int
  /// The whole real display.
  public let realBounds: CGRect
  /// The real display without menu bar and Dock: where the picture is drawn.
  public let realUsable: CGRect
  /// The whole virtual display.
  public let virtualBounds: CGRect
  /// The virtual display without its own menu bar: what the picture shows.
  public let virtualUsable: CGRect

  public init(percent: Int, realBounds: CGRect, realUsable: CGRect, virtualBounds: CGRect, virtualUsable: CGRect) {
    self.percent = percent
    self.realBounds = realBounds
    self.realUsable = realUsable
    self.virtualBounds = virtualBounds
    self.virtualUsable = virtualUsable
  }

  /// Horizontal scale from virtual points to real points.
  public var factorX: CGFloat { realUsable.width / virtualUsable.width }

  /// Vertical scale from virtual points to real points.
  public var factorY: CGFloat { realUsable.height / virtualUsable.height }

  /// The usable size a virtual display needs for a percentage.
  ///
  /// - Parameters:
  ///   - realUsable: The real display's usable size.
  ///   - percent: The percentage to apply.
  /// - Returns: The real size divided by the percentage, in whole points.
  public static func virtualUsableSize(forRealUsable realUsable: CGSize, percent: Int) -> CGSize {
    CGSize(
      width: (realUsable.width * 100 / CGFloat(percent)).rounded(),
      height: (realUsable.height * 100 / CGFloat(percent)).rounded()
    )
  }

  /// Converts a point on the real display to the matching point on the
  /// virtual display.
  ///
  /// Inside the usable area the conversion is linear. A point in the real menu
  /// bar maps into the virtual display's menu bar strip, so that the two strips
  /// correspond.
  public func toVirtual(_ point: CGPoint) -> CGPoint {
    let x = virtualUsable.minX + (point.x - realUsable.minX) / factorX
    let y: CGFloat
    if point.y < realUsable.minY {
      // Above the usable area: the menu bar strips correspond linearly.
      let realStrip = realUsable.minY - realBounds.minY
      let virtualStrip = virtualUsable.minY - virtualBounds.minY
      let fraction = realStrip > 0 ? (point.y - realBounds.minY) / realStrip : 0
      y = virtualBounds.minY + fraction * virtualStrip
    } else {
      y = virtualUsable.minY + (point.y - realUsable.minY) / factorY
    }
    return CGPoint(x: x, y: y)
  }

  /// Converts a point on the virtual display to the matching point on the
  /// real display. The inverse of ``toVirtual(_:)-(CGPoint)``.
  public func toReal(_ point: CGPoint) -> CGPoint {
    let x = realUsable.minX + (point.x - virtualUsable.minX) * factorX
    let y: CGFloat
    if point.y < virtualUsable.minY {
      // In the virtual menu bar strip: map into the real menu bar.
      let realStrip = realUsable.minY - realBounds.minY
      let virtualStrip = virtualUsable.minY - virtualBounds.minY
      let fraction = virtualStrip > 0 ? (point.y - virtualBounds.minY) / virtualStrip : 0
      y = realBounds.minY + fraction * realStrip
    } else {
      y = realUsable.minY + (point.y - virtualUsable.minY) * factorY
    }
    return CGPoint(x: x, y: y)
  }

  /// Converts a window frame on the real display to the frame it takes on the
  /// virtual display, in whole points.
  public func toVirtual(_ frame: CGRect) -> CGRect {
    let origin = toVirtual(frame.origin)
    return CGRect(
      x: origin.x.rounded(),
      y: origin.y.rounded(),
      width: (frame.width / factorX).rounded(),
      height: (frame.height / factorY).rounded()
    )
  }

  /// Converts a window frame on the virtual display to the frame its picture
  /// has on the real display, in whole points.
  public func toReal(_ frame: CGRect) -> CGRect {
    let origin = toReal(frame.origin)
    return CGRect(
      x: origin.x.rounded(),
      y: origin.y.rounded(),
      width: (frame.width * factorX).rounded(),
      height: (frame.height * factorY).rounded()
    )
  }

  /// Converts a window frame without rounding, for drawing.
  public func toRealExact(_ frame: CGRect) -> CGRect {
    let origin = toReal(frame.origin)
    return CGRect(x: origin.x, y: origin.y, width: frame.width * factorX, height: frame.height * factorY)
  }
}
