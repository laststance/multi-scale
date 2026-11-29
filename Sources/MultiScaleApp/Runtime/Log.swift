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
    let text = shown(message)
    logger.info("\(text, privacy: .public)")
    write("info", text)
  }

  static func error(_ message: String) {
    let text = shown(message)
    logger.error("\(text, privacy: .public)")
    write("error", text)
  }

  /// A message as every place gets it: with the home folder written as `~`.
  ///
  /// The folder's path holds the account name. The unified log marks these
  /// lines public, so they are readable there and travel in a sysdiagnose:
  /// it gets the same text as the file, not the unshortened one.
  private static func shown(_ message: String) -> String {
    Redaction.homeAsTilde(message)
  }

  private static func write(_ level: String, _ message: String) {
    let line = "\(timestamp()) \(level) [\(getpid())] \(message)\n"
    if verbose { FileHandle.standardError.write(Data(line.utf8)) }
    // The agent and restore-only mode share this file; see ``LogFile``.
    queue.async { LogFile.append(line, to: fileURL) }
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
