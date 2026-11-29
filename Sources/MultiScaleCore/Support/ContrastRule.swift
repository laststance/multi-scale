import Foundation

/// Whether a label on a filled control is white or dark.
///
/// The tool's own primary button is filled with the user's accent colour.
/// White is what macOS itself puts on such a button, so the label is white
/// wherever white can be read: where its contrast with the fill is at least
/// 3 to 1, which WCAG 2 asks of the parts of a control and of large text.
/// That holds on Blue (4.0), Purple, Pink, Red and Graphite (3.3). On Orange
/// and Green white has 2.2 to 1 and on Yellow 1.5, although macOS keeps
/// white on two of them: there the label is dark, at 9 to 1 or more.
///
/// The stronger of the two colours is not simply taken. Black on the
/// system's Blue measures 5.2 to 1 against white's 4.0, and a black label on
/// a blue button is unlike every other button on the Mac.
public enum ContrastRule {
  /// The lowest contrast with the fill at which the label stays white.
  public static let whiteLabelMinimumContrast = 3.0

  /// The contrast between two relative luminances, from 1 to 21, as WCAG 2
  /// defines it.
  public static func contrast(_ first: Double, _ second: Double) -> Double {
    (max(first, second) + 0.05) / (min(first, second) + 0.05)
  }

  /// The relative luminance of an sRGB colour, from 0 (black) to 1 (white),
  /// as WCAG 2 defines it.
  ///
  /// - Parameters:
  ///   - red: The red component, 0 to 1.
  ///   - green: The green component, 0 to 1.
  ///   - blue: The blue component, 0 to 1.
  public static func luminance(red: Double, green: Double, blue: Double) -> Double {
    func linear(_ component: Double) -> Double {
      let value = min(max(component, 0), 1)
      return value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
    }
    return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
  }

  /// Whether a dark label must replace the white one on a fill of this colour.
  ///
  /// ```swift
  /// ContrastRule.prefersDarkLabel(red: 1, green: 0.8, blue: 0)    // true: Yellow
  /// ContrastRule.prefersDarkLabel(red: 0, green: 0.478, blue: 1)  // false: Blue
  /// ```
  public static func prefersDarkLabel(red: Double, green: Double, blue: Double) -> Bool {
    contrast(1, luminance(red: red, green: green, blue: blue)) < whiteLabelMinimumContrast
  }
}
