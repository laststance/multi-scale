import AppKit
import CoreGraphics
import MultiScaleCore

/// A window as the window server lists it.
struct ServerWindow: Equatable {
  let id: CGWindowID
  let layer: Int
  let owner: pid_t
  /// In global coordinates, with the origin at the top-left of the primary display.
  let frame: CGRect
}

/// Questions to the window server that several parts ask: the presenter for
/// its pictures, the pointer bridge for what is under the pointer.
enum WindowServer {
  /// Every window on screen, front to back.
  static func onScreenWindows() -> [ServerWindow] {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return [] }
    return list.compactMap(window(from:))
  }

  /// One window, on any desktop.
  static func window(_ id: CGWindowID) -> ServerWindow? {
    guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] else { return nil }
    return list.first.flatMap(window(from:))
  }

  /// The numbers of the on-screen windows above a window.
  static func windowNumbers(above window: Int) -> Set<Int> {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenAboveWindow], CGWindowID(window)) as? [[String: Any]] else { return [] }
    return Set(list.compactMap { $0[kCGWindowNumber as String] as? Int })
  }

  /// The window that would take a mouse-down at a point, or 0. Windows that
  /// ignore mouse events, and windows that are transparent there, are skipped.
  ///
  /// - Parameter point: In global coordinates, origin top-left.
  static func windowNumber(takingClickAt point: CGPoint) -> Int {
    NSWindow.windowNumber(at: NSPoint(x: point.x, y: primaryHeight - point.y), belowWindowWithWindowNumber: 0)
  }

  /// The height of the primary display. AppKit measures y from its bottom edge.
  static var primaryHeight: CGFloat { CGDisplayBounds(CGMainDisplayID()).height }

  /// A rectangle in global coordinates, as AppKit wants a window frame.
  static func appKit(_ rect: CGRect) -> NSRect {
    NSRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
  }

  /// A rectangle in global coordinates, in the coordinates of a layer that
  /// fills `container` and measures y from its bottom edge.
  static func layerRect(_ rect: CGRect, in container: CGRect) -> CGRect {
    CGRect(x: rect.minX - container.minX, y: container.maxY - rect.maxY, width: rect.width, height: rect.height)
  }

  private static func window(from info: [String: Any]) -> ServerWindow? {
    guard let number = info[kCGWindowNumber as String] as? Int, let bounds = info[kCGWindowBounds as String] as? [String: Any],
      let frame = CGRect(dictionaryRepresentation: bounds as CFDictionary)
    else { return nil }
    return ServerWindow(
      id: CGWindowID(number), layer: info[kCGWindowLayer as String] as? Int ?? 0,
      owner: pid_t(info[kCGWindowOwnerPID as String] as? Int ?? 0), frame: frame)
  }
}

/// Which windows on a level's display are left out of its picture.
///
/// The capture and the pointer bridge must agree on this, so the rule exists once.
enum PictureRule {
  /// The window layers of the menu bar and of its status items.
  private static let menuBarLayers: Set<Int> = [24, 25]

  /// - Parameters:
  ///   - layer: The window's layer.
  ///   - owner: The process that owns the window.
  ///   - frame: The window's frame in global coordinates.
  ///   - level: The level whose display the window is on.
  /// - Returns: Whether the picture leaves the window out.
  static func isLeftOut(layer: Int, owner: pid_t, frame: CGRect, level: LevelSnapshot) -> Bool {
    // The desktop and the wallpaper sit below layer 0.
    if layer < 0 || menuBarLayers.contains(layer) { return true }
    if owner == getpid() { return true }
    // A window of an app that is not zoomed here and that covers the whole
    // display is some tool's overlay, not content.
    if !level.pids.contains(owner) {
      let usable = level.geometry.virtualUsable
      let covered = frame.intersection(usable)
      if covered.width >= usable.width - 1, covered.height >= usable.height - 1 { return true }
    }
    return false
  }
}
