import Testing

@testable import MultiScaleCore

@Suite("Pointer speed compensation")
struct PointerSpeedCompensationTests {
  @Test("With the setting on, the pointer in a zoomed window is still not warped while it moves: that froze it on real hardware")
  func theSettingIsNotAppliedByDefault() {
    // Arrange
    let environment = ["PATH": "/usr/bin"]

    // Act
    let applied = PointerSpeedCompensation.applied(setting: true, environment: environment)

    // Assert
    #expect(applied == false)
    #expect(PointerSpeedCompensation.isAvailable(environment: environment) == false)
  }

  @Test("The experimental switch applies the setting, so the defect can be traced on real hardware")
  func theExperimentalSwitchAppliesTheSetting() {
    // Arrange
    let environment = ["MULTI_SCALE_EXPERIMENTAL_KEEP_POINTER_SPEED": "1"]

    // Act
    let applied = PointerSpeedCompensation.applied(setting: true, environment: environment)

    // Assert
    #expect(applied == true)
    #expect(PointerSpeedCompensation.isAvailable(environment: environment) == true)
  }

  @Test("The experimental switch does not turn the setting on for a user who turned it off")
  func theExperimentalSwitchRespectsTheSetting() {
    // Arrange
    let environment = ["MULTI_SCALE_EXPERIMENTAL_KEEP_POINTER_SPEED": "1"]

    // Act
    let applied = PointerSpeedCompensation.applied(setting: false, environment: environment)

    // Assert
    #expect(applied == false)
  }
}
