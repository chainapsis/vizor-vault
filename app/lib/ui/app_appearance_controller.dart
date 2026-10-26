import 'package:flutter/material.dart';

import '../data/app_appearance.dart';

final class AppAppearanceController extends ChangeNotifier {
  AppAppearanceController(this.store);
  final AppAppearanceStore store;
  AppAppearance _value = AppAppearance.system;
  bool _loaded = false;
  bool _busy = false;
  bool _disposed = false;
  String? _message;

  AppAppearance get value => _value;
  bool get loaded => _loaded;
  bool get busy => _busy;
  String? get message => _message;
  String get label => labelFor(_value);
  ThemeMode get themeMode => switch (_value) {
    AppAppearance.system => ThemeMode.system,
    AppAppearance.light => ThemeMode.light,
    AppAppearance.dark => ThemeMode.dark,
  };
  static String labelFor(AppAppearance value) => switch (value) {
    AppAppearance.system => 'System',
    AppAppearance.light => 'Light',
    AppAppearance.dark => 'Dark',
  };

  Future<void> load() async {
    if (_busy || _loaded || _disposed) return;
    _busy = true;
    try {
      final value = await store.read();
      if (!_disposed) _value = value;
    } catch (_) {
      if (!_disposed) _message = 'Theme could not be loaded. Choose it again.';
    } finally {
      _loaded = true;
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<bool> select(AppAppearance value) async {
    if (_busy || !_loaded || _disposed) return false;
    if (_value == value && _message == null) return true;
    _busy = true;
    _message = null;
    notifyListeners();
    try {
      await store.write(value);
      if (_disposed) return false;
      _value = value;
      return true;
    } catch (_) {
      if (!_disposed) _message = 'Theme could not be saved. Try again.';
      return false;
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class AppAppearanceScope extends InheritedNotifier<AppAppearanceController> {
  const AppAppearanceScope({
    super.key,
    required AppAppearanceController controller,
    required super.child,
  }) : super(notifier: controller);

  static AppAppearanceController? maybeOf(BuildContext context) => context
      .dependOnInheritedWidgetOfExactType<AppAppearanceScope>()
      ?.notifier;
}
