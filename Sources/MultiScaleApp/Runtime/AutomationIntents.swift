import AppIntents
import MultiScaleCore

/// Shared execution for the Shortcuts actions.
///
/// Shortcuts runs inside the app process on macOS, so the action submits to
/// the same engine queue as a key press or the CLI. There is no second control
/// channel and no permission granted to Shortcuts itself.
@available(macOS 13.0, *)
enum AutomationIntentRunner {
  static func run(_ target: AppTarget, _ action: ZoomAction) async throws {
    guard let runtime = AgentMain.automationRuntime else { throw AutomationIntentError.agentNotRunning }
    let result = await withCheckedContinuation { continuation in
      runtime.submit(target, action) { continuation.resume(returning: $0) }
    }
    if case .failure(let failure) = result { throw AutomationIntentError.zoomFailed(failure.what) }
  }
}

@available(macOS 13.0, *)
enum AutomationIntentError: LocalizedError {
  case agentNotRunning
  case zoomFailed(String)

  var errorDescription: String? {
    switch self {
    case .agentNotRunning: return "multi-scale is not running"
    case .zoomFailed(let detail): return detail
    }
  }
}

/// The preconfigured actions surfaced by Shortcuts and Siri.
///
/// The compiler extracts these static declarations into the application. The
/// actions still execute through ``AutomationIntentRunner``, so a Shortcuts
/// run is exactly the engine submission used by keys, URLs and the CLI.
@available(macOS 13.0, *)
struct MultiScaleShortcuts: AppShortcutsProvider {
  @AppShortcutsBuilder static var appShortcuts: [AppShortcut] {
    AppShortcut(
      intent: SetAppZoomIntent(), phrases: ["Set app zoom with \(.applicationName)"], shortTitle: "Set App Zoom", systemImageName: "plus.magnifyingglass"
    )
    AppShortcut(
      intent: ZoomAppInIntent(), phrases: ["Zoom app in with \(.applicationName)"], shortTitle: "Zoom App In", systemImageName: "plus.magnifyingglass"
    )
    AppShortcut(
      intent: ZoomAppOutIntent(), phrases: ["Zoom app out with \(.applicationName)"], shortTitle: "Zoom App Out", systemImageName: "minus.magnifyingglass"
    )
    AppShortcut(
      intent: ResetAppZoomIntent(), phrases: ["Reset app zoom with \(.applicationName)"], shortTitle: "Reset App Zoom",
      systemImageName: "arrow.counterclockwise"
    )
  }
}

@available(macOS 13.0, *)
struct SetAppZoomIntent: AppIntent {
  static var title: LocalizedStringResource = "Set App Zoom"
  static var description = IntentDescription("Set one app's multi-scale zoom percentage.")

  @Parameter(title: "App", description: "An app name, bundle id, pid:<number>, or frontmost.")
  var app: String?

  @Parameter(title: "Percent", description: "One of multi-scale's zoom steps, such as 125 or 150.")
  var percent: Int

  init() {}

  init(app: String?, percent: Int) {
    self.app = app
    self.percent = percent
  }

  func perform() async throws -> some IntentResult {
    guard case .success(let action) = ControlParsing.action(String(percent)) else {
      throw AutomationIntentError.zoomFailed(Strings.Failures.notAStep(String(percent)))
    }
    try await AutomationIntentRunner.run(ControlParsing.target(app ?? "frontmost"), action)
    return .result()
  }
}

@available(macOS 13.0, *)
struct ZoomAppInIntent: AppIntent {
  static var title: LocalizedStringResource = "Zoom App In"
  static var description = IntentDescription("Zoom one app one step in with multi-scale.")

  @Parameter(title: "App", description: "An app name, bundle id, pid:<number>, or frontmost.")
  var app: String?

  init() {}

  func perform() async throws -> some IntentResult {
    try await AutomationIntentRunner.run(ControlParsing.target(app ?? "frontmost"), .zoomIn)
    return .result()
  }
}

@available(macOS 13.0, *)
struct ZoomAppOutIntent: AppIntent {
  static var title: LocalizedStringResource = "Zoom App Out"
  static var description = IntentDescription("Zoom one app one step out with multi-scale.")

  @Parameter(title: "App", description: "An app name, bundle id, pid:<number>, or frontmost.")
  var app: String?

  init() {}

  func perform() async throws -> some IntentResult {
    try await AutomationIntentRunner.run(ControlParsing.target(app ?? "frontmost"), .zoomOut)
    return .result()
  }
}

@available(macOS 13.0, *)
struct ResetAppZoomIntent: AppIntent {
  static var title: LocalizedStringResource = "Reset App Zoom"
  static var description = IntentDescription("Return one app to 100% with multi-scale.")

  @Parameter(title: "App", description: "An app name, bundle id, pid:<number>, or frontmost.")
  var app: String?

  init() {}

  func perform() async throws -> some IntentResult {
    try await AutomationIntentRunner.run(ControlParsing.target(app ?? "frontmost"), .reset)
    return .result()
  }
}
