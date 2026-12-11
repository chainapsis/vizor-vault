import 'package:material_ui/material_ui.dart';

import '../native/app_appearance_client.dart';

enum AppAppearanceFailure { read, save }

/// One app-wide native preference, independent of vault selection and custody.
final class AppAppearanceController extends ChangeNotifier {
  AppAppearanceController(this._client);
  // Match the existing public connection-state read budget. Cosmetic storage
  // must never hold the launch frame or a Settings action indefinitely.
  static const requestTimeout = Duration(milliseconds: 1500);
  final AppAppearanceClient _client;
  AppAppearance? selection;
  AppAppearanceFailure? failure;
  bool busy = false;
  bool _disposed = false;

  bool get ready => selection != null;
  ThemeMode get themeMode => switch (selection) {
    AppAppearance.light => ThemeMode.light,
    AppAppearance.dark => ThemeMode.dark,
    AppAppearance.system || null => ThemeMode.system,
  };

  Future<void> load() async {
    if (_disposed || busy) return;
    busy = true;
    notifyListeners();
    try {
      final observed = await _client.read().timeout(requestTimeout);
      if (_disposed) return;
      selection = observed;
      failure = null;
    } catch (_) {
      if (!_disposed) {
        selection ??= AppAppearance.system;
        failure = AppAppearanceFailure.read;
      }
    } finally {
      busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<bool> set(AppAppearance value) async {
    if (_disposed || busy) return false;
    if (selection == value && failure == null) return true;
    busy = true;
    failure = null;
    notifyListeners();
    try {
      final observed = await _client.write(value).timeout(requestTimeout);
      if (_disposed) return false;
      selection = observed;
      if (observed != value) failure = AppAppearanceFailure.save;
    } catch (_) {
      // A lost reply can follow a committed preference. Read; never repeat it.
      try {
        final observed = await _client.read().timeout(requestTimeout);
        if (!_disposed) selection = observed;
      } catch (_) {
        // Retain the last observed mode while a public-setting retry is shown.
      }
      if (!_disposed) failure = AppAppearanceFailure.save;
    } finally {
      busy = false;
      if (!_disposed) notifyListeners();
    }
    return !_disposed && failure == null && selection == value;
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}
