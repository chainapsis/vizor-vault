import 'package:flutter/foundation.dart';

import '../native/account_avatar_client.dart';
import '../../../core/native/native_client.dart';

final class AccountAvatarController extends ChangeNotifier {
  AccountAvatarController(this._store, {required this.canUse});
  final AccountAvatarClient _store;
  final bool Function() canUse;
  AccountAvatar? _value;
  bool _available = false,
      _presentationSettled = false,
      _replacementRequired = false,
      _loading = false,
      _saving = false,
      _disposed = false;
  int _loadEpoch = 0, _contextVersion = 0;

  bool get allowed => !_disposed && canUse();
  bool get available => allowed && _available;
  bool get replacementRequired =>
      allowed && !_available && _replacementRequired;
  bool get loading => _loading;
  bool get saving => _saving;
  bool get canBeginEdit =>
      allowed &&
      (_store is! SelectedAccountAvatarClient ||
          (_store as SelectedAccountAvatarClient).canBindSelection);
  int get contextVersion => _contextVersion;
  AccountAvatar? get value => available ? _value : null;
  bool get presentationReady => allowed && _presentationSettled;
  AccountAvatar? get presentationValue => presentationReady ? _value : null;

  void invalidate({bool preservePresentation = false}) {
    ++_loadEpoch;
    ++_contextVersion;
    if (!preservePresentation) {
      _value = null;
      _available = false;
      _presentationSettled = false;
    }
    _replacementRequired = false;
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
      _presentationSettled = true;
      _replacementRequired = false;
    } on NativeFailure catch (failure) {
      if (_current(version) && epoch == _loadEpoch) {
        _available = false;
        _presentationSettled = true;
        // Keep the failed read distinct from an acknowledged null. A guarded
        // public-metadata storage failure may only be replaced by a new,
        // explicit selection and successful native write acknowledgement.
        _replacementRequired = const {
          'vault_storage',
          'avatar_unavailable',
        }.contains(failure.code);
      }
    } catch (_) {
      if (_current(version) && epoch == _loadEpoch) {
        _available = false;
        _presentationSettled = true;
        _replacementRequired = false;
      }
    } finally {
      if (!_disposed && epoch == _loadEpoch) {
        _loading = false;
        _notify();
      }
    }
  }

  Future<void> Function(AccountAvatar) beginEdit() {
    final version = _contextVersion;
    final store = _store is SelectedAccountAvatarClient
        ? (_store as SelectedAccountAvatarClient).bindSelection()
        : _store;
    return (avatar) =>
        save(avatar, expectedSession: version, selectedStore: store);
  }

  Future<void> save(
    AccountAvatar avatar, {
    int? expectedSession,
    AccountAvatarClient? selectedStore,
  }) async {
    if (expectedSession != null && expectedSession != _contextVersion) {
      throw const NativeFailure('vault_inactive');
    }
    if ((!available && !replacementRequired) || _loading || _saving) {
      throw const NativeFailure('vault_unavailable');
    }
    final version = _contextVersion;
    ++_loadEpoch;
    _saving = true;
    _notify();
    try {
      final bound =
          selectedStore ??
          (_store is SelectedAccountAvatarClient
              ? (_store as SelectedAccountAvatarClient).bindSelection()
              : _store);
      await bound.save(avatar);
      if (!_current(version)) throw const NativeFailure('vault_inactive');
      _value = avatar;
      _available = true;
      _presentationSettled = true;
      _replacementRequired = false;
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
