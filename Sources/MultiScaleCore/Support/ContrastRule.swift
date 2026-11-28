import Foundation

/// Whether a label on a filled control is white or dark.
///
/// The tool's own primary button is filled with the user's accent colour.
/// White reads well on most accents, and it is what macOS itself uses. On a
/// light accent (Yellow) white cannot be read, so the label turns dark there
/// and nowhere else.
public enum ContrastRule {
  /// The luminance above which a white label gives way to a dark one. The
  /// system's Yellow is about 0.65; Orange and Green, on which macOS keeps
  /// white, are about 0.44.
  public static let darkLabelAbove = 0.5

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
  /// ContrastRule.prefersDarkLabel(red: 1, green: 0.8, blue: 0)  // true: Yellow
  /// ```
  public static func prefersDarkLabel(red: Double, green: Double, blue: Double) -> Bool {
    luminance(red: red, green: green, blue: blue) > darkLabelAbove
  }
}
