import Foundation
import MultiScaleCore
import os

/// The agent's log.
///
/// Lines carry bundle ids, sizes and codes. They never carry a window title
/// or anything about a key (decision R8). Each line goes to the unified log
/// and to a file in the log folder; `--verbose` also prints it.
enum Log {
  /// Whether lines are also printed to stderr.
  nonisolated(unsafe) static var verbose = false

  private static let logger = Logger(subsystem: MultiScaleVersion.bundleIdentifier, category: "agent")
  private static let queue = DispatchQueue(label: "io.laststance.multi-scale.log")

  /// The file the agent appends to.
  static var fileURL: URL { PathLayout.current.logDirectory.appendingPathComponent("agent.log") }

  static func info(_ message: String) {
    logger.info("\(message, privacy: .public)")
    write("info", message)
  }

  static func error(_ message: String) {
    logger.error("\(message, privacy: .public)")
    write("error", message)
  }

  private static func write(_ level: String, _ message: String) {
    let line = "\(timestamp()) \(level) [\(getpid())] \(Redaction.homeAsTilde(message))\n"
    if verbose { FileHandle.standardError.write(Data(line.utf8)) }
    queue.async {
      let url = fileURL
      try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      if let handle = try? FileHandle(forWritingTo: url) {
        handle.seekToEndOfFile()
        handle.write(Data(line.utf8))
        try? handle.close()
      } else {
        try? Data(line.utf8).write(to: url)
      }
    }
  }

  /// The time of a log line, to the millisecond: restores are timed from the log.
  private static func timestamp() -> String {
    let formatter = ISO8601DateFormatter()
    formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return formatter.string(from: Date())
  }

  /// Waits until every line queued so far is on disk. Called before exit.
  static func flush() {
    queue.sync {}
  }
}

/// Runs work on the main thread and waits for it.
///
/// The engine's queue uses this for the few AppKit calls that need the main
/// thread. The main thread never waits for the engine, so this cannot deadlock.
func onMain<T>(_ work: () -> T) -> T {
  Thread.isMainThread ? work() : DispatchQueue.main.sync(execute: work)
}
