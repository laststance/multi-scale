import AppKit
import MultiScaleCore

/// Starts the menu bar agent.
enum AgentMain {
  /// Kept alive for the life of the process.
  nonisolated(unsafe) private static var runtime: AgentRuntime?
  nonisolated(unsafe) private static var signalSources: [DispatchSourceSignal] = []
  nonisolated(unsafe) private static var interface: Interface?

  /// Runs the agent until it quits.
  ///
  /// - Parameters:
  ///   - foreground: Run in this process even when started from a terminal.
  ///   - verbose: Print the log to stderr as well.
  static func run(foreground: Bool, verbose: Bool) -> Never {
    Log.verbose = verbose
    relaunchThroughLaunchServicesIfNeeded(foreground: foreground)

    let application = NSApplication.shared
    application.setActivationPolicy(.accessory)

    let runtime = AgentRuntime()
    self.runtime = runtime
    // The interface owns the presenter and the event tap; the engine gets
    // them through the runtime before it starts.
    let interface = Interface(runtime: runtime)
    self.interface = interface

    guard runtime.start() else {
      print("multi-scale is already running")
      exit(0)
    }
    interface.start()

    // A termination signal restores every window before the process ends.
    for number in [SIGTERM, SIGINT, SIGHUP] {
      signal(number, SIG_IGN)
      let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
      source.setEventHandler { runtime.quit() }
      source.resume()
      signalSources.append(source)
    }

    application.run()
    exit(0)
  }

  /// An installed app that is started from a terminal is started again
  /// through Launch Services, so that it runs under its own permission
  /// grants and not under the terminal's. A development build runs in place.
  private static func relaunchThroughLaunchServicesIfNeeded(foreground: Bool) {
    let bundlePath = Bundle.main.bundlePath
    // A parent other than launchd means a shell or a script started us.
    guard !foreground, bundlePath.hasSuffix(".app"), getppid() != 1 else { return }
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    process.arguments = ["-a", bundlePath]
    try? process.run()
    process.waitUntilExit()
    exit(process.terminationStatus)
  }
}
