import 'dart:ui';

/// A language Vizor Vault ships. English stays first: it is the answer when
/// the device offers nothing else.
enum AppLanguage {
  en(Locale('en'), 'English'),
  ko(Locale('ko'), '한국어'),
  zhHans(Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans'), '简体中文');

  const AppLanguage(this.locale, this.nativeName);

  final Locale locale;

  /// The language's own name, the same whatever language is showing.
  final String nativeName;

  /// Between two complete sentences. Chinese punctuation carries its own space.
  String get sentenceGap => this == zhHans ? '' : ' ';

  /// Ends a title that another sentence follows in the same text.
  String get sentenceEnd => this == zhHans ? '。' : '. ';

  /// The first shipped language in the device's own order of preference.
  ///
  /// Traditional Chinese is a different written language, so it is passed over
  /// rather than shown Simplified text. The native copies of this rule,
  /// `AppLanguage.swift` and `AppLanguage.kt`, share its test cases.
  static AppLanguage resolve(Iterable<Locale> preferred) {
    for (final locale in preferred) {
      switch (locale.languageCode) {
        case 'en':
          return en;
        case 'ko':
          return ko;
        case 'zh' when _isSimplified(locale):
          return zhHans;
      }
    }
    return en;
  }

  static bool _isSimplified(Locale locale) => switch (locale.scriptCode) {
    'Hans' => true,
    null || '' => !const {'TW', 'HK', 'MO'}.contains(locale.countryCode),
    _ => false,
  };
}

/// What the person asked for. One choice covers the whole app: a language per
/// vault would itself say which vault is open.
enum AppLanguageChoice {
  system('system', null),
  en('en', AppLanguage.en),
  ko('ko', AppLanguage.ko),
  zhHans('zh-Hans', AppLanguage.zhHans);

  const AppLanguageChoice(this.wire, this.language);

  /// The stored value, shared with both native hosts.
  final String wire;

  /// Null follows the device.
  final AppLanguage? language;

  static AppLanguageChoice? parse(Object? value) {
    for (final choice in values) {
      if (choice.wire == value) return choice;
    }
    return null;
  }

  AppLanguage resolve(Iterable<Locale> preferred) =>
      language ?? AppLanguage.resolve(preferred);
}
