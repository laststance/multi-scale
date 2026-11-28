import Foundation

/// Keeps personal paths out of text that people paste into public issues.
///
/// `status`, `doctor` and every error print the home folder as `~`
/// (decision R8). Window titles and keys are never printed at all, so there is
/// nothing else to redact.
public enum Redaction {
  /// The home folder to hide. A variable so that tests can set it.
  nonisolated(unsafe) public static var homeDirectory: String = NSHomeDirectory()

  /// Replaces the home folder with `~`.
  ///
  /// - Parameter text: Any text that may contain an absolute path.
  /// - Returns: The text with every occurrence of the home folder shortened.
  public static func homeAsTilde(_ text: String) -> String {
    let home = homeDirectory
    // A home of "/" or "" would rewrite every path, so it is left alone.
    guard home.count > 1 else { return text }
    return text.replacingOccurrences(of: home, with: "~")
  }
}
