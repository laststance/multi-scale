import AppKit
import ApplicationServices
import CPrivateAPI
import CoreGraphics
import MultiScaleCore

/// The time limit for one question to another app, in seconds.
///
/// A hung app can never stall the engine for longer than this per call
/// (decision R1). The engine reports the app with MS2005.
let accessibilityTimeLimit: Float = 1.0

/// Running apps, from the workspace.
final class WorkspaceApps: AppPort {
  func frontmostApp() -> AppIdentity? {
    NSWorkspace.shared.frontmostApplication.flatMap(Self.identity)
  }

  func runningApps() -> [AppIdentity] {
    NSWorkspace.shared.runningApplications.compactMap(Self.identity)
  }

  /// An app the tool can zoom: one that can own windows.
  ///
  /// A program without a bundle (a development build started from a
  /// terminal) has no bundle id; it is named after its executable instead.
  static func identity(_ app: NSRunningApplication) -> AppIdentity? {
    guard app.activationPolicy != .prohibited, !app.isTerminated else { return nil }
    let executable = app.executableURL?.lastPathComponent ?? "pid\(app.processIdentifier)"
    let bundleID = app.bundleIdentifier ?? "unbundled.\(executable)"
    return AppIdentity(pid: app.processIdentifier, bundleID: bundleID, name: app.localizedName ?? executable)
  }
}

/// The two permissions.
final class SystemPermissions: PermissionPort {
  func accessibilityGranted() -> Bool { AXIsProcessTrusted() }
  func screenRecordingGranted() -> Bool { CGPreflightScreenCaptureAccess() }
}

/// Other apps' windows, through Accessibility.
///
/// Every call is made on the engine's queue and is limited to one second by
/// the messaging timeout. The event tap never calls into this type.
///
/// The tool's own windows are the exception to "other apps": the setup
/// window is zoomed by its own demo. A request to them is not sent anywhere.
/// AppKit serves it on the calling thread, so ``ownWindows(_:_:)`` moves
/// those calls to the main thread.
final class AccessibilityWindows: WindowPort {
  /// Window elements from the last listing of each app, to avoid a second
  /// listing per move. A new listing of an app replaces that app's elements,
  /// and the elements of apps that have ended go with it: the cache holds
  /// what exists, not everything that ever did.
  private var elements: [WindowID: (owner: Int32, element: AXUIElement)] = [:]

  func windows(of pid: Int32) throws -> [WindowInfo] {
    try Self.ownWindows(pid) { try list(pid) }
  }

  /// Runs Accessibility work for a process on the thread it needs.
  ///
  /// A request to another process travels to that process. A request to this
  /// process is served by AppKit right here, on the calling thread; off the
  /// main thread AppKit stops the process as soon as the window changes its
  /// display ("Must only be used from the main thread", seen on macOS 26).
  /// Used by this type, and by the display adapter when it moves a stray
  /// window off a level's display.
  ///
  /// - Parameters:
  ///   - pid: The process the work is about.
  ///   - work: The Accessibility calls.
  /// - Returns: What `work` returns.
  /// - Throws: What `work` throws.
  static func ownWindows<T>(_ pid: Int32, _ work: () throws -> T) throws -> T {
    // Answered or timed out, the request came back: on the engine's queue
    // that is a sign of life for the heartbeat.
    defer { EngineProgress.mark() }
    // Another process: the request goes there, from any thread.
    guard pid == getpid() else { return try work() }
    return try onMain { Result { try work() } }.get()
  }

  private func list(_ pid: Int32) throws -> [WindowInfo] {
    guard AXIsProcessTrusted() else { throw WindowPortError.notPermitted }
    let app = AXUIElementCreateApplication(pid)
    AXUIElementSetMessagingTimeout(app, accessibilityTimeLimit)

    var value: CFTypeRef?
    let error = AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &value)
    switch error {
    case .success:
      break
    case .noValue, .attributeUnsupported, .invalidUIElement, .notImplemented:
      // An app without windows, or one that is just going away. What was
      // known about its windows is no longer true: an element kept from the
      // listing before would be handed out for a window that is gone.
      elements = elements.filter { $0.value.owner != pid }
      return []
    case .apiDisabled:
      throw WindowPortError.notPermitted
    default:
      // cannotComplete: the app did not answer within the limit.
      throw WindowPortError.noAnswer
    }

    // This listing replaces what was known about the app's windows, and the
    // elements of processes that no longer exist are dropped with them.
    elements = elements.filter { $0.value.owner != pid && (kill($0.value.owner, 0) == 0 || errno != ESRCH) }
    var result: [WindowInfo] = []
    for element in (value as? [AXUIElement]) ?? [] {
      // Every window costs several questions to its app. Each window that
      // was read is a sign of life of the engine: an app with many windows
      // that answers slowly must not look like a hang (decision R7).
      defer { EngineProgress.mark() }
      AXUIElementSetMessagingTimeout(element, accessibilityTimeLimit)
      guard let frame = Self.frame(of: element) else { continue }
      var number: CGWindowID = 0
      _ = MSWindowNumber(element, &number)
      let subrole = Self.string(element, kAXSubroleAttribute)
      let info = WindowInfo(
        id: number, pid: pid, title: Self.string(element, kAXTitleAttribute) ?? "", frame: frame,
        isStandard: !Self.isOwnHelper(number, pid: pid) && Self.isStandard(subrole: subrole, size: frame.size),
        isMinimized: Self.bool(element, kAXMinimizedAttribute), isFullScreen: Self.bool(element, "AXFullScreen"))
      if number != 0 { elements[number] = (pid, element) }
      result.append(info)
    }
    return result
  }

  func setFrame(_ frame: CGRect, window: WindowID, pid: Int32) throws -> CGRect {
    let element = try element(for: window, pid: pid)
    return try Self.ownWindows(pid) {
      // Size, position, size: the first size lets the window fit its target
      // display, the second undoes any clamp the old display caused.
      var moveReached = false
      do {
        try set(element, kAXSizeAttribute, size: frame.size)
        moveReached = true
        try set(element, kAXPositionAttribute, point: frame.origin)
        try set(element, kAXSizeAttribute, size: frame.size)
      } catch WindowPortError.windowGone where moveReached {
        // A part of the move is already on the window: "gone" is not a safe answer to where it closed.
        throw WindowPortError.windowGoneAfterMove
      }
      guard let actual = Self.frame(of: element) else { throw WindowPortError.noAnswer }
      return actual
    }
  }

  func exists(window: WindowID) -> Bool {
    guard window != 0 else { return false }
    // "Could not look" is not "gone": an entry whose window is taken for
    // closed is dropped, and a window that is in fact away would be left
    // without a record. So a list that could not be read counts as "exists".
    // `optionIncludingWindow` omits a hidden or minimized window although the
    // window server still has it, so the whole list is scanned instead.
    guard let list = CGWindowListCopyWindowInfo([.optionAll], 0) as? [[String: Any]] else { return true }
    return list.contains { ($0[kCGWindowNumber as String] as? CGWindowID) == window }
  }

  func leaveFullScreen(window: WindowID, pid: Int32) throws {
    let element = try element(for: window, pid: pid)
    let error = try Self.ownWindows(pid) { AXUIElementSetAttributeValue(element, "AXFullScreen" as CFString, kCFBooleanFalse) }
    switch error {
    case .cannotComplete: throw WindowPortError.noAnswer
    // Answers that three seconds of waiting do not change.
    case .apiDisabled: throw WindowPortError.notPermitted
    case .invalidUIElement: throw WindowPortError.windowGone
    default: break
    }
    // Leaving full screen is animated; wait until the window says it is out.
    // Each look is a call of its own, so the main thread is free in between.
    // Only a "no" counts: a window that is still in full screen after three
    // seconds, or an app that does not say, has not left it, and a frame set
    // on it now would be lost.
    // Three seconds as a whole. An app that took the request and then stops
    // answering would otherwise cost the time limit of a question at every
    // look, thirty times over, with the engine waiting.
    let deadline = ProcessInfo.processInfo.systemUptime + 3
    defer { AXUIElementSetMessagingTimeout(element, accessibilityTimeLimit) }
    while true {
      let left = deadline - ProcessInfo.processInfo.systemUptime
      guard left > 0 else { break }
      AXUIElementSetMessagingTimeout(element, Float(min(Double(accessibilityTimeLimit), left)))
      if (try? Self.ownWindows(pid) { Self.flag(element, "AXFullScreen") }) == .some(.some(false)) { return }
      usleep(100_000)
    }
    throw WindowPortError.noAnswer
  }

  func bringForward(pid: Int32) {
    NSRunningApplication(processIdentifier: pid)?.activate()
    // macOS switches to the desktop that holds the app's windows; give it time.
    usleep(700_000)
  }

  // MARK: Helpers

  /// The Accessibility element of a window, from the last listing or a new one.
  private func element(for window: WindowID, pid: Int32) throws -> AXUIElement {
    if let known = elements[window], known.owner == pid { return known.element }
    _ = try windows(of: pid)
    guard let found = elements[window], found.owner == pid else { throw WindowPortError.windowGone }
    return found.element
  }

  private func set(_ element: AXUIElement, _ attribute: String, size: CGSize) throws {
    var size = size
    guard let value = AXValueCreate(.cgSize, &size) else { return }
    try check(AXUIElementSetAttributeValue(element, attribute as CFString, value))
  }

  private func set(_ element: AXUIElement, _ attribute: String, point: CGPoint) throws {
    var point = point
    guard let value = AXValueCreate(.cgPoint, &point) else { return }
    try check(AXUIElementSetAttributeValue(element, attribute as CFString, value))
  }

  /// Turns an Accessibility error into the engine's vocabulary.
  private func check(_ error: AXError) throws {
    switch error {
    case .success, .attributeUnsupported, .illegalArgument, .failure:
      // A window that cannot be resized refuses the size; the readback tells.
      return
    case .invalidUIElement:
      throw WindowPortError.windowGone
    case .apiDisabled:
      throw WindowPortError.notPermitted
    default:
      throw WindowPortError.noAnswer
    }
  }

  /// A window's frame as its app reports it, or `nil` when the app does not
  /// answer or answers with something that is not a point and a size.
  ///
  /// The values come from the other app's own Accessibility code, so their
  /// type is checked before it is relied on: an app built with another
  /// toolkit can hand over a number or a string. Also used by the display
  /// adapter when it moves a stray window.
  static func frame(of element: AXUIElement) -> CGRect? {
    var position: CFTypeRef?
    var size: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, kAXPositionAttribute as CFString, &position) == .success,
      AXUIElementCopyAttributeValue(element, kAXSizeAttribute as CFString, &size) == .success,
      let position, let size, CFGetTypeID(position) == AXValueGetTypeID(), CFGetTypeID(size) == AXValueGetTypeID()
    else { return nil }
    var point = CGPoint.zero
    var extent = CGSize.zero
    // The casts cannot fail any more: both values are AXValue.
    guard AXValueGetValue(position as! AXValue, .cgPoint, &point), AXValueGetValue(size as! AXValue, .cgSize, &extent) else { return nil }
    return CGRect(origin: point, size: extent)
  }

  private static func string(_ element: AXUIElement, _ attribute: String) -> String? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
    return value as? String
  }

  /// A yes-or-no attribute, or `nil` when the app did not say.
  private static func flag(_ element: AXUIElement, _ attribute: String) -> Bool? {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return nil }
    return value as? Bool
  }

  private static func bool(_ element: AXUIElement, _ attribute: String) -> Bool {
    var value: CFTypeRef?
    guard AXUIElementCopyAttributeValue(element, attribute as CFString, &value) == .success else { return false }
    return (value as? Bool) ?? false
  }

  /// Whether a window is one of the kinds that are zoomed.
  /// Whether a window is the tool at work rather than a window to zoom.
  ///
  /// Of the tool's own windows only the ones with a title bar are "an app's
  /// windows": the setup window during its demo, and Settings. The pictures,
  /// the stills, the HUD, notices and the popover have none. Counted as
  /// content they were moved to the level's display with the demo window,
  /// where the HUD could not be seen, and the picture, which is as large as
  /// the screen, made every zoom after the first "too large to fit".
  ///
  /// Main thread only for the tool's own process, which is where
  /// ``ownWindows(_:_:)`` runs the listing.
  static func isOwnHelper(_ window: CGWindowID, pid: Int32) -> Bool {
    guard pid == getpid() else { return false }
    return !(NSApp.window(withWindowNumber: Int(window))?.styleMask.contains(.titled) ?? false)
  }

  private static func isStandard(subrole: String?, size: CGSize) -> Bool {
    switch subrole {
    case "AXStandardWindow", "AXDialog", "AXFloatingWindow", "AXSystemDialog", "AXSystemFloatingWindow":
      return true
    case nil, "AXUnknown":
      // Some apps do not name their windows' kind. Tiny ones are helpers.
      return size.width >= 100 && size.height >= 100
    default:
      return false
    }
  }
}
