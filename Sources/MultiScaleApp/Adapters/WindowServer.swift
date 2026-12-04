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

  /// Every window the window server knows, shown or not: minimized windows
  /// and windows on other desktops are among them, and so are the many
  /// windows an app holds without ever showing them.
  ///
  /// - Returns: `nil` when the list could not be read, which is not "no windows".
  static func allWindows() -> [ServerWindow]? {
    guard let list = CGWindowListCopyWindowInfo([.optionAll], kCGNullWindowID) as? [[String: Any]] else { return nil }
    return list.compactMap(window(from:))
  }

  /// The windows that are shown on some desktop, the one in front or another.
  /// A minimized window is not among them, and neither is a window its app
  /// holds without showing it.
  ///
  /// - Returns: `nil` when AppKit gave no list, which is not "no windows".
  static func windowsShownOnAnyDesktop() -> Set<CGWindowID>? {
    // AppKit's own list, so the main thread.
    guard let numbers = onMain({ NSWindow.windowNumbers(options: [.allApplications, .allSpaces]) }) else { return nil }
    return Set(numbers.map { CGWindowID($0.intValue) })
  }

  /// One window, on any desktop.
  static func window(_ id: CGWindowID) -> ServerWindow? {
    guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] else { return nil }
    return list.first.flatMap(window(from:))
  }

  /// Whether a window is known to be gone: the window server answered, and
  /// it has no such window. An unanswered question is not "gone".
  static func isGone(_ id: CGWindowID) -> Bool {
    guard let list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] else { return false }
    return list.first.flatMap(window(from:)) == nil
  }

  /// The window that would take a mouse-down at a point, or 0. Windows that
  /// ignore mouse events, and windows that are transparent there, are skipped.
  ///
  /// - Parameters:
  ///   - point: In global coordinates, origin top-left.
  ///   - window: Only windows below this one are considered; 0 for all.
  static func windowNumber(takingClickAt point: CGPoint, below window: Int = 0) -> Int {
    NSWindow.windowNumber(at: NSPoint(x: point.x, y: primaryHeight - point.y), belowWindowWithWindowNumber: window)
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

  /// Whether a window is on a level's display.
  ///
  /// A window is shown on one display only. A window of the real display that
  /// hangs over the corner where the two displays touch overlaps the level's
  /// bounds on paper, but most of it is elsewhere.
  static func isOn(_ level: LevelSnapshot, frame: CGRect) -> Bool {
    let onLevel = frame.intersection(level.geometry.virtualBounds)
    guard !onLevel.isNull, !onLevel.isEmpty else { return false }
    let onReal = frame.intersection(level.geometry.realBounds)
    let realArea = onReal.isNull ? 0 : onReal.width * onReal.height
    return onLevel.width * onLevel.height > realArea
  }

  /// - Parameters:
  ///   - layer: The window's layer.
  ///   - owner: The process that owns the window.
  ///   - bundleID: The owning application's bundle identifier, when known.
  ///   - frame: The window's frame in global coordinates.
  ///   - level: The level whose display the window is on.
  /// - Returns: Whether the picture leaves the window out.
  static func isLeftOut(layer: Int, owner: pid_t, bundleID: String?, frame: CGRect, level: LevelSnapshot) -> Bool {
    // The desktop and the wallpaper sit below layer 0; the system's own
    // marks at a display's corners sit at the cursor's layer.
    if layer < 0 || menuBarLayers.contains(layer) || layer >= Int(CGWindowLevelForKey(.cursorWindow)) { return true }
    // A large window of an app that is not zoomed here is some tool's overlay
    // of the whole display, not content. Half the display is the limit, not
    // all of it, because such overlays lag behind when a display changes size.
    if !level.pids.contains(owner), !isAssistiveVisual(bundleID) {
      let usable = level.geometry.virtualUsable
      let covered = frame.intersection(usable)
      if covered.width >= usable.width / 2, covered.height >= usable.height / 2 { return true }
    }
    return false
  }

  /// Whether the process draws the system's assistive visuals. Their display-wide
  /// windows are transparent containers for focus rings, captions and Hover Text,
  /// not the foreign-tool overlays the large-window rule is meant to hide.
  private static func isAssistiveVisual(_ bundleID: String?) -> Bool {
    [
      "com.apple.VoiceOver",
      "com.apple.AccessibilityVisualsAgent",
      "com.apple.accessibility.AXVisualSupportAgent",
      "com.apple.KeyboardAccessAgent",
    ].contains(bundleID)
  }
}
