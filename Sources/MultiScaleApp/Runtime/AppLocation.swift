import Foundation
import MultiScaleCore

/// Where this program is on disk, with symbolic links resolved.
///
/// The command `multi-scale` on the PATH is a link into the installed app.
/// Started through that link, the program must still know that it lives in
/// an app bundle: only then does it restart itself through Launch Services
/// and run under the app's own permission grants, not the terminal's.
enum AppLocation {
  /// The executable itself, not a link to it.
  static let executableURL = URL(fileURLWithPath: Bundle.main.executablePath ?? CommandLine.arguments[0]).resolvingSymlinksInPath()

  /// The app bundle the executable lives in, or `nil` for a development build.
  static let bundlePath: String? = {
    // An app keeps its executable in <name>.app/Contents/MacOS.
    let bundle = executableURL.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    return bundle.pathExtension == "app" ? bundle.path : nil
  }()

  /// The arguments that make `/usr/bin/open` hand this process's state
  /// folder to the app it starts; empty when the default folder is in use.
  ///
  /// Launch Services gives an app a clean environment, so `MULTI_SCALE_HOME`
  /// does not arrive by itself. Without this, an app started for a restore
  /// would read another folder's journal than the one that asked for it.
  ///
  /// The folder is named by its absolute path: an app that Launch Services
  /// starts has another working directory, and would read a relative name
  /// as another folder (see ``PathLayout/forOverride(_:workingDirectory:)``).
  static var stateFolderForOpen: [String] {
    guard let folder = ProcessInfo.processInfo.environment["MULTI_SCALE_HOME"], !folder.isEmpty else { return [] }
    return ["--env", "MULTI_SCALE_HOME=\(PathLayout.forOverride(folder).stateDirectory.path)"]
  }
}
