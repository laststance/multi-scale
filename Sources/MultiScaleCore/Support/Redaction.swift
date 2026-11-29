import Foundation

/// Keeps personal paths out of text that people paste into public issues.
///
/// `status`, `doctor` and every error print the home folder as `~`
/// (decision R8). Window titles and keys are never printed at all, so there is
/// nothing else to redact.
public enum Redaction {
  /// The home folder to hide. A test names its own home through the
  /// variants that take one: tests run side by side, and a setting they
  /// changed here would be read by all of them.
  public static let homeDirectory: String = NSHomeDirectory()

  /// Replaces the home folder with `~`.
  ///
  /// - Parameter text: Any text that may contain an absolute path.
  /// - Returns: The text with every occurrence of the home folder shortened.
  public static func homeAsTilde(_ text: String) -> String {
    shorten(text, home: homeDirectory)
  }

  /// A path as a report may show it: inside the home folder with `~`, and
  /// outside it by its last part only.
  ///
  /// `doctor` prints where the state folder and the log are, and its output
  /// is what people paste into an issue. The home folder is shortened
  /// everywhere. A folder outside it (a state folder on another volume, a
  /// checkout under a client's name) would be printed whole, with whatever
  /// its path says. Its last part is enough to tell which folder is meant.
  ///
  /// ```swift
  /// Redaction.pathForReport("/Users/me/Library/Logs/multi-scale/agent.log")  // "~/Library/Logs/multi-scale/agent.log"
  /// Redaction.pathForReport("/Volumes/Work/Client/state")                    // "state (in a folder outside the home folder)"
  /// ```
  public static func pathForReport(_ path: String) -> String {
    pathForReport(path, home: homeDirectory)
  }

  /// The rule of ``pathForReport(_:)`` for a given home folder.
  static func pathForReport(_ path: String, home: String) -> String {
    // Not a path from the root: text, which is shortened like any other.
    guard path.hasPrefix("/") else { return shorten(path, home: home) }
    // Where the path really leads decides, not how it was written: one that
    // starts in the home folder and leaves it through ".." is outside.
    let path = URL(fileURLWithPath: path).standardizedFileURL.path
    // Inside the home folder means: the folder itself, or what follows it
    // after a "/". "/Users/bob+Client" is another folder than "/Users/bob",
    // and what it is called is nobody's business.
    if home.count > 1 {
      if path == home { return "~" }
      if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
    }
    let last = URL(fileURLWithPath: path).lastPathComponent
    return "\(last) (in a folder outside the home folder)"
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
      // What may follow the folder's name in a sentence or in JSON. Anything
      // else can be part of another folder's name ("/Users/bob+Client").
      let endsTheFolder = after.map { "/ \n\t\"')]}>:,;".contains($0) } ?? true
      result += rest[..<range.lowerBound]
      result += startsAPath && endsTheFolder ? "~" : home
      rest = rest[range.upperBound...]
    }
    return result + rest
  }
}
