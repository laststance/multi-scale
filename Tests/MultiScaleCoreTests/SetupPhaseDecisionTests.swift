import Testing
@testable import MultiScaleCore

// Which phase the setup window is in, as unit tests (issue #33): "Press ⌘ +"
// must never be on screen while the key cannot reach the tool.
@Suite("The setup window's phase")
struct SetupPhaseDecisionTests {
  @Test("Both permissions granted and the tap running is the demo")
  func bothPermissionsGrantedAndTheTapRunningIsTheDemo() {
    // Arrange + Act + Assert
    #expect(SetupPhaseDecision.make(accessibilityGranted: true, screenRecordingGranted: true, tapRunning: true) == .demo)
  }

  @Test("Both permissions granted with the tap off is the tap-off line, never the demo")
  func bothPermissionsGrantedWithTheTapOffIsTheTapOffLine() {
    // Arrange + Act + Assert: MS1003 — macOS grants both and hands no keys.
    #expect(SetupPhaseDecision.make(accessibilityGranted: true, screenRecordingGranted: true, tapRunning: false) == .tapOff)
  }

  @Test("A missing permission is the rows, whatever the tap")
  func aMissingPermissionIsTheRowsWhateverTheTap() {
    // Arrange + Act + Assert
    #expect(SetupPhaseDecision.make(accessibilityGranted: false, screenRecordingGranted: true, tapRunning: true) == .permissions)
    #expect(SetupPhaseDecision.make(accessibilityGranted: true, screenRecordingGranted: false, tapRunning: false) == .permissions)
  }
}

/// The demo's outcome at a permission's return (`DemoOutcome`). Regression
/// cover for the finding of #30 that a failure's explanation was lost when
/// Accessibility went away in that moment: the rows answered the permission,
/// and their leaving began the demo again at "Press ⌘ +".
@Suite("The demo outcome at the permission's return")
struct DemoOutcomeTests {
  @Test("A failure's explanation survives the permission's loss")
  func failureSurvives() {
    // Arrange: the demo failed, then the rows replaced it
    let interrupted = DemoState.failed(code: "MS3001")
    // Act: the permission is back
    let shown = DemoOutcome.atReturn(restoreOwed: false, interrupted: interrupted)
    // Assert
    #expect(shown == .failed(code: "MS3001"))
  }

  @Test("A window that owes its place shows not-put-back, whatever came before")
  func restoreOwedWins() {
    // Arrange
    let interrupted = DemoState.failed(code: "MS3001")
    // Act
    let shown = DemoOutcome.atReturn(restoreOwed: true, interrupted: interrupted)
    // Assert
    #expect(shown == .notPutBack)
  }

  @Test("Nothing interrupted means the demo begins")
  func nothingInterrupted() {
    // Arrange & Act
    let shown = DemoOutcome.atReturn(restoreOwed: false, interrupted: nil)
    // Assert
    #expect(shown == .before)
  }
}
