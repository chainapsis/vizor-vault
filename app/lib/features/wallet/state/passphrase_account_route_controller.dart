import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/native/native_client.dart';
import '../../../core/native/secret_payload.dart';
import '../native/passphrase_account_contract.dart';

enum PassphraseAccountPhase { absent, preparing, input, checking }

/// Holds public purpose state and a one-use capability, never entered text.
final class PassphraseAccountRouteController extends ChangeNotifier {
  PassphraseAccountPhase _phase = PassphraseAccountPhase.absent;
  String? _id;
  PassphraseAccountInputClient? _client;
  PassphraseAccountInput? _input;
  Completer<bool>? _terminal;
  VoidCallback? _retireInput;
  bool _disposed = false, _revoked = false;
  bool _cleanupUncertain = false;
  Future<void>? _cancellation;
  bool _admissionStarted = false;
  int _revision = 0;
  PassphraseAccountFeedback _feedback = PassphraseAccountFeedback.none;

  PassphraseAccountPhase get phase => _phase;
  int get revision => _revision;
  bool get submissionPending =>
      _phase == PassphraseAccountPhase.checking &&
      !_revoked &&
      _terminal?.isCompleted == false;
  bool get presented => _phase != PassphraseAccountPhase.absent;
  bool get inputEnabled => _phase == PassphraseAccountPhase.input && !_revoked;
  bool get cancelling => presented && _revoked;
  bool get cleanupUncertain => _cleanupUncertain;
  PassphraseAccountFeedback get feedback => _feedback;

  Future<bool> run(String id, PassphraseAccountInputClient client) {
    if (_cleanupUncertain) {
      return Future.error(const NativeFailure('vault_storage'));
    }
    if (_disposed || presented) {
      return Future.error(const NativeFailure('vault_busy'));
    }
    _id = id;
    _client = client;
    _terminal = Completer<bool>();
    _revoked = false;
    _cancellation = null;
    _admissionStarted = false;
    _feedback = PassphraseAccountFeedback.none;
    _phase = PassphraseAccountPhase.preparing;
    _changed();
    return _terminal!.future;
  }

  /// Called only after the existing app-wide privacy cover is released.
  /// This neither waits for a route frame nor acknowledges native rendering.
  void admit() {
    final id = _id, client = _client;
    if (_disposed ||
        _revoked ||
        _admissionStarted ||
        id == null ||
        client == null) {
      return;
    }
    _admissionStarted = true;
    unawaited(_admit(id, client));
  }

  Future<void> _admit(String id, PassphraseAccountInputClient client) async {
    try {
      final input = await client.begin(id);
      if (!_current(id) || _revoked) {
        input.token.dispose();
        return;
      }
      _show(input);
      final opened = await client.awaitOpened(id);
      if (_current(id) && !_revoked) _finish(opened);
    } on NativeFailure catch (failure) {
      if (_current(id) && _terminal?.isCompleted == false) {
        await _abort(failure);
      }
    } catch (_) {
      if (_current(id) && _terminal?.isCompleted == false) {
        await _abort(const NativeFailure('vault_storage'));
      }
    }
  }

  bool _current(String id) => !_disposed && _id == id;
  void _changed() {
    if (!_disposed) notifyListeners();
  }

  void _show(PassphraseAccountInput input) {
    _input?.token.dispose();
    _input = input;
    _feedback = input.feedback;
    ++_revision;
    _phase = PassphraseAccountPhase.input;
    _changed();
  }

  VoidCallback registerInputRetirement(int revision, VoidCallback retire) {
    if (!inputEnabled || revision != _revision) {
      retire();
      return () {};
    }
    _retireInput = retire;
    return () {
      if (identical(_retireInput, retire)) _retireInput = null;
    };
  }

  bool _clearInput() {
    final retire = _retireInput;
    _retireInput = null;
    try {
      retire?.call();
    } catch (_) {
      _cleanupUncertain = true;
    } finally {
      _input?.token.dispose();
      _input = null;
    }
    return !_cleanupUncertain;
  }

  Future<void> submit(PassphraseAccountPayload payload) async {
    final id = _id;
    final client = _client;
    final input = _input;
    if (!inputEnabled || id == null || client == null || input == null) {
      payload.dispose();
      return;
    }
    // Transfer this capability before retiring editors. The stable UI frame
    // may retain bounded mask counts, never text; this owner retains neither.
    _input = null;
    _phase = PassphraseAccountPhase.checking;
    try {
      if (!_clearInput()) {
        input.token.dispose();
        await _abort(const NativeFailure('vault_storage'));
        return;
      }
      _changed();
      final retry = await client.submit(id, input.token, payload);
      if (!_current(id) || _revoked || _terminal?.isCompleted == true) {
        retry?.token.dispose();
        return;
      }
      if (retry != null) _show(retry);
    } on NativeFailure catch (failure) {
      input.token.dispose();
      if (_current(id)) await _abort(failure);
    } catch (_) {
      input.token.dispose();
      if (_current(id)) await _abort(const NativeFailure('vault_storage'));
    } finally {
      payload.dispose();
    }
  }

  void _finish(bool opened) {
    if (!_clearInput()) {
      _fail();
      return;
    }
    _phase = PassphraseAccountPhase.checking;
    if (_terminal?.isCompleted == false) _terminal!.complete(opened);
    _changed();
  }

  void _fail([NativeFailure failure = const NativeFailure('vault_storage')]) {
    _clearInput();
    _phase = PassphraseAccountPhase.checking;
    if (_terminal?.isCompleted == false) {
      _terminal!.completeError(failure);
    }
    _changed();
  }

  Future<void> _abort(NativeFailure failure) async {
    final id = _id, client = _client;
    _revoked = true;
    _phase = PassphraseAccountPhase.checking;
    _clearInput();
    _changed();
    try {
      if (id != null && client != null) {
        await (_cancellation ??= client.cancelInput(id));
      }
      if (id != null && _current(id)) {
        _fail(
          _cleanupUncertain ? const NativeFailure('vault_storage') : failure,
        );
      }
    } catch (_) {
      _cleanupUncertain = true;
      if (id != null && _current(id)) _fail();
    }
  }

  Future<void> cancel() async {
    final id = _id, client = _client;
    if (id == null || client == null) return;
    if (_revoked) {
      try {
        await _cancellation;
      } catch (_) {
        // The initiating cancellation owns failure publication.
      }
      return;
    }
    _revoked = true;
    _phase = PassphraseAccountPhase.checking;
    _clearInput();
    _changed();
    try {
      await (_cancellation ??= client.cancelInput(id));
      if (_current(id)) _finish(false);
    } catch (_) {
      _cleanupUncertain = true;
      if (_current(id)) _fail();
    }
  }

  void clearForPrivacy() {
    if (_phase == PassphraseAccountPhase.input ||
        _phase == PassphraseAccountPhase.preparing) {
      unawaited(cancel());
    } else {
      _clearInput();
    }
  }

  Future<void> cancelAndRelease() async {
    final id = _id;
    await cancel();
    if (id != null && _current(id)) release();
  }

  /// Caller has adopted the destination or its checked failure route.
  void release() {
    if (_terminal?.isCompleted == false) return;
    _clearInput();
    _id = null;
    _client = null;
    _terminal = null;
    _cancellation = null;
    _phase = PassphraseAccountPhase.absent;
    _changed();
  }

  @override
  void dispose() {
    _revoked = true;
    _clearInput();
    final id = _id, client = _client;
    if (id != null && client != null && _cancellation == null) {
      unawaited(
        Future<void>.sync(() => client.cancelInput(id)).catchError((_) {}),
      );
    }
    if (_terminal?.isCompleted == false) _terminal!.complete(false);
    _disposed = true;
    super.dispose();
  }
}
