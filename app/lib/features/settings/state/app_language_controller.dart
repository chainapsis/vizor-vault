import 'package:flutter/widgets.dart';

import '../../../core/l10n/vault_l10n.dart';
import '../native/app_appearance_client.dart';
import '../native/app_language_client.dart';
import 'app_appearance_controller.dart';

enum AppLanguageFailure { read, save, unconfirmedSave }

/// The app's language, independent of vault selection and custody.
///
/// It holds no vault state: a language kept per vault would tell a passphrase
/// account apart from its base vault.
final class AppLanguageController extends ChangeNotifier {
  AppLanguageController(this._client);

  final AppLanguageClient _client;
  AppLanguageChoice? selection;
  AppLanguageFailure? failure;
  bool busy = false;
  bool _disposed = false;

  bool get ready => selection != null;
  AppLanguageChoice? get confirmedSelection => switch (failure) {
    AppLanguageFailure.read || AppLanguageFailure.unconfirmedSave => null,
    AppLanguageFailure.save || null => selection,
  };

  AppLanguage get language => (selection ?? AppLanguageChoice.system).resolve(
    WidgetsBinding.instance.platformDispatcher.locales,
  );

  Future<void> load({PublicBootstrap? bootstrap}) async {
    if (_disposed || busy) return;
    busy = true;
    _publish();
    try {
      final observed =
          await (bootstrap?.language() ??
              _client.read().timeout(AppAppearanceController.requestTimeout));
      if (_disposed) return;
      selection = observed;
      failure = null;
    } catch (_) {
      if (!_disposed) {
        selection ??= AppLanguageChoice.system;
        failure = AppLanguageFailure.read;
      }
    } finally {
      busy = false;
      _publish();
    }
  }

  Future<bool> set(AppLanguageChoice value) async {
    if (_disposed || busy) return false;
    if (selection == value && failure == null) return true;
    busy = true;
    _publish();
    try {
      final observed = await _client
          .write(value)
          .timeout(AppAppearanceController.requestTimeout);
      if (_disposed) return false;
      selection = observed;
      failure = observed == value ? null : AppLanguageFailure.save;
    } catch (_) {
      // A lost reply can follow a committed choice. Read; never repeat it.
      try {
        final observed = await _client.read().timeout(
          AppAppearanceController.requestTimeout,
        );
        if (_disposed) return false;
        selection = observed;
        failure = AppLanguageFailure.save;
      } catch (_) {
        // Keep showing the last language without claiming it is stored.
        if (!_disposed) failure = AppLanguageFailure.unconfirmedSave;
      }
    } finally {
      busy = false;
      _publish();
    }
    return !_disposed && failure == null && selection == value;
  }

  /// The device changed its languages while the app stayed alive.
  void deviceLanguagesChanged() {
    if (language != vaultLanguage) _publish();
  }

  void _publish() {
    if (_disposed) return;
    // The messages and the state that names them change together, so no
    // listener can build with one from before and one from after.
    if (ready) applyVaultLanguage(language);
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
