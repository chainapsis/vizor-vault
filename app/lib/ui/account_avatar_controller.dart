import 'package:flutter/foundation.dart';

import '../data/account_avatar.dart';
import '../data/native_service.dart';

final class AccountAvatarController extends ChangeNotifier {
  AccountAvatarController(this._store, {required this.canUse});
  final AccountAvatarStore _store;
  final bool Function() canUse;
  AccountAvatar? _value;
  bool _available = false, _loading = false, _saving = false, _disposed = false;
  int _loadEpoch = 0, _contextVersion = 0;

  bool get allowed => !_disposed && canUse();
  bool get available => allowed && _available;
  bool get loading => _loading;
  bool get saving => _saving;
  int get contextVersion => _contextVersion;
  AccountAvatar? get value => available ? _value : null;

  void invalidate({bool preservePresentation = false}) {
    ++_loadEpoch;
    ++_contextVersion;
    if (!preservePresentation) {
      _value = null;
      _available = false;
    }
    _loading = false;
    _notify();
  }

  Future<void> load() async {
    if (!allowed) {
      invalidate();
      return;
    }
    if (_saving) return;
    final epoch = ++_loadEpoch;
    final version = _contextVersion;
    _loading = true;
    _notify();
    try {
      final loaded = await _store.load();
      if (!_current(version) || epoch != _loadEpoch) return;
      _value = loaded;
      _available = true;
    } catch (_) {
      if (_current(version) && epoch == _loadEpoch) {
        _value = null;
        _available = false;
      }
    } finally {
      if (!_disposed && epoch == _loadEpoch) {
        _loading = false;
        _notify();
      }
    }
  }

  Future<void> save(AccountAvatar avatar) async {
    if (!available || _loading || _saving) {
      throw const NativeFailure('vault_unavailable');
    }
    final version = _contextVersion;
    ++_loadEpoch;
    _saving = true;
    _notify();
    try {
      await _store.save(avatar);
      if (!_current(version)) throw const NativeFailure('vault_inactive');
      _value = avatar;
      _available = true;
      _notify();
    } finally {
      _saving = false;
      _notify();
    }
  }

  bool _current(int version) => allowed && version == _contextVersion;
  void _notify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    ++_loadEpoch;
    ++_contextVersion;
    super.dispose();
  }
}
