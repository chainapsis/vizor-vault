import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/setup_metadata_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = PlatformSetupMetadataService(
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

  test('missing historical metadata is an explicit unknown value', () async {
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
    for (final reply in <Object?>[
      null,
      {'version': 2.0, 'network': 1, 'origin': 'created', 'month': '2026-10'},
      {'version': 2, 'network': 1, 'origin': 'created', 'month': null},
      {'version': 2, 'network': 1, 'origin': null, 'month': '2026-10'},
      {'version': 2, 'network': 1, 'origin': 'imported', 'month': '2026-10'},
      {'version': 2, 'network': 1, 'origin': 'created', 'month': '2026-1'},
      {'version': 2, 'network': 1, 'origin': 'created', 'month': '2026-13'},
      {
        'version': 2,
        'network': 1,
        'origin': 'created',
        'month': '2026-10',
        'generation': 'private',
      },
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
