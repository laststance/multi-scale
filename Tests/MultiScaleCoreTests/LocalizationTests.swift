import Darwin
import Testing

@testable import MultiScaleCore

@Suite("Japanese interface strings", .serialized)
struct LocalizationTests {
  @Test("Japanese uses a whole-sentence form instead of English word order")
  func japaneseWholeSentenceForm() {
    // Arrange
    setenv("MULTI_SCALE_LANGUAGE", "ja", 1)
    defer { unsetenv("MULTI_SCALE_LANGUAGE") }

    // Act
    let text = Strings.Notices.partialRestore(restored: 1, total: 2, app: "Notes", title: "Main")

    // Assert
    #expect(text == "2 個中 1 個のウインドウを元に戻しました。Notes: 'Main' が見つかりませんでした。")
  }

  @Test("Japanese shortcut ownership keeps the app's ownership meaning")
  func japaneseShortcutOwnership() {
    // Arrange
    setenv("MULTI_SCALE_LANGUAGE", "ja", 1)
    defer { unsetenv("MULTI_SCALE_LANGUAGE") }

    // Act
    let text = Strings.Popover.appKeepsKey("Safari")

    // Assert
    #expect(text == "Safari では引き続き ⌘ + を使います。⌃ ⌘ + でズームできます。")
  }

  @Test("Japanese failure titles can appear inside restore notices")
  func japaneseFailureTitleInNoticeDetail() {
    // Arrange
    setenv("MULTI_SCALE_LANGUAGE", "ja", 1)
    defer { unsetenv("MULTI_SCALE_LANGUAGE") }

    // Act
    let text = Strings.Notices.restoreFailedDetail(.accessibilityNotGranted)

    // Assert
    #expect(text.contains("アクセシビリティが許可されていません（MS1001）"))
  }

  @Test("English stays the fallback when Japanese is not wanted")
  func englishFallback() {
    // Arrange
    setenv("MULTI_SCALE_LANGUAGE", "en", 1)
    defer { unsetenv("MULTI_SCALE_LANGUAGE") }

    // Act
    let text = Strings.Popover.appKeepsKey("Safari")

    // Assert
    #expect(text == "Safari keeps ⌘ +. ⌃ ⌘ + zooms it.")
  }
}
