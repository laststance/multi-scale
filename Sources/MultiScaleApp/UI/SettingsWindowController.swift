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
  /// Called when an app is removed from the list, with its bundle id, so its zoom is reset too.
  var onRemove: (String) -> Void = { _ in }
  /// Produces the `doctor` report as text and hands it over on the main
  /// thread. The report asks the engine, so it is never made on the main thread.
  var doctorReport: (@escaping (String) -> Void) -> Void = { $0("") }

  /// Where the project lives.
  static let repositoryURL = URL(string: "https://github.com/laststance/multi-scale")
  static let newIssueURL = URL(string: "https://github.com/laststance/multi-scale/issues/new?template=bug_report.md")

  private let window: NSWindow
  private let hosting: NSHostingView<SettingsView>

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

  private func model() -> SettingsModel {
    let (settings, snapshot) = state()
    // Apps with a remembered zoom or a choice about the key, by name. An
    // entry that only remembers that a hint was shown says nothing here: its
    // row would read "100%, Automatic".
    let rows = settings.apps.compactMap { bundleID, app -> SettingsAppRow? in
      let running = snapshot.apps.first { $0.app.bundleID == bundleID }
      guard app.step > ZoomSteps.base || app.keyOwner != .automatic || running != nil else { return nil }
      return SettingsAppRow(
        bundleID: bundleID, name: app.name, icon: Self.icon(forBundleID: bundleID), percent: running?.appliedPercent ?? app.step,
        keyOwner: app.keyOwner)
    }.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    return SettingsModel(
      launchAtLogin: SMAppService.mainApp.status == .enabled, launchAtLoginAvailable: AppLocation.bundlePath != nil,
      launchAtLoginNeedsApproval: SMAppService.mainApp.status == .requiresApproval, showHUD: settings.showHUD,
      showHint: settings.showSelfZoomHint,
      keepPointerSpeed: settings.pointerSpeedCompensation, apps: rows, version: MultiScaleVersion.current)
  }

  private func actions() -> SettingsActions {
    var actions = SettingsActions()
    actions.setLaunchAtLogin = { [weak self] enabled in
      // Only an installed app can be a login item; a development build cannot.
      do {
        if enabled { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
      } catch {
        Log.error("launch at login could not be changed: \(error.localizedDescription)")
      }
      self?.refresh()
    }
    actions.setShowHUD = { [weak self] value in self?.edit { $0.showHUD = value } }
    actions.setShowHint = { [weak self] value in self?.edit { $0.showSelfZoomHint = value } }
    actions.setKeepPointerSpeed = { [weak self] value in self?.edit { $0.pointerSpeedCompensation = value } }
    actions.setKeyOwner = { [weak self] bundleID, owner in
      self?.edit { settings in
        let name = settings.apps[bundleID]?.name ?? bundleID
        settings.update(bundleID, name: name) { $0.keyOwner = owner }
      }
    }
    actions.removeApp = { [weak self] bundleID in
      self?.onRemove(bundleID)
      self?.edit { $0.apps[bundleID] = nil }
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
