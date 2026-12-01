import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const id = 'abababababababababababababababababababababababababababababababab';
  Matcher fails(String code) =>
      throwsA(isA<NativeFailure>().having((e) => e.code, 'code', code));
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'only operation IDs and fixed outcomes cross the passphrase channel',
    () async {
      for (final outcome in PassphraseOutcome.values) {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'launchPassphraseWallet');
          expect(call.arguments, {'version': 1, 'id': id});
          return {'version': 1, 'id': id, 'status': outcome.name};
        });
        expect(await PlatformPassphraseClient().launch(id), outcome);
      }
      for (final method in [
        'cancelPassphraseWallet',
        'closePassphraseWallet',
      ]) {
        for (final status in ['closed', 'absent']) {
          messenger.setMockMethodCallHandler(channel, (call) async {
            expect(call.method, method);
            expect(call.arguments, {'version': 1, 'id': id});
            return {'version': 1, 'id': id, 'status': status};
          });
          if (method == 'cancelPassphraseWallet') {
            await PlatformPassphraseClient().cancel(id);
          } else {
            await PlatformPassphraseClient().close(id);
          }
        }
      }
    },
  );

  test('context status exposes only one of three fixed kinds', () async {
    for (final kind in WalletContextKind.values) {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'passphraseWalletStatus');
        expect(call.arguments, {'version': 1});
        return {'version': 1, 'kind': kind.name};
      });
      expect(await PlatformPassphraseClient().context(), kind);
    }
  });

  test(
    'malformed, expanded and mismatched results never authorize success',
    () async {
      for (final reply in [
        null,
        {},
        {'version': 1.0, 'id': id, 'status': 'opened'},
        {'version': 1, 'id': 'ff' * 32, 'status': 'opened'},
        {'version': 1, 'id': id, 'status': 'ready'},
        {
          'version': 1,
          'id': id,
          'status': 'opened',
          'passphrase': 'synthetic-only',
        },
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => reply);
        await expectLater(
          PlatformPassphraseClient().launch(id),
          fails('invalid_passphrase_result'),
        );
        await expectLater(
          PlatformPassphraseClient().cancel(id),
          fails('vault_storage'),
        );
        await expectLater(
          PlatformPassphraseClient().close(id),
          fails('vault_storage'),
        );
      }
      for (final reply in [
        null,
        {},
        {'version': 1.0, 'kind': 'base'},
        {'version': 1, 'kind': 'ready'},
        {'version': 1, 'kind': 'passphrase', 'fingerprint': 'synthetic-only'},
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => reply);
        await expectLater(
          PlatformPassphraseClient().context(),
          fails('invalid_passphrase_result'),
        );
      }
    },
  );

  test('invalid IDs fail before invoking any channel method', () async {
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (_) async {
      calls++;
      return null;
    });
    for (final bad in ['', 'a' * 63, 'A' * 64, 'z' * 64]) {
      final service = PlatformPassphraseClient();
      await expectLater(service.launch(bad), fails('invalid_passphrase_id'));
      await expectLater(service.cancel(bad), fails('invalid_passphrase_id'));
      await expectLater(service.close(bad), fails('invalid_passphrase_id'));
    }
    expect(calls, 0);
  });

  test(
    'provider details and missing handlers cannot become a cleanup proof',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(
          code: 'private-input',
          message: 'never forward this',
        ),
      );
      final service = PlatformPassphraseClient();
      await expectLater(service.launch(id), fails('passphrase_unavailable'));
      await expectLater(service.context(), fails('passphrase_unavailable'));
      await expectLater(service.cancel(id), fails('vault_storage'));
      await expectLater(service.close(id), fails('vault_storage'));
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw MissingPluginException(),
      );
      await expectLater(service.launch(id), fails('passphrase_not_supported'));
    },
  );
}
