import Foundation
import Testing

@testable import MultiScaleCore

// Which apps the Settings window lists, as unit tests (issue #21).
@Suite("The Settings window's rows")
struct SettingsDecisionTests {
  @Test("An entry that only remembers a hint says nothing here")
  func anEntryThatOnlyRemembersAHintSaysNothing() {
    // Arrange: Safari at the base step with the automatic owner — "100%, Automatic".
    var settings = Settings()
    settings.apps["com.apple.Safari"] = AppSettings(name: "Safari", takeoverNoticeShown: true)

    // Act
    let rows = SettingsDecision.rows(settings: settings, snapshot: ZoomSnapshot(), removalOwed: [:])

    // Assert
    #expect(rows.isEmpty)
  }

  @Test("A remembered zoom or a key choice is listed, by name")
  func aRememberedZoomOrKeyChoiceIsListed() {
    // Arrange
    var settings = Settings()
    settings.apps["com.apple.Safari"] = AppSettings(name: "Safari", step: 150)
    settings.apps["com.apple.Notes"] = AppSettings(name: "Notes", keyOwner: .app)

    // Act
    let rows = SettingsDecision.rows(settings: settings, snapshot: ZoomSnapshot(), removalOwed: [:])

    // Assert: sorted by name — Notes before Safari.
    #expect(rows.map(\.name) == ["Notes", "Safari"])
    #expect(rows.first { $0.bundleID == "com.apple.Safari" }?.percent == 150)
  }

  @Test("An app whose Remove left a window away keeps its row even with no settings entry")
  func anAppWhoseRemoveLeftAWindowAwayKeepsItsRow() {
    // Arrange: the settings forgot Safari entirely, but its Remove is owed.
    let rows = SettingsDecision.rows(settings: Settings(), snapshot: ZoomSnapshot(), removalOwed: ["com.apple.Safari": "Safari"])

    // Assert
    #expect(rows.map(\.bundleID) == ["com.apple.Safari"])
  }

  @Test("A running zoomed app shows its applied percentage, not the remembered step")
  func aRunningZoomedAppShowsItsAppliedPercentage() {
    // Arrange: remembered at 150, fitted at 148 right now.
    var settings = Settings()
    settings.apps["com.apple.Safari"] = AppSettings(name: "Safari", step: 150)
    let safari = AppIdentity(pid: 100, bundleID: "com.apple.Safari", name: "Safari")
    let snapshot = ZoomSnapshot(apps: [AppZoomSnapshot(app: safari, requestedStep: 150, appliedPercent: 148)])

    // Act
    let rows = SettingsDecision.rows(settings: settings, snapshot: snapshot, removalOwed: [:])

    // Assert
    #expect(rows.first?.percent == 148)
  }
}
