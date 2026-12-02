import Foundation
import Testing

@testable import MultiScaleCore

/// The registration retry of window notifications, as a pure decision
/// (`RegistrationPlan`). A notification an app did not answer is asked
/// again — never sooner than the pause, never after the app said it will
/// never send it, and never for an observer that is gone. Regression cover
/// for the finding of #30 that a partly-registered observer kept its shape
/// for as long as its app stayed zoomed.
@Suite("The notification registration retry")
struct RegistrationPlanTests {
  @Test("A notification the app did not answer is asked for again after the pause")
  func unansweredIsRetried() {
    // Arrange
    var plan = RegistrationPlan(pause: 10)
    // Act
    plan.record("AXWindowMoved", outcome: .unanswered, at: 100)
    // Assert
    #expect(plan.missing == ["AXWindowMoved"])
    #expect(plan.mayRetry(at: 109.9) == false)
    #expect(plan.mayRetry(at: 110) == true)
  }

  @Test("What the app will never send is not asked again")
  func unsupportedIsNotRetried() {
    // Arrange
    var plan = RegistrationPlan(pause: 10)
    plan.record("AXWindowMoved", outcome: .unanswered, at: 100)
    // Act: the retry learns the app does not support it
    plan.record("AXWindowMoved", outcome: .unsupported, at: 110)
    // Assert
    #expect(plan.missing.isEmpty)
    #expect(plan.mayRetry(at: 1000) == false)
  }

  @Test("What is taken on the retry leaves the missing list")
  func takenLeavesTheList() {
    // Arrange
    var plan = RegistrationPlan(pause: 10)
    plan.record("AXWindowMoved", outcome: .unanswered, at: 100)
    plan.record("AXWindowResized", outcome: .unanswered, at: 100)
    // Act: one of the two is answered on the retry
    plan.record("AXWindowMoved", outcome: .taken, at: 110)
    // Assert: only the other is still owed, and the pause runs again
    #expect(plan.missing == ["AXWindowResized"])
    #expect(plan.mayRetry(at: 119.9) == false)
    #expect(plan.mayRetry(at: 120) == true)
  }

  @Test("Nothing missing means no retry, however much time passes")
  func nothingMissingNoRetry() {
    // Arrange
    let plan = RegistrationPlan(pause: 10)
    // Act & Assert
    #expect(plan.mayRetry(at: 1000) == false)
  }

  @Test("A forgotten plan asks for nothing: the observer it was about is gone")
  func forgottenIsSilent() {
    // Arrange
    var plan = RegistrationPlan(pause: 10)
    plan.record("AXWindowMoved", outcome: .unanswered, at: 100)
    // Act
    plan.forget()
    // Assert
    #expect(plan.missing.isEmpty)
    #expect(plan.mayRetry(at: 1000) == false)
  }
}
