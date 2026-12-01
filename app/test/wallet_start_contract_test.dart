import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/wallet/setup_metadata_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';

import 'account_service_test.dart' show fixture;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var networkEpoch = 20;
  Future<void> network(int value) async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {'version': 1, 'network': value, 'epoch': ++networkEpoch},
    );
    await verifyNativeSignerNetwork();
    messenger.setMockMethodCallHandler(channel, null);
  }

  tearDown(() async {
    messenger.setMockMethodCallHandler(channel, null);
    await network(1);
  });
  test(
    'v2 wallet start metadata uses an exact selection and resolved height',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.arguments, {'version': 2});
        return {
          'version': 2,
          'network': 0,
          'origin': 'restored',
          'month': '2026-11',
          'startKind': 1,
          'startValue': 202205,
          'effectiveHeight': 1643200,
          'session': '0100000000000000',
        };
      });
      final value = await PlatformSetupMetadataClient(
        expectedNetwork: PresentationNetwork.mainnet,
      ).load();
      expect(value, isNotNull);
      expect(value!.origin, VaultSetupOrigin.restored);
    },
  );
  test(
    'account v2 display receipt accepts only the actual optional wire height',
    () {
      final source = fixture()
        ..['protocolVersion'] = 2
        ..['walletStartHeight'] = kSignerNetwork == 'mainnet' ? 1643200 : null;
      final display = AccountDisplay.fromNative(
        source,
        lifetime: const UntimedQrLifetime(),
      );
      expect(
        display.walletStartHeight,
        kSignerNetwork == 'mainnet' ? 1643200 : null,
      );
      display.close();
    },
  );
  test('metadata rejects malformed and incompatible starts without guessing unknown', () async {
    final source = <String, Object?>{
      'version': 2,
      'network': 0,
      'origin': 'restored',
      'month': '2026-11',
      'startKind': 1,
      'startValue': 202205,
      'effectiveHeight': 1643200,
      'session': '0100000000000000',
    };
    final mutations = <Map<String, Object?>>[
      {'version': 1},
      {'version': 2.0},
      {'startKind': 3},
      {'startKind': 1.0},
      {'startValue': 202613},
      {'startValue': 202612},
      {'startValue': 201809},
      {'origin': 'created'},
      {'session': '0000000000000000'},
      {'session': null},
      {'session': '010000000000000g'},
      {'effectiveHeight': 0},
      {'effectiveHeight': 4294967296},
      {'startValue': null},
      {'month': '2026-13'},
      {'startKind': 0, 'startValue': 0},
      {'startKind': 2, 'startValue': 419200, 'effectiveHeight': 419201},
      {'network': 1},
    ];
    for (final mutation in mutations) {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {...source, ...mutation},
      );
      await expectLater(
        PlatformSetupMetadataClient(
          expectedNetwork: PresentationNetwork.mainnet,
        ).load(),
        throwsA(isA<NativeFailure>()),
      );
    }
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {...source, 'extra': null},
    );
    await expectLater(
      PlatformSetupMetadataClient(expectedNetwork: PresentationNetwork.mainnet)
          .load(),
      throwsA(isA<NativeFailure>()),
    );
  });
  test(
    'v2 keeps historical unknown distinct from hidden and transport failure',
    () async {
      var source = <String, Object?>{
        'version': 2,
        'network': 0,
        'origin': null,
        'month': null,
        'startKind': 0,
        'startValue': null,
        'effectiveHeight': null,
        'session': '0100000000000000',
      };
      messenger.setMockMethodCallHandler(channel, (_) async => source);
      final service = PlatformSetupMetadataClient(
        expectedNetwork: PresentationNetwork.mainnet,
      );
      final historical = await service.load();
      expect(historical, isNotNull);
      expect(historical!.origin, isNull);
      expect(historical.startKind, VaultWalletStartKind.none);
      source = {...source, 'startKind': null, 'session': null};
      expect(await service.load(), isNull);
      messenger.setMockMethodCallHandler(
        channel,
        (_) => throw PlatformException(code: 'vault_storage'),
      );
      await expectLater(service.load(), throwsA(isA<NativeFailure>()));
    },
  );
  test(
    'actual QR height is a strict bounded integer and never a Testnet hint',
    () {
      for (final value in [0, 419199, 4294967296, 419200.0, '419200']) {
        final source = fixture()..['walletStartHeight'] = value;
        expect(
          () => AccountDisplay.fromNative(
            source,
            lifetime: const UntimedQrLifetime(),
          ),
          throwsA(isA<NativeFailure>()),
        );
      }
      final source = fixture()..['protocolVersion'] = 1;
      expect(
        () => AccountDisplay.fromNative(
          source,
          lifetime: const UntimedQrLifetime(),
        ),
        throwsA(isA<NativeFailure>()),
      );
    },
  );
  test(
    'Testnet rejects a valid height even when its network matches',
    () async {
      await network(2);
      final source = fixture()..['walletStartHeight'] = 419200;
      expect(
        () => AccountDisplay.fromNative(
          source,
          lifetime: const UntimedQrLifetime(),
        ),
        throwsA(
          isA<NativeFailure>().having(
            (v) => v.code,
            'code',
            'invalid_account_display',
          ),
        ),
      );
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'version': 2,
          'network': 1,
          'origin': 'restored',
          'month': '2026-11',
          'startKind': 2,
          'startValue': 419200,
          'effectiveHeight': 419200,
          'session': '0100000000000000',
        },
      );
      await expectLater(
        PlatformSetupMetadataClient(
          expectedNetwork: PresentationNetwork.testnet,
        ).load(),
        throwsA(
          isA<NativeFailure>().having(
            (v) => v.code,
            'code',
            'invalid_setup_metadata_response',
          ),
        ),
      );
    },
  );

  test(
    'an account receipt must explicitly include nullable walletStartHeight',
    () {
      final source = fixture()..remove('walletStartHeight');
      expect(
        () => AccountDisplay.fromNative(
          source,
          lifetime: const UntimedQrLifetime(),
        ),
        throwsA(
          isA<NativeFailure>().having(
            (v) => v.code,
            'code',
            'invalid_account_display',
          ),
        ),
      );
    },
  );
}
