import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/wallet/setup_metadata_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = PlatformSetupMetadataClient(
    expectedNetwork: PresentationNetwork.testnet,
  );

  Matcher fails(String code) =>
      throwsA(isA<NativeFailure>().having((error) => error.code, 'code', code));

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'reads created and restored setup metadata from the native store',
    () async {
      var reply = <String, Object?>{
        'version': 2,
        'network': 1,
        'origin': 'created',
        'month': '2026-10',
        'startKind': 0,
        'startValue': null,
        'effectiveHeight': null,
        'session': '0100000000000000',
      };
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'vaultSetupMetadataRead');
        expect(call.arguments, {'version': 2});
        return reply;
      });

      expect(
        await service.load(),
        isA<VaultSetupMetadata>()
            .having((value) => value.origin, 'origin', VaultSetupOrigin.created)
            .having((value) => value.month, 'month', '2026-10'),
      );
      reply = {...reply, 'origin': 'restored', 'month': '2026-09'};
      expect(
        await service.load(),
        isA<VaultSetupMetadata>()
            .having(
              (value) => value.origin,
              'origin',
              VaultSetupOrigin.restored,
            )
            .having((value) => value.month, 'month', '2026-09'),
      );
    },
  );

  test('hidden metadata is an explicit successful absent value', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'version': 2,
        'network': 1,
        'origin': null,
        'month': null,
        'startKind': null,
        'startValue': null,
        'effectiveHeight': null,
        'session': null,
      },
    );

    expect(await service.load(), isNull);
  });

  test('rejects malformed, partial, and cross-network metadata', () async {
    final valid = <String, Object?>{
      'version': 2,
      'network': 1,
      'origin': 'created',
      'month': '2026-10',
      'startKind': 0,
      'startValue': null,
      'effectiveHeight': null,
      'session': '0100000000000000',
    };
    for (final reply in <Object?>[
      null,
      Map.of(valid)..remove('month'),
      {...valid, 'version': 2.0},
      {...valid, 'origin': 'imported'},
      {...valid, 'month': '2026-1'},
      {...valid, 'month': '2026-13'},
      {...valid, 'generation': 'private'},
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => reply);
      await expectLater(
        service.load(),
        fails('invalid_setup_metadata_response'),
      );
    }
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'version': 2,
        'network': 0,
        'origin': 'created',
        'month': '2026-10',
        'startKind': 0,
        'startValue': null,
        'effectiveHeight': null,
        'session': '0100000000000000',
      },
    );
    await expectLater(service.load(), fails('vault_network_mismatch'));
  });

  test(
    'nullable origin and month do not make a valid v2 response partial',
    () async {
      for (final origin in ['created', null]) {
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => {
            'version': 2,
            'network': 1,
            'origin': origin,
            'month': origin == null ? '2026-10' : null,
            'startKind': 0,
            'startValue': null,
            'effectiveHeight': null,
            'session': '0100000000000000',
          },
        );
        final value = await service.load();
        expect(value, isNotNull);
        expect(value!.origin, origin == null ? null : VaultSetupOrigin.created);
        expect(value.month, origin == null ? '2026-10' : null);
      }
    },
  );

  test(
    'does not convert native storage failure into missing metadata',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) => throw PlatformException(code: 'vault_storage'),
      );
      await expectLater(service.load(), fails('vault_storage'));
    },
  );
}
