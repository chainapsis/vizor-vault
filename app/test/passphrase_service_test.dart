import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/state/passphrase_account_route_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  const codec = StandardMethodCodec();
  const id = 'abababababababababababababababababababababababababababababababab';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late PassphraseAccountRouteController route;
  late PlatformPassphraseClient service;
  Matcher fails(String code) =>
      throwsA(isA<NativeFailure>().having((e) => e.code, 'code', code));
  setUp(() {
    route = PassphraseAccountRouteController();
    service = PlatformPassphraseClient(route);
  });
  tearDown(() {
    route.dispose();
    messenger.setMockMethodCallHandler(channel, null);
    messenger.setMockMessageHandler(credentialChannelName, null);
  });

  test('launch uses Flutter admission and retained native terminal', () async {
    for (final outcome in PassphraseOutcome.values) {
      messenger.setMockMessageHandler(credentialChannelName, (packet) async {
        final call = codec.decodeMethodCall(packet!);
        expect(call.arguments, {'version': 1, 'id': id});
        return codec.encodeSuccessEnvelope(
          call.method == 'passphraseAccount.begin'
              ? {
                  'version': 1,
                  'id': id,
                  'status': 'input',
                  'token': Uint8List.fromList(List.filled(32, 1)),
                  'feedback': 'none',
                }
              : {'version': 1, 'id': id, 'status': outcome.name},
        );
      });
      final launched = service.launch(id);
      expect(route.inputEnabled, isFalse);
      route.admit();
      expect(await launched, outcome);
      expect(route.presented, isTrue);
      route.release();
    }
  });

  test(
    'cancel uses secret transport and requires closed cleanup proof',
    () async {
      for (final status in ['closed', 'absent']) {
        messenger.setMockMessageHandler(credentialChannelName, (packet) async {
          final call = codec.decodeMethodCall(packet!);
          expect(call.method, 'passphraseAccount.cancel');
          expect(call.arguments, {'version': 1, 'id': id});
          return codec.encodeSuccessEnvelope({
            'version': 1,
            'id': id,
            'status': status,
          });
        });
        await service.cancel(id);
      }
    },
  );

  test(
    'close selected hidden context keeps its exact native operation',
    () async {
      for (final status in ['closed', 'absent']) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'closePassphraseWallet');
          expect(call.arguments, {'version': 1, 'id': id});
          return {'version': 1, 'id': id, 'status': status};
        });
        await service.close(id);
      }
    },
  );

  test(
    'only the exact pre-admission busy refusal of a close is retryable',
    () async {
      for (final (code, expected) in [
        ('vault_busy', 'vault_busy'),
        ('busy', 'vault_storage'),
        ('vault_inactive', 'vault_storage'),
        ('vault_cancelled', 'vault_storage'),
        ('vault_storage', 'vault_storage'),
        ('vault_native_status', 'vault_storage'),
      ]) {
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => throw PlatformException(code: code),
        );
        await expectLater(service.close(id), fails(expected), reason: code);
      }
    },
  );

  test(
    'malformed expanded and mismatched replies never authorize success',
    () async {
      for (final reply in [
        null,
        {},
        {'version': 1.0, 'id': id, 'status': 'opened'},
        {'version': 1, 'id': 'ff' * 32, 'status': 'opened'},
        {'version': 1, 'id': id, 'status': 'ready'},
        {'version': 1, 'id': id, 'status': 'opened', 'unexpected': true},
      ]) {
        messenger.setMockMessageHandler(
          credentialChannelName,
          (_) async => codec.encodeSuccessEnvelope(reply),
        );
        await expectLater(service.awaitOpened(id), fails('vault_storage'));
        await expectLater(service.cancel(id), fails('vault_storage'));
        messenger.setMockMethodCallHandler(channel, (_) async => reply);
        await expectLater(service.close(id), fails('vault_storage'));
      }
    },
  );

  test('invalid IDs invoke neither transport', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      return null;
    });
    messenger.setMockMessageHandler(credentialChannelName, (_) async {
      calls++;
      return null;
    });
    for (final bad in ['', 'a' * 63, 'A' * 64, 'z' * 64]) {
      await expectLater(service.launch(bad), fails('invalid_passphrase_id'));
      await expectLater(service.cancel(bad), fails('invalid_passphrase_id'));
      await expectLater(service.close(bad), fails('invalid_passphrase_id'));
    }
    expect(calls, 0);
  });

  test(
    'native error envelopes cannot prove cleanup or expose provider details',
    () async {
      messenger.setMockMessageHandler(
        credentialChannelName,
        (_) async => codec.encodeErrorEnvelope(
          code: 'untrusted-detail',
          message: 'public failure fixture',
          details: {'unexpected': true},
        ),
      );
      await expectLater(service.begin(id), throwsA(isA<CredentialFailure>()));
      await expectLater(service.cancel(id), throwsA(isA<CredentialFailure>()));
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'untrusted-detail'),
      );
      await expectLater(service.close(id), fails('vault_storage'));
    },
  );
}
