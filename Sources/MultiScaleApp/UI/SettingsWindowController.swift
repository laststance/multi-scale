import AppKit
import MultiScaleCore
import ServiceManagement
import SwiftUI

/// The Settings window: one grouped form.
///
/// The view only shows values and reports changes; this controller turns a
/// change into an edit of the settings and hands the view a new model.
/// Main thread only.
final class SettingsWindowController: NSObject {
  /// Reads the current settings and zoom state.
  var state: () -> (settings: MultiScaleCore.Settings, snapshot: ZoomSnapshot) = { (MultiScaleCore.Settings(), ZoomSnapshot()) }
  /// Applies an edit to the settings. The model is refreshed afterwards.
  var edit: (@escaping (inout MultiScaleCore.Settings) -> Void) -> Void = { _ in }
  /// Called when the user asks for the demo.
  var onShowDemo: () -> Void = {}
  /// Puts an app that is being removed from the list back to 100%. The
  /// second value is called on the main thread with whether the app is back
  /// (or was not running): only then is its entry forgotten.
  var onRemove: (String, @escaping (Bool) -> Void) -> Void = { _, done in done(true) }
  /// Produces the `doctor` report as text and hands it over on the main
  /// thread. The report asks the engine, so it is never made on the main thread.
  var doctorReport: (@escaping (String) -> Void) -> Void = { $0("") }

  /// Where the project lives.
  static let repositoryURL = URL(string: "https://github.com/laststance/multi-scale")
  static let newIssueURL = URL(string: "https://github.com/laststance/multi-scale/issues/new?template=bug_report.md")

  private let window: NSWindow
  private let hosting: NSHostingView<SettingsView>
  /// Apps whose Remove left a window away, with their names: their rows
  /// stay until the window is back, so that Remove can be tried again. The
  /// name is kept here because the settings may hold nothing about the app
  /// any more: the reset that failed remembers 100%, and an entry with
  /// nothing but that is dropped. Main thread only.
  private var removalOwed: [String: String] = [:]

  override init() {
    hosting = NSHostingView(
      rootView: SettingsView(
        model: SettingsModel(
          launchAtLogin: false, showHUD: true, showHint: true, keepPointerSpeed: true, apps: [], version: MultiScaleVersion.current)))
    window = NSWindow(
      contentRect: NSRect(x: 0, y: 0, width: Tokens.Size.settingsWidth, height: Tokens.Size.settingsHeight), styleMask: [.titled, .closable, .miniaturizable],
      backing: .buffered, defer: false)
    super.init()
    window.title = Strings.SettingsText.windowTitle
    window.isReleasedWhenClosed = false
    window.contentView = hosting
    window.center()
    window.setFrameAutosaveName("io.laststance.multi-scale.settings")
    // The user allows the login item in System Settings and comes back: the
    // hint about that must be gone then, without closing this window first.
    NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
      self?.refresh()
    }
  }

  /// Opens the window and brings it forward.
  func show() {
    render()
    // Opened while a zoomed app is in front, the window would be centred on
    // that app's display.
    if !window.isVisible { DisplayAdapter.keepOnRealScreen(window) }
    NSApp.activate(ignoringOtherApps: true)
    window.makeKeyAndOrderFront(nil)
  }

  /// Shows the current settings again while the window is open. Called after
  /// every change of the settings or of the zoom state.
  func refresh() {
    if window.isVisible { render() }
  }

  private func render() {
    hosting.rootView = SettingsView(model: model(), actions: actions())
  }

  /// Why the last change of the login item did not work, as macOS told it.
  private var launchAtLoginError: String?

  private func model() -> SettingsModel {
    let (settings, snapshot) = state()
    // Apps with a remembered zoom or a choice about the key, by name. An
    // entry that only remembers that a hint was shown says nothing here: its
    // row would read "100%, Automatic".
    // Once no window is owed its place, no Remove is waiting to be tried again.
    if !snapshot.hasUnresolvedWindows { removalOwed = [:] }
    let rows = SettingsDecision.rows(settings: settings, snapshot: snapshot, removalOwed: removalOwed).map { row in
      SettingsAppRow(bundleID: row.bundleID, name: row.name, icon: Self.icon(forBundleID: row.bundleID), percent: row.percent, keyOwner: row.keyOwner)
    }
    // Read once: the two values below must describe the same moment. A
    // login item that waits for approval is registered, so the switch is on
    // (with the hint), and switching it off takes the registration back.
    let loginItem = SMAppService.mainApp.status
    return SettingsModel(
      launchAtLogin: loginItem == .enabled || loginItem == .requiresApproval, launchAtLoginAvailable: AppLocation.bundlePath != nil,
      launchAtLoginNeedsApproval: loginItem == .requiresApproval, launchAtLoginError: launchAtLoginError, showHUD: settings.showHUD,
      showHint: settings.showSelfZoomHint,
      keepPointerSpeed: settings.pointerSpeedCompensation, apps: rows, version: MultiScaleVersion.current)
  }

  private func actions() -> SettingsActions {
    var actions = SettingsActions()
    actions.setLaunchAtLogin = { [weak self] enabled in
      // Only an installed app can be a login item; a development build cannot.
      // A change that fails is told beside the switch, not only in the log:
      // the switch going back to the true state without a word read as
      // "the switch does nothing" (the login-item finding of #30).
      self?.launchAtLoginError = nil
      do {
        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
      } catch {
        Log.error("launch at login could not be changed: \(error.localizedDescription)")
        self?.launchAtLoginError = error.localizedDescription
      }
      self?.refresh()
    }
    actions.setShowHUD = { [weak self] value in self?.edit { $0.showHUD = value } }
    actions.setShowHint = { [weak self] value in self?.edit { $0.showSelfZoomHint = value } }
    actions.setKeepPointerSpeed = { [weak self] value in self?.edit { $0.pointerSpeedCompensation = value } }
    actions.setKeyOwner = { [weak self] bundleID, owner in
      // The name of a row that is shown only because its Remove is owed is
      // not in the settings any more.
      let owed = self?.removalOwed[bundleID]
      self?.edit { settings in
        let name = settings.apps[bundleID]?.name ?? owed ?? bundleID
        settings.update(bundleID, name: name) { $0.keyOwner = owner }
      }
    }
    actions.removeApp = { [weak self] bundleID in
      // A running app goes back to 100% first, and its entry goes only when
      // that worked. With a window still away the row has to stay: it is
      // where the user sees the app and can try again.
      // The name as the row shows it now: after a reset that failed, the
      // settings may not have it any more.
      let name = self?.state().0.apps[bundleID]?.name ?? self?.removalOwed[bundleID] ?? bundleID
      self?.onRemove(bundleID) { back in
        guard back else {
          self?.removalOwed[bundleID] = name
          self?.refresh()
          return
        }
        self?.removalOwed[bundleID] = nil
        self?.edit { $0.apps[bundleID] = nil }
      }
    }
    actions.showDemo = { [weak self] in self?.onShowDemo() }
    actions.openRepository = {
      if let url = Self.repositoryURL { NSWorkspace.shared.open(url) }
    }
    actions.reportProblem = { [weak self] in
      // The issue template asks for the doctor report. It goes to the
      // clipboard for the user to paste: nothing is sent on their behalf.
      self?.doctorReport { report in
        if !report.isEmpty {
          NSPasteboard.general.clearContents()
          NSPasteboard.general.setString(report, forType: .string)
        }
        if let url = Self.newIssueURL { NSWorkspace.shared.open(url) }
      }
    }
    return actions
  }

  private static func icon(forBundleID bundleID: String) -> NSImage? {
    NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID).map { NSWorkspace.shared.icon(forFile: $0.path) }
  }
}
