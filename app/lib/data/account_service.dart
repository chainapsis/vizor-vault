import 'dart:convert';

import 'package:flutter/services.dart';

import 'native_service.dart';
import 'native_outcome.dart';
import 'privacy_events.dart';
import 'qr_frame.dart';
import 'qr_lifetime.dart';
import 'signer_network.dart';

/// Private viewing data, never a spending key. Only mutable owned module copies
/// are erased; garbage-collected strings/engine copies have no erasure guarantee.
class AccountDisplay {
  AccountDisplay._(
    this.frames,
    this.coarserFrames,
    this.lifetime,
    this.walletStartHeight,
  );
  final int? walletStartHeight;
  final List<QrFrame> frames;
  final List<List<QrFrame>> coarserFrames;
  final QrLifetime lifetime;
  int get frameCount => frames.length;
  bool _closed = false;
  bool get isClosed => _closed;

  factory AccountDisplay.fromReply(
    Map<String, dynamic>? value, {
    required String id,
  }) {
    final raw = value?['display'];
    if (value == null ||
        value.length != 4 ||
        !value.keys.every(
          const {'version', 'id', 'display', 'lifetime'}.contains,
        ) ||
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
      return AccountDisplay.fromNative(
        decoded,
        lifetime: QrLifetime.fromNative(value['lifetime']),
      );
    } catch (_) {
      throw const NativeFailure('invalid_account_display');
    } finally {
      payload.fillRange(0, payload.length, 0);
    }
  }

  factory AccountDisplay.fromNative(
    Map<String, dynamic> source, {
    required QrLifetime lifetime,
  }) {
    final frames = <QrFrame>[];
    final coarser = <List<QrFrame>>[];
    try {
      const keys = {
        'ok',
        'kind',
        'protocolVersion',
        'network',
        'accountIndex',
        'frames',
        'walletStartHeight',
      };
      final rawFrames = source['frames'];
      final height = source['walletStartHeight'];
      final rawCoarser = source['coarserFrames'];
      if (!keys.every(source.containsKey) ||
          source.keys.any(
            (key) => !keys.contains(key) && key != 'coarserFrames',
          ) ||
          source['ok'] != true ||
          source['kind'] != 'account' ||
          source['protocolVersion'] is! int ||
          source['protocolVersion'] != 2 ||
          source['network'] != kSignerNetwork ||
          source['accountIndex'] is! int ||
          source['accountIndex'] != 0 ||
          (height != null &&
              (height is! int ||
                  height < 419200 ||
                  height > 0xffffffff ||
                  kSignerNetwork != 'mainnet')) ||
          rawFrames is! List ||
          rawFrames.length != 1) {
        throw const NativeFailure('invalid_account_display');
      }
      for (final value in rawFrames) {
        frames.add(QrFrame.fromNative(value));
      }
      if (source.containsKey('coarserFrames')) {
        if (rawCoarser is! List || rawCoarser.length > 2) {
          throw const NativeFailure('invalid_account_display');
        }
        for (var level = 0; level < rawCoarser.length; level++) {
          final values = rawCoarser[level];
          if (values is! List || values.length != (2 << level)) {
            throw const NativeFailure('invalid_account_display');
          }
          final levelFrames = <QrFrame>[];
          coarser.add(levelFrames);
          for (final value in values) {
            levelFrames.add(QrFrame.fromNative(value));
          }
        }
      }
      return AccountDisplay._(
        List.unmodifiable(frames),
        List.unmodifiable(
          coarser.map((value) => List<QrFrame>.unmodifiable(value)),
        ),
        lifetime,
        height as int?,
      );
    } catch (_) {
      for (final level in [frames, ...coarser]) {
        for (final frame in level) {
          frame.close();
        }
      }
      throw const NativeFailure('invalid_account_display');
    }
  }

  void close() {
    if (_closed) return;
    _closed = true;
    for (final level in [frames, ...coarserFrames]) {
      for (final frame in level) {
        frame.close();
      }
    }
  }
}

abstract interface class AccountService {
  Stream<String> get privacyRevocations;
  Future<AccountDisplay> reveal(String id);
  Future<void> cancel(String id);
}

class PlatformAccountService implements AccountService {
  static const _channel = MethodChannel('com.keplr.vizor.vault/native');
  final PlatformPrivacyEvents _privacy;
  PlatformAccountService() : _privacy = PlatformPrivacyEvents.instance;
  @override
  Stream<String> get privacyRevocations =>
      _privacy.forOperation(PrivateOperation.account);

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
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.account);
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
      throw NativeFailureInfo.fromPlatform(error, NativeOperation.account);
    } catch (_) {
      throw const NativeFailure('account_cleanup');
    }
  }
}
