import AppKit
import MultiScaleCore
import SwiftUI

/// The setup window: the two permissions, then the demo.
///
/// It checks the permissions every second while it is open. When both are
/// granted its content becomes the demo: the window is an app like any other,
/// and the first Command-plus zooms it. Main thread only.
final class SetupWindowController: NSObject, NSWindowDelegate {
  /// Called when the user chooses "Done", or closes the window during the
  /// demo. The receiver resets this window's zoom and then calls the block it
  /// is given, on the main thread: the window closes only once it is back at
  /// its real frame. A window that closes on its way back cannot be put back.
  ///
  /// The block takes whether the window is back: `false` leaves the window
  /// open, saying that it could not be put back, so that "Done" can be tried again.
  var onDone: (@escaping (Bool) -> Void) -> Void = { $0(true) }
  /// Called when the user chooses "Restart multi-scale".
  var onRestart: () -> Void = {}
  /// Called when a permission was granted while the window was open.
  var onGranted: () -> Void = {}
  /// Whether the event tap is running. Wired by the interface, which owns the
  /// tap; the window itself cannot see it (issue #33).
  var tapIsRunning: () -> Bool = { true }

  /// After this long without a grant the row shows how to reset the grant (MS1003).
  private static let stillWaitingAfter: TimeInterval = 20

  private let window: NSWindow
  private let hosting: NSHostingView<SetupView>
  private var model = SetupModel(accessibility: .notGranted, screenRecording: .notGranted)
  private var timer: Timer?
  /// When the user went to System Settings for a permission.
  private var askedAt: [Permission: Date] = [:]
  private var finished = false
  /// Whether the window is on its way back to its real frame. Only the end
  /// of that way closes it then, and no key zooms it meanwhile.
  private var ending = false
  /// Whether the demo's window could not be put back at its end and is
  /// still owed its place.
  private var restoreOwed = false

  override init() {
    hosting = NSHostingView(rootView: SetupView(model: model))
    window = NSWindow(
      contentRect: NSRect(origin: .zero, size: Tokens.Size.setupWindow), styleMask: [.titled, .closable], backing: .buffered,
      defer: false)
    super.init()
    window.title = Strings.Setup.windowTitle
    window.isReleasedWhenClosed = false
    window.contentView = hosting
    window.delegate = self
    window.center()
    // A restart reopens the window in the same place.
    window.setFrameAutosaveName("io.laststance.multi-scale.setup")
  }

  /// Whether the demo was on screen since the window opened. From then on
  /// the window may be zoomed, whatever the permissions are a moment later:
  /// closing it puts it back first.
  private var demoWasShown = false
  /// The demo's last outcome, kept across a loss of a permission. The rows
  /// replace the demo while a permission is missing, but the outcome is not
  /// theirs to take: a failure's explanation, or the demo's end, is still what
  /// the demo shows when the permission is back (the review's finding in #30).
  private var lastDemoOutcome: DemoState?

  /// Whether the demo is showing, which is when Command-plus zooms this window.
  var isDemo: Bool {
    if case .demo = model.phase { return window.isVisible && !ending }
    return false
  }

  /// Whether the demo is showing and has the keys: with another window of
  /// the tool in front (Settings), Command-plus is not the demo's.
  var isDemoKey: Bool { isDemo && window.isKeyWindow }

  /// Opens the window and brings it forward.
  func show() {
    refresh()
    timer?.invalidate()
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in self?.refresh() }
    // Only while it is closed: an open window may be zoomed by its own demo,
    // and then it is on a display of the tool's own on purpose.
    if !window.isVisible { DisplayAdapter.keepOnRealScreen(window) }
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }

  /// Takes the result of a zoom of this window during the demo.
  func zoomReplied(_ result: Result<ZoomOutcome, MSFailure>) {
    guard case .demo = model.phase else { return }
    // A window that could not be put back keeps saying so, with its way
    // back, until it is zoomed again: an answer that arrives late (a reset
    // that was under way) must not put "Press ⌘ +" in its place.
    if restoreOwed {
      guard case .success(let outcome) = result, outcome.appliedPercent > ZoomSteps.base else { return }
      restoreOwed = false
    }
    switch result {
    case .success(let outcome):
      // Zooming back to 100% returns to the instruction.
      let demoState: DemoState = outcome.appliedPercent > ZoomSteps.base ? .after : .before
      lastDemoOutcome = demoState
      model.phase = .demo(demoState)
    case .failure(let failure):
      let failureState = DemoState.failed(code: failure.code.rawValue)
      lastDemoOutcome = failureState
      model.phase = .demo(failureState)
    }
    render()
  }

  /// Closes the window without calling ``onDone``.
  func close() {
    finished = true
    timer?.invalidate()
    timer = nil
    window.close()
  }

  func windowShouldClose(_ sender: NSWindow) -> Bool {
    // On its way back the window is closed by the end of that way, not by a
    // second click on the close button.
    if ending { return false }
    // The close button during the demo ends the demo like "Done" does: the
    // window first goes back to its real frame, then it closes. Also after
    // a permission was taken away in the middle of the demo: the rows are
    // back then, and the window can still be zoomed.
    if !finished, demoWasShown {
      endDemo()
      return false
    }
    return true
  }

  /// Ends the demo: this window's zoom is reset, and then the window closes.
  /// A window that could not be put back stays open and says so.
  private func endDemo() {
    guard !finished, !ending else { return }
    ending = true
    onDone { [weak self] back in
      guard let self else { return }
      ending = false
      if back {
        close()
      } else {
        restoreOwed = true
        lastDemoOutcome = .notPutBack
        model.phase = .demo(.notPutBack)
        render()
      }
    }
  }

  func windowWillClose(_ notification: Notification) {
    timer?.invalidate()
    timer = nil
    // A close that asked nobody (the app is ending) still ends the demo.
    if !finished, demoWasShown {
      finished = true
      onDone { _ in }
    }
  }

  // MARK: State

  /// Reads the permissions and moves between the row states and the demo.
  private func refresh() {
    let accessibility = AXIsProcessTrusted()
    let screenRecording = CGPreflightScreenCaptureAccess()
    let before = (model.accessibility.isGranted, model.screenRecording == .granted)
    // A grant that took effect ends its request. Kept, the time of that
    // request would make a later one (the grant was taken away again) look
    // twenty seconds old from its first moment.
    if accessibility { askedAt[.accessibility] = nil }
    if screenRecording { askedAt[.screenRecording] = nil }

    model.accessibility = accessibility ? .granted : waitingState(for: .accessibility, service: "Accessibility")
    if screenRecording {
      model.screenRecording = .granted
    } else if Self.screenRecordingIsAllowedButNotInEffect() {
      // macOS applies this grant only to a process started after it.
      model.screenRecording = .restartNeeded
    } else {
      model.screenRecording = waitingState(for: .screenRecording, service: "ScreenCapture")
    }
    // The phase follows the permissions in both directions: a grant that is
    // withdrawn while the demo shows brings the rows back, because "Press
    // ⌘ +" must never be on screen while it cannot work.
    switch SetupPhaseDecision.make(accessibilityGranted: accessibility, screenRecordingGranted: screenRecording, tapRunning: tapIsRunning()) {
    case .demo:
      // A window that could not be put back keeps its way back when a
      // permission went away and came again in between: "Press ⌘ +" in its
      // place would leave the window where it is, with no button to try again.
      // The same holds for a demo state already chosen: only the rows or the
      // tap-off line replace it, never a second beginning.
      // The outcome a permission loss interrupted is still the demo's:
      // a failure's explanation is not lost with the rows, and neither is the end.
      if model.phase == .permissions || model.phase == .tapOff {
        model.phase = .demo(DemoOutcome.atReturn(restoreOwed: restoreOwed, interrupted: lastDemoOutcome))
      }
      demoWasShown = true
    case .permissions:
      model.phase = .permissions
    case .tapOff:
      // A demo that was under way stays what it is: its window may be zoomed,
      // and only its own end puts it back. The tap-off line is for the window
      // that has not begun.
      if !demoWasShown { model.phase = .tapOff }
    }
    // Only a permission that was not there before: one that was taken away
    // changes the pair too, and is no grant.
    if (accessibility && !before.0) || (screenRecording && !before.1) { onGranted() }
    render()
  }

  private func waitingState(for permission: Permission, service: String) -> PermissionState {
    guard let asked = askedAt[permission] else { return .notGranted }
    return Date().timeIntervalSince(asked) < Self.stillWaitingAfter
      ? .waiting : .stillWaiting(command: Strings.Setup.resetCommand(service: service))
  }

  /// Whether Screen Recording is switched on in System Settings although this
  /// process still runs without it.
  ///
  /// The window server gives out the titles of other apps' windows only with
  /// the grant, and does so at once. Only the presence of a title is looked
  /// at; no title is read or kept.
  private static func screenRecordingIsAllowedButNotInEffect() -> Bool {
    guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] else { return false }
    let own = getpid()
    return list.contains { window in
      (window[kCGWindowOwnerPID as String] as? Int32) != own && (window[kCGWindowLayer as String] as? Int) == 0
        && window[kCGWindowName as String] != nil
    }
  }

  private func render() {
    var actions = SetupActions()
    actions.openSystemSettings = { [weak self] permission in self?.openSystemSettings(for: permission) }
    actions.restart = { [weak self] in self?.onRestart() }
    actions.copyCommand = { command in
      NSPasteboard.general.clearContents()
      NSPasteboard.general.setString(command, forType: .string)
    }
    actions.done = { [weak self] in self?.endDemo() }
    hosting.rootView = SetupView(model: model, actions: actions)
  }

  /// Opens the exact pane of System Settings and starts waiting for the grant.
  /// Called by the row's button, and by the popover's "Fix…".
  func openSystemSettings(for permission: Permission) {
    askedAt[permission] = Date()
    let pane: String
    switch permission {
    case .accessibility:
      pane = "Privacy_Accessibility"
      // Adds the app to the list, so the user only has to switch it on.
      _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary)
    case .screenRecording:
      pane = "Privacy_ScreenCapture"
      CGRequestScreenCaptureAccess()
    }
    if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    refresh()
  }
}
