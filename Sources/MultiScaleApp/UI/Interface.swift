import AppKit
import MultiScaleCore

/// Everything of the agent that touches the screen or the input: the
/// presenter, the event tap, the observers and the menu bar item.
///
/// It is created before the engine starts, because the engine needs the
/// presenter and the pointer bridge as ports.
final class Interface {
  private let runtime: AgentRuntime
  private let observer: SystemObserver

  init(runtime: AgentRuntime) {
    self.runtime = runtime
    observer = SystemObserver(runtime: runtime)
    runtime.onSnapshot = { [weak self] snapshot in self?.observer.update(snapshot) }
  }

  /// Starts the parts that need the main run loop. Called once, after the
  /// engine has started.
  func start() {
    observer.start()
  }
}

/// The gallery: draws every surface to PNG files. Developer command.
enum Gallery {
  static func run(directory: String) -> Never {
    FileHandle.standardError.write(Data("multi-scale: the gallery is not built yet\n".utf8))
    exit(1)
  }
}
