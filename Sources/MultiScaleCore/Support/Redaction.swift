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
    shorten(text, home: homeDirectory)
  }

  /// Replaces one home folder with `~`. The rule of ``homeAsTilde(_:)``,
  /// without the shared setting, so that a test can name its own home.
  static func shorten(_ text: String, home: String) -> String {
    // A home of "/" or "" would rewrite every path, so it is left alone.
    guard home.count > 1 else { return text }
    // Only the home folder itself and paths inside it: "/Users/bob" must not
    // turn "/Users/bobby" into "~by", nor "/private/Users/bob" into "/private~".
    var result = ""
    var rest = text[...]
    while let range = rest.range(of: home) {
      let before = rest[..<range.lowerBound].last
      let after = rest[range.upperBound...].first
      let startsAPath = before.map { !$0.isLetter && !$0.isNumber && $0 != "/" && $0 != "." && $0 != "_" && $0 != "-" } ?? true
      let endsTheFolder = after.map { $0 == "/" || !($0.isLetter || $0.isNumber || $0 == "." || $0 == "_" || $0 == "-") } ?? true
      result += rest[..<range.lowerBound]
      result += startsAPath && endsTheFolder ? "~" : home
      rest = rest[range.upperBound...]
    }
    return result + rest
  }
}
