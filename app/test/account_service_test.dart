import 'support/wallet_context_fixture.dart';
import 'support/credential_terminal_fixture.dart';

import 'package:vizor_vault/core/qr/qr_lifetime.dart';

import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';

import 'support/current_account_display_fixture.dart';

Map<String, dynamic> fixture() {
  return currentAccountDisplayFixture();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => mockCredentialMethods(messenger, channel, null));

  test('bounded display owns mutable modules and close clears every frame', () {
    final display = AccountDisplay.fromNative(
      fixture(),
      lifetime: const TimedQrLifetime(Duration(seconds: 120)),
    );
    expect(display.frames, hasLength(2));
    expect(display.frameCount, 2);
    expect(display.frames.first.size, 97);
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
      (v) => v['protocolVersion'] = 1,
      (v) => v['protocolVersion'] = 1.0,
      (v) => v['network'] = kSignerNetwork == 'mainnet' ? 'testnet' : 'mainnet',
      (v) => v['accountIndex'] = 1,
      (v) => v['accountIndex'] = 0.0,
      (v) => v['accountCommitment'] = '0' * 64,
      (v) => v['seedFingerprint'] = '0' * 64,
      (v) => v['walletStartHeight'] = null,
      (v) => v['walletStartHeight'] = 419200,
      (v) => v['frames'] = [],
      (v) => v['frames'] = [(v['frames'] as List).first],
      (v) => v['frames'] = List.filled(3, (v['frames'] as List).first),
      (v) => v.remove('coarserFrames'),
      (v) => v['coarserFrames'] = [],
      (v) => v['coarserFrames'] = [
        List.filled(3, (v['frames'] as List).first),
        List.filled(8, (v['frames'] as List).first),
      ],
      (v) => v['coarserFrames'] = [
        List.filled(4, (v['frames'] as List).first),
        List.filled(7, (v['frames'] as List).first),
      ],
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
    mockCredentialMethods(messenger, channel, (call) async {
      expect(call.method, 'revealAccount');
      expect(call.arguments, {'version': 1, 'id': id});
      return {
        'version': 1,
        'id': wrongId ? List.filled(64, 'b').join() : id,
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
        'display': Uint8List.fromList(utf8.encode(jsonEncode(fixture()))),
      };
    });
    final service = PlatformAccountClient(
      selectedContext: fixtureWalletContext,
      credentialOperations: const TerminalCredentialRunner(),
    );
    final display = await service.reveal(id);
    display.close();
    wrongId = true;
    await expectLater(service.reveal(id), throwsA(isA<NativeFailure>()));
  });

  test(
    'each account QR path calls its own method and takes only its own QR',
    () async {
      final id = List.filled(64, 'a').join();
      final methods = <String>[];
      var carries = false;
      mockCredentialMethods(messenger, channel, (call) async {
        methods.add(call.method);
        expect(call.arguments, {'version': 1, 'id': id});
        return {
          'version': 1,
          'id': id,
          'lifetime': {'kind': 'untimed'},
          'display': Uint8List.fromList(
            utf8.encode(
              jsonEncode({...fixture(), if (carries) 'quantumStorage': true}),
            ),
          ),
        };
      });
      final service = PlatformAccountClient(
        selectedContext: fixtureWalletContext,
        credentialOperations: const TerminalCredentialRunner(),
      );
      final shielded = await service.reveal(id);
      expect(shielded.carriesQuantumStorage, isFalse);
      shielded.close();
      carries = true;
      final withKeys = await service.revealQuantumSafeAccount(id);
      expect(withKeys.carriesQuantumStorage, isTrue);
      withKeys.close();
      // A QR of the other kind is refused on either path.
      await expectLater(service.reveal(id), throwsA(isA<NativeFailure>()));
      carries = false;
      await expectLater(
        service.revealQuantumSafeAccount(id),
        throwsA(isA<NativeFailure>()),
      );
      expect(methods, [
        'revealAccount',
        'revealQuantumSafeAccount',
        'revealAccount',
        'revealQuantumSafeAccount',
      ]);
    },
  );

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
      mockCredentialMethods(messenger, channel, (_) async => value);
      await expectLater(
        PlatformAccountClient(
          selectedContext: fixtureWalletContext,
          credentialOperations: const TerminalCredentialRunner(),
        ).reveal(id),
        throwsA(isA<NativeFailure>()),
      );
    }
  });

  test('cancel requires exact terminal acknowledgement and bounds provider failures', () async {
    final service = PlatformAccountClient(
      selectedContext: fixtureWalletContext,
      credentialOperations: const TerminalCredentialRunner(),
    );
    for (final status in ['closed', 'absent']) {
      mockCredentialMethods(messenger, channel, (call) async {
        expect(call.method, 'cancelAccountReveal');
        expect(call.arguments, {'version': 1, 'id': 'opaque-test-id'});
        return {'version': 1, 'status': status};
      });
      await service.cancel('opaque-test-id');
    }
    mockCredentialMethods(
      messenger,
      channel,
      (_) async => {'version': 1, 'status': 'pending'},
    );
    await expectLater(
      service.cancel('id'),
      throwsA(
        isA<NativeFailure>().having((e) => e.code, 'code', 'account_cleanup'),
      ),
    );
    mockCredentialMethods(
      messenger,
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
