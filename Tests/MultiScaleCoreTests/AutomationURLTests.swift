import Foundation
import Testing

@testable import MultiScaleCore

struct AutomationURLTests {
  @Test("A launcher URL zooms the named app to a percentage")
  func percentageURL() throws {
    // Arrange
    let url = try #require(URL(string: "multi-scale://zoom?app=Notes&percent=150"))

    // Act
    let parsed = AutomationURL.parse(url)

    // Assert
    guard case .success(let command) = parsed else {
      Issue.record("expected the URL to parse")
      return
    }
    #expect(command.target == .name("Notes"))
    #expect(command.action == .percent(150))
  }

  @Test("A launcher URL without an app zooms the frontmost app")
  func frontmostIsTheDefault() throws {
    // Arrange
    let url = try #require(URL(string: "multi-scale://zoom-out"))

    // Act
    let parsed = AutomationURL.parse(url)

    // Assert
    guard case .success(let command) = parsed else {
      Issue.record("expected the URL to parse")
      return
    }
    #expect(command.target == .frontmost)
    #expect(command.action == .zoomOut)
  }

  @Test("A launcher URL keeps one running copy addressable by pid")
  func pidTarget() throws {
    // Arrange
    let url = try #require(URL(string: "multi-scale://reset?app=pid%3A123"))

    // Act
    let parsed = AutomationURL.parse(url)

    // Assert
    guard case .success(let command) = parsed else {
      Issue.record("expected the URL to parse")
      return
    }
    #expect(command.target == .pid(123))
    #expect(command.action == .reset)
  }

  @Test("A launcher URL refuses a percentage that is no zoom step")
  func refusesANonStep() throws {
    // Arrange
    let url = try #require(URL(string: "multi-scale://zoom?app=Notes&percent=137"))

    // Act
    let parsed = AutomationURL.parse(url)

    // Assert
    guard case .failure(let failure) = parsed else {
      Issue.record("expected the URL to be refused")
      return
    }
    #expect(failure.code == .notAZoomStep)
  }

  @Test("A built launcher URL parses back to the same zoom")
  func builtURLRoundTrips() throws {
    // Arrange
    let url = try #require(AutomationURL.zoom(target: .bundleID("com.example.notes"), percent: 125))

    // Act
    let parsed = AutomationURL.parse(url)

    // Assert
    guard case .success(let command) = parsed else {
      Issue.record("expected the URL to parse")
      return
    }
    #expect(command.target == .bundleID("com.example.notes"))
    #expect(command.action == .percent(125))
  }
}
