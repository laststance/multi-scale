import Foundation

/// The interface's language lookup.
///
/// `.xcstrings` is the catalog; these helpers make the lookup explicit so the
/// gallery and tests can force a language with `MULTI_SCALE_LANGUAGE` instead
/// of depending on the account running the process.
enum L10n {
  /// Whether the interface answers in Japanese. English remains the default
  /// and the fallback for every string missing from the catalog.
  static var usesJapanese: Bool {
    if let forced = ProcessInfo.processInfo.environment["MULTI_SCALE_LANGUAGE"]?.lowercased() { return forced.hasPrefix("ja") }
    return Locale.preferredLanguages.first?.lowercased().hasPrefix("ja") == true
  }

  /// The compiled Japanese part of the string catalog.
  private static let japaneseBundle: Bundle? = {
    guard let path = Bundle.module.path(forResource: "ja", ofType: "lproj") else { return nil }
    return Bundle(path: path)
  }()

  /// The English sentence, or its Japanese translation when Japanese is wanted.
  static func text(_ english: String) -> String {
    guard usesJapanese, let japaneseBundle else { return english }
    return japaneseBundle.localizedString(forKey: english, value: nil, table: "Localizable")
  }

  /// The sentence with named placeholders replaced after translation.
  ///
  /// Named tokens, not printf positions, because Japanese orders sentence
  /// parts differently and because percent signs are ordinary text here.
  static func format(_ english: String, _ substitutions: [String: Any]) -> String {
    var result = text(english)
    for (name, value) in substitutions {
      result = result.replacingOccurrences(of: "{\(name)}", with: String(describing: value))
    }
    return result
  }
}
