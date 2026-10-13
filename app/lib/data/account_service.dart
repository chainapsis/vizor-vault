import 'dart:convert';
import 'dart:async';
import 'dart:math';

import 'package:flutter/services.dart';

import 'native_service.dart';

String newAccountRevealId() {
  final random = Random.secure();
  return hexBytes(
    Uint8List.fromList(List.generate(32, (_) => random.nextInt(256))),
  );
}

class AccountQrFrame {
  AccountQrFrame._(this.size, this._modules);
  final int size;
  final Uint8List _modules;
  bool _closed = false;
  bool isDark(int x, int y) => !_closed && _modules[y * size + x] == 1;
  void close() {
    _closed = true;
    _modules.fillRange(0, _modules.length, 0);
  }
}

/// Private viewing data, never a spending key. Only mutable owned module copies
/// are erased; garbage-collected strings/engine copies have no erasure guarantee.
class AccountDisplay {
  AccountDisplay._(this.accountCommitment, this.seedFingerprint, this.frames);
  final String accountCommitment;
  final String seedFingerprint;
  final List<AccountQrFrame> frames;
  bool _closed = false;
  bool get isClosed => _closed;

  factory AccountDisplay.fromReply(
    Map<String, dynamic>? value, {
    required String id,
  }) {
    final raw = value?['display'];
    if (value == null ||
        value.length != 3 ||
        value['version'] is! int ||
        value['version'] != 1 ||
        value['id'] != id ||
        raw is! Uint8List ||
        raw.isEmpty ||
        raw.length > 96 * 1024) {
      throw const NativeFailure('invalid_account_display');
    }
    // Engine-owned typed data can be read-only. Erase only our bounded copy;
    // platform codec and garbage-collected strings have no erasure guarantee.
    final payload = Uint8List.fromList(raw);
    try {
      final decoded = jsonDecode(utf8.decode(payload));
      if (decoded is! Map<String, dynamic>) {
        throw const NativeFailure('invalid_account_display');
      }
      return AccountDisplay.fromNative(decoded);
    } catch (_) {
      throw const NativeFailure('invalid_account_display');
    } finally {
      payload.fillRange(0, payload.length, 0);
    }
  }

  factory AccountDisplay.fromNative(Map<String, dynamic> source) {
    final frames = <AccountQrFrame>[];
    try {
      const keys = {
        'ok',
        'kind',
        'protocolVersion',
        'network',
        'accountIndex',
        'accountCommitment',
        'seedFingerprint',
        'frames',
      };
      final rawFrames = source['frames'];
      final hash = RegExp(r'^[0-9a-f]{64}$');
      if (source.length != keys.length ||
          !source.keys.every(keys.contains) ||
          source['ok'] != true ||
          source['kind'] != 'account' ||
          source['protocolVersion'] is! int ||
          source['protocolVersion'] != 1 ||
          source['network'] != 'testnet' ||
          source['accountIndex'] is! int ||
          source['accountIndex'] != 0 ||
          source['accountCommitment'] is! String ||
          (source['accountCommitment'] as String).length != 64 ||
          !hash.hasMatch(source['accountCommitment'] as String) ||
          source['seedFingerprint'] is! String ||
          (source['seedFingerprint'] as String).length != 64 ||
          !hash.hasMatch(source['seedFingerprint'] as String) ||
          rawFrames is! List ||
          rawFrames.isEmpty ||
          rawFrames.length > 6) {
        throw const NativeFailure('invalid_account_display');
      }
      for (final value in rawFrames) {
        if (value is! Map ||
            value.length != 2 ||
            !value.containsKey('size') ||
            !value.containsKey('modules')) {
          throw const NativeFailure('invalid_account_display');
        }
        final size = value['size'];
        final modules = value['modules'];
        if (size is! int ||
            size < 21 ||
            size > 117 ||
            size % 4 != 1 ||
            modules is! String ||
            modules.length != size * size ||
            !modules.codeUnits.every((unit) => unit == 48 || unit == 49)) {
          throw const NativeFailure('invalid_account_display');
        }
        frames.add(
          AccountQrFrame._(
            size,
            Uint8List.fromList(modules.codeUnits.map((v) => v - 48).toList()),
          ),
        );
      }
      return AccountDisplay._(
        source['accountCommitment'] as String,
        source['seedFingerprint'] as String,
        List.unmodifiable(frames),
      );
    } catch (_) {
      for (final frame in frames) {
        frame.close();
      }
      throw const NativeFailure('invalid_account_display');
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final frame in frames) {
      frame.close();
    }
  }
}

abstract interface class AccountService {
  Stream<void> get privacyRevocations;
  Future<AccountDisplay> reveal(String id);
  Future<void> cancel(String id);
}

class PlatformAccountService implements AccountService {
  static const _channel = MethodChannel('com.chainapsis.seal/native');
  static final _privacy = StreamController<void>.broadcast(sync: true);
  static bool _listening = false;

  PlatformAccountService() {
    if (!_listening) {
      _listening = true;
      _channel.setMethodCallHandler((call) async {
        if (call.method == 'privacyRevoked' && call.arguments == null) {
          _privacy.add(null);
        }
      });
    }
  }
  @override
  Stream<void> get privacyRevocations => _privacy.stream;

  @override
  Future<AccountDisplay> reveal(String id) async {
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>(
        'revealAccount',
        {'version': 1, 'id': id},
      );
      return AccountDisplay.fromReply(value, id: id);
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw _stable(error.code);
    } catch (_) {
      throw const NativeFailure('account_unavailable');
    }
  }

  @override
  Future<void> cancel(String id) async {
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>(
        'cancelAccountReveal',
        {'version': 1, 'id': id},
      );
      if (value == null ||
          value.length != 2 ||
          value['version'] is! int ||
          value['version'] != 1 ||
          !const {'closed', 'absent'}.contains(value['status'])) {
        throw const NativeFailure('account_cleanup');
      }
    } on NativeFailure {
      rethrow;
    } on PlatformException catch (error) {
      throw _stable(error.code);
    } catch (_) {
      throw const NativeFailure('account_cleanup');
    }
  }

  static NativeFailure _stable(String code) => NativeFailure(
    const {
          'vault_inactive',
          'vault_busy',
          'vault_expired',
          'vault_denied',
          'vault_cancelled',
          'vault_unavailable',
          'vault_missing',
          'vault_corrupt',
          'vault_storage',
          'vault_native',
        }.contains(code)
        ? code
        : 'account_unavailable',
  );
}
