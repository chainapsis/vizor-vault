import Foundation

/// Resolves the same way as Dart's AppLanguage.resolve; both run the same cases.
enum AppLanguage: String, CaseIterable {
  case english = "en", korean = "ko", simplifiedChinese = "zh-Hans"

  /// Traditional Chinese is passed over, never shown Simplified text.
  static func resolve(_ preferred: [String]) -> AppLanguage {
    for identifier in preferred {
      let parts = identifier.split(whereSeparator: { $0 == "-" || $0 == "_" }).map(String.init)
      switch parts.first {
      case "en": return .english
      case "ko": return .korean
      case "zh":
        let script = parts.dropFirst().first { $0.count == 4 }
        let traditionalRegion = parts.dropFirst().contains { ["TW", "HK", "MO"].contains($0) }
        if script == "Hans" || (script == nil && !traditionalRegion) { return .simplifiedChinese }
      default: continue
      }
    }
    return .english
  }
}

/// The person's stored choice. Its raw values match Dart's AppLanguageChoice.
enum AppLanguageChoice: String, CaseIterable {
  case system, english = "en", korean = "ko", simplifiedChinese = "zh-Hans"

  var language: AppLanguage? { AppLanguage(rawValue: rawValue) }

  var storedValue: UInt8 {
    switch self {
    case .system: return 0
    case .english: return 1
    case .korean: return 2
    case .simplifiedChinese: return 3
    }
  }

  init?(storedValue: UInt8) {
    guard let choice = Self.allCases.first(where: { $0.storedValue == storedValue }) else { return nil }
    self = choice
  }

  /// The last choice read or written. Biometric prompts start away from the
  /// main thread, so the value is locked rather than confined to it.
  private static let lock = NSLock()
  private static var observed: AppLanguageChoice?

  static var current: AppLanguageChoice {
    get { lock.lock(); defer { lock.unlock() }; return observed ?? .system }
    set { lock.lock(); observed = newValue; lock.unlock() }
  }

  /// The language the app is showing, which iOS's own choice may differ from.
  static var shown: AppLanguage { current.language ?? .resolve(Locale.preferredLanguages) }
}
