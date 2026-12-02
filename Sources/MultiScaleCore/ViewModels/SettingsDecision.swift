import Foundation

// Which apps the Settings window lists, as a pure function (issue #21):
// an app with a remembered zoom or a key choice, a zoomed app, and an app
// whose Remove left a window away — there Remove is tried again.

/// One decided row of the Settings window's app list.
public struct SettingsRowDecision: Equatable, Sendable {
  public var bundleID: String
  public var name: String
  public var percent: Int
  public var keyOwner: KeyOwner
}

public enum SettingsDecision {
  /// Decides the rows of the Settings window's app list.
  ///
  /// - Parameters:
  ///   - settings: The persisted settings.
  ///   - snapshot: The zoom state right now.
  ///   - removalOwed: Apps whose Remove left a window away, by bundle id.
  ///     Once no window is owed its place, no Remove waits to be tried again:
  ///     the caller passes an empty dictionary then.
  /// - Returns: The rows, by name. An entry that only remembers that a hint
  ///   was shown says nothing here: its row would read "100%, Automatic".
  public static func rows(settings: Settings, snapshot: ZoomSnapshot, removalOwed: [String: String]) -> [SettingsRowDecision] {
    var rows = settings.apps.compactMap { bundleID, app -> SettingsRowDecision? in
      let running = snapshot.apps.first { $0.app.bundleID == bundleID }
      // An app whose Remove left a window away has neither a zoom nor a
      // choice any more, and still needs its row: Remove is tried again there.
      guard app.step > ZoomSteps.base || app.keyOwner != .automatic || running != nil || removalOwed[bundleID] != nil else { return nil }
      return SettingsRowDecision(
        bundleID: bundleID, name: app.name, percent: running?.appliedPercent ?? app.step, keyOwner: app.keyOwner)
    }
    // And the apps of that kind the settings no longer name at all.
    for (bundleID, name) in removalOwed where settings.apps[bundleID] == nil {
      rows.append(SettingsRowDecision(bundleID: bundleID, name: name, percent: ZoomSteps.base, keyOwner: .automatic))
    }
    rows.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    return rows
  }
}
