import 'dart:async';

import 'package:flutter/material.dart';

import '../data/home_art.dart';
import '../data/home_art_store.dart';

final class HomeArtController extends ChangeNotifier {
  HomeArtController(this._store, {this.canUse});

  final HomeArtStore _store;
  final bool Function()? canUse;
  HomeArt _value = HomeArt.defaultValue;
  bool _loaded = false, _loading = false, _saving = false, _disposed = false;
  bool _reloadAfterSave = false;
  int _contextVersion = 0;

  HomeArt get value => _value;
  bool get loaded => _loaded;
  bool get busy => _loading || _saving;
  bool get allowed => !_disposed && (canUse?.call() ?? true);
  int get contextVersion => _contextVersion;

  void invalidate({bool preservePresentation = false}) {
    ++_contextVersion;
    _loaded = false;
    _loading = false;
    if (_saving) _reloadAfterSave = true;
    if (!preservePresentation) _value = HomeArt.defaultValue;
    if (!_disposed) notifyListeners();
  }

  Future<void> load({bool refresh = false}) async {
    if (!allowed) {
      if (!_disposed) invalidate();
      return;
    }
    if (_loaded && !refresh) return;
    if (_saving) {
      _reloadAfterSave = true;
      return;
    }
    if (_loading) return;
    final version = _contextVersion;
    _loading = true;
    notifyListeners();
    try {
      final value = await _store.read();
      if (!allowed || version != _contextVersion) return;
      _value = value;
      _loaded = true;
    } catch (_) {
      // An unread preference is not an acknowledged default. Allow retry or
      // an explicit replacement through a successfully acknowledged write.
      if (allowed && version == _contextVersion) _loaded = false;
    } finally {
      if (!_disposed && version == _contextVersion) {
        _loading = false;
        notifyListeners();
      }
    }
  }

  Future<bool> select(HomeArt value) async {
    if (!allowed || busy) return false;
    if (_loaded && _value == value) return true;
    final version = _contextVersion;
    _saving = true;
    notifyListeners();
    try {
      await _store.write(value);
      if (!allowed || version != _contextVersion) return false;
      _value = value;
      _loaded = true;
      return true;
    } catch (_) {
      return false;
    } finally {
      _saving = false;
      if (!_disposed) {
        notifyListeners();
        if (_reloadAfterSave) {
          _reloadAfterSave = false;
          if (allowed) unawaited(load(refresh: true));
        }
      }
    }
  }

  Future<bool> resetToDefault() => select(HomeArt.defaultValue);

  @override
  void dispose() {
    _disposed = true;
    ++_contextVersion;
    super.dispose();
  }
}

class HomeArtScope extends InheritedNotifier<HomeArtController> {
  const HomeArtScope({
    super.key,
    required HomeArtController controller,
    required super.child,
  }) : super(notifier: controller);

  static HomeArtController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HomeArtScope>()?.notifier;
}
