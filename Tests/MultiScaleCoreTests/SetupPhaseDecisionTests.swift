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
