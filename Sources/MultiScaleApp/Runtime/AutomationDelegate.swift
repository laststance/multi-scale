import AppKit
import MultiScaleCore

/// Receives `multi-scale:` automation URLs from Launch Services.
///
/// Launch Services can deliver a URL while the agent is already running or as
/// the reason the app was launched. The delegate is installed before the run
/// loop starts, so both paths reach the same runtime command path.
final class AutomationDelegate: NSObject, NSApplicationDelegate {
  private let runtime: AgentRuntime

  init(runtime: AgentRuntime) {
    self.runtime = runtime
  }

  func application(_ application: NSApplication, open urls: [URL]) {
    for url in urls {
      switch AutomationURL.parse(url) {
      case .success(let command):
        Log.info("automation URL: \(url.host ?? "unknown")")
        runtime.submit(command.target, command.action)
      case .failure(let failure):
        Log.info("refused automation URL: \(failure.code.rawValue) \(failure.what)")
      }
    }
  }
}
