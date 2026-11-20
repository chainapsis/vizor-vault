import 'package:vault/data/qr_lifetime.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/signer_network.dart';

Map<String, dynamic> fixture() {
  final value = jsonDecode(
    File('test/fixtures/account-display.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  value['network'] = kSignerNetwork;
  return value;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('bounded display owns mutable modules and close clears every frame', () {
    final display = AccountDisplay.fromNative(
      fixture(),
      lifetime: const TimedQrLifetime(Duration(seconds: 120)),
    );
    expect(display.frames, hasLength(1));
    expect(display.frameCount, 1);
    expect(display.frames.first.size, 109);
    expect(display.frames.first.isDark(0, 0), isTrue);
    expect(() => display.frames.clear(), throwsUnsupportedError);
    display.close();
    display.close();
    expect(display.isClosed, isTrue);
    for (final frame in display.frames) {
      for (var y = 0; y < frame.size; y++) {
        for (var x = 0; x < frame.size; x++) {
          expect(frame.isDark(x, y), isFalse);
        }
      }
    }
  });

  test('read-only engine reply is borrowed while owned presentation remains erasable', () {
    final raw = Uint8List.fromList(utf8.encode(jsonEncode(fixture())))
        .asUnmodifiableView();
    final before = List<int>.of(raw);
    final display = AccountDisplay.fromReply({
      'version': 1,
      'id': 'identity',
      'lifetime': {'kind': 'timed', 'remainingMs': 120000},
      'display': raw,
    }, id: 'identity');
    expect(display.frames.first.isDark(0, 0), isTrue);
    display.close();
    expect(display.frames.first.isDark(0, 0), isFalse);
    expect(raw, before);
  });

  test('display rejects extra fields, unsupported identities and malformed matrices', () {
    final mutations = <void Function(Map<String, dynamic>)>[
      (v) => v['secret'] = 'forbidden',
      (v) => v['ok'] = 'true',
      (v) => v['kind'] = 'response',
      (v) => v['protocolVersion'] = 1.0,
      (v) => v['network'] = kSignerNetwork == 'mainnet' ? 'testnet' : 'mainnet',
      (v) => v['accountIndex'] = 1,
      (v) => v['accountIndex'] = 0.0,
      (v) => v['accountCommitment'] = '0' * 64,
      (v) => v['seedFingerprint'] = '0' * 64,
      (v) => v['frames'] = [],
      (v) => v['frames'] = List.filled(2, (v['frames'] as List).first),
      (v) => v['frames'][0]['size'] = 93.0,
      (v) => v['frames'][0]['size'] = 70,
      (v) => v['frames'][0]['size'] = 121,
      (v) => v['frames'][0]['modules'] = '0',
      (v) => v['frames'][0]['modules'] =
          '${List.filled(93 * 93 - 1, '0').join()}\n',
      (v) => v['frames'][0]['extra'] = true,
    ];
    for (final mutate in mutations) {
      final value = fixture();
      mutate(value);
      expect(
        () => AccountDisplay.fromNative(
          value,
          lifetime: const TimedQrLifetime(Duration(seconds: 120)),
        ),
        throwsA(isA<NativeFailure>()),
      );
    }
  });

  test('reveal uses only exact version and opaque id, and requires matching response', () async {
    final id = List.filled(64, 'a').join();
    var wrongId = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'revealAccount');
      expect(call.arguments, {'version': 1, 'id': id});
      return {
        'version': 1,
        'id': wrongId ? List.filled(64, 'b').join() : id,
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
        'display': Uint8List.fromList(utf8.encode(jsonEncode(fixture()))),
      };
    });
    final service = PlatformAccountService();
    final display = await service.reveal(id);
    display.close();
    wrongId = true;
    await expectLater(service.reveal(id), throwsA(isA<NativeFailure>()));
  });

  test('reveal rejects oversized data and malformed codec envelopes', () async {
    final id = List.filled(64, 'c').join();
    for (final value in [
      {
        'version': 1.0,
        'id': id,
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
        'display': Uint8List(1),
      },
      {
        'version': 1,
        'id': id,
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
        'display': Uint8List(96 * 1024 + 1),
      },
      {
        'version': 1,
        'id': id,
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
        'display': Uint8List(0),
      },
      {
        'version': 1,
        'id': id,
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
        'display': Uint8List.fromList([255]),
      },
      {
        'version': 1,
        'id': id,
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
        'display': Uint8List(1),
        'extra': true,
      },
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => value);
      await expectLater(
        PlatformAccountService().reveal(id),
        throwsA(isA<NativeFailure>()),
      );
    }
  });

  test('cancel requires exact terminal acknowledgement and bounds provider failures', () async {
    final service = PlatformAccountService();
    for (final status in ['closed', 'absent']) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'cancelAccountReveal');
        expect(call.arguments, {'version': 1, 'id': 'opaque-test-id'});
        return {'version': 1, 'status': status};
      });
      await service.cancel('opaque-test-id');
    }
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {'version': 1, 'status': 'pending'},
    );
    await expectLater(
      service.cancel('id'),
      throwsA(
        isA<NativeFailure>().having((e) => e.code, 'code', 'account_cleanup'),
      ),
    );
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'provider-private-detail'),
    );
    await expectLater(
      service.reveal('id'),
      throwsA(
        isA<NativeFailure>().having(
          (e) => e.code,
          'code',
          'account_unavailable',
        ),
      ),
    );
  });
}
