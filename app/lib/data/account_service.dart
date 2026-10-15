import 'dart:convert';

import 'package:flutter/services.dart';

import 'native_service.dart';
import 'custody_fault.dart';
import 'privacy_events.dart';
import 'qr_frame.dart';

enum AccountRevealProfile { viewing, linkedTex }

/// Private viewing data, never a spending key. Only mutable owned module copies
/// are erased; garbage-collected strings/engine copies have no erasure guarantee.
class AccountDisplay {
  AccountDisplay._(
    this.profile,
    this.accountCommitment,
    this.frames, {
    this.seedFingerprint,
    this.texContextCommitment,
  });
  final AccountRevealProfile profile;
  final String accountCommitment;
  final String? seedFingerprint;
  final String? texContextCommitment;
  final List<QrFrame> frames;
  bool _closed = false;
  bool get isClosed => _closed;

  factory AccountDisplay.fromReply(
    Map<String, dynamic>? value, {
    required String id,
    AccountRevealProfile profile = AccountRevealProfile.viewing,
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
      return AccountDisplay.fromNative(decoded, profile: profile);
    } catch (_) {
      throw const NativeFailure('invalid_account_display');
    } finally {
      payload.fillRange(0, payload.length, 0);
    }
  }

  factory AccountDisplay.fromNative(
    Map<String, dynamic> source, {
    AccountRevealProfile profile = AccountRevealProfile.viewing,
  }) {
    final frames = <QrFrame>[];
    try {
      final tex = profile == AccountRevealProfile.linkedTex;
      final keys = {
        'ok',
        'kind',
        'protocolVersion',
        'network',
        'accountIndex',
        'accountCommitment',
        if (tex) ...[
          'texContextCommitment',
          'capabilities',
        ] else
          'seedFingerprint',
        'frames',
      };
      final rawFrames = source['frames'];
      final hash = RegExp(r'^[0-9a-f]{64}$');
      if (source.length != keys.length ||
          !source.keys.every(keys.contains) ||
          source['ok'] != true ||
          source['kind'] != (tex ? 'texAccountExtension' : 'account') ||
          source['protocolVersion'] is! int ||
          source['protocolVersion'] != 1 ||
          source['network'] != 'testnet' ||
          source['accountIndex'] is! int ||
          source['accountIndex'] != 0 ||
          source['accountCommitment'] is! String ||
          (source['accountCommitment'] as String).length != 64 ||
          !hash.hasMatch(source['accountCommitment'] as String) ||
          (tex
              ? source['texContextCommitment'] is! String ||
                    (source['texContextCommitment'] as String).length != 64 ||
                    !hash.hasMatch(source['texContextCommitment'] as String) ||
                    source['capabilities'] is! int ||
                    source['capabilities'] != 1
              : source['seedFingerprint'] is! String ||
                    (source['seedFingerprint'] as String).length != 64 ||
                    !hash.hasMatch(source['seedFingerprint'] as String)) ||
          rawFrames is! List ||
          rawFrames.isEmpty ||
          rawFrames.length > 6) {
        throw const NativeFailure('invalid_account_display');
      }
      for (final value in rawFrames) {
        frames.add(QrFrame.fromNative(value));
      }
      return AccountDisplay._(
        profile,
        source['accountCommitment'] as String,
        List.unmodifiable(frames),
        seedFingerprint: tex ? null : source['seedFingerprint'] as String,
        texContextCommitment: tex
            ? source['texContextCommitment'] as String
            : null,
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
  Stream<String> get privacyRevocations;
  Future<AccountDisplay> reveal(
    String id, {
    AccountRevealProfile profile = AccountRevealProfile.viewing,
  });
  Future<void> cancel(String id);
}

class PlatformAccountService implements AccountService {
  static const _channel = MethodChannel('com.chainapsis.seal/native');
  final PlatformPrivacyEvents _privacy;
  PlatformAccountService() : _privacy = PlatformPrivacyEvents.instance;
  @override
  Stream<String> get privacyRevocations =>
      _privacy.forOperation(PrivateOperation.account);

  @override
  Future<AccountDisplay> reveal(
    String id, {
    AccountRevealProfile profile = AccountRevealProfile.viewing,
  }) async {
    try {
      final value = await _channel.invokeMapMethod<String, dynamic>(
        profile == AccountRevealProfile.linkedTex
            ? 'revealTexAccount'
            : 'revealAccount',
        {'version': 1, 'id': id},
      );
      return AccountDisplay.fromReply(value, id: id, profile: profile);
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

  static NativeFailure _stable(String code) =>
      CustodyFault.fromCode(code) ??
      NativeFailure(
        const {
              'vault_inactive',
              'vault_busy',
              'vault_expired',
              'vault_denied',
              'vault_cancelled',
              'vault_unavailable',
              'vault_storage',
              'vault_native',
            }.contains(code)
            ? code
            : 'account_unavailable',
      );
}
