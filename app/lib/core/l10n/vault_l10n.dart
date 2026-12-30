import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

import '../../l10n/app_localizations.dart';
import 'app_language.dart';

export 'app_language.dart';

AppLanguage _language = AppLanguage.en;
AppLocalizations _messages = lookupAppLocalizations(AppLanguage.en.locale);

/// The language on screen. Only [applyVaultLanguage] changes it.
AppLanguage get vaultLanguage => _language;

/// The app's messages in the language on screen.
///
/// Most copy is chosen from typed state with no BuildContext at hand, so the
/// messages are reached here rather than through `Localizations.of`. Read them
/// while building; a stored result keeps the old language after a switch.
AppLocalizations get l10n => _messages;

/// Selects the messages the operating system's own names call for: the two
/// platforms name Airplane Mode and the screen lock differently in Korean.
String get l10nOs =>
    defaultTargetPlatform == TargetPlatform.iOS ? 'ios' : 'other';

/// Changes the messages without rebuilding anything. Returns false when
/// [language] is already showing.
bool applyVaultLanguage(AppLanguage language) {
  if (_language == language) return false;
  _language = language;
  _messages = lookupAppLocalizations(language.locale);
  return true;
}

/// Rebuilds everything below [root] in place. State, focus, routes and typed
/// input all stay; replacing the tree with a keyed one would lose them.
void rebuildForLanguage(BuildContext root) {
  void visit(Element element) {
    element.markNeedsBuild();
    element.visitChildren(visit);
  }

  (root as Element).visitChildren(visit);
}
