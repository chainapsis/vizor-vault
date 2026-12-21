import 'support/credential_terminal_fixture.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final service = PlatformRetirementClient(
    credentialOperations: const TerminalCredentialRunner(),
  );
  const id = 'abababababababababababababababababababababababababababababababab';
  Matcher fails(String code) =>
      throwsA(isA<NativeFailure>().having((e) => e.code, 'code', code));
  tearDown(() => mockCredentialMethods(messenger, channel, null));

  test(
    'only exact terminal receipts cross the native intent channel',
    () async {
      for (final status in RetirementStatus.values) {
        mockCredentialMethods(messenger, channel, (call) async {
          expect(call.arguments, {'version': 1, 'id': id});
          return {'version': 1, 'id': id, 'status': status.name};
        });
        expect(await service.cancel(id), status);
        if (status == RetirementStatus.absent) {
          await expectLater(
            service.launch(id),
            fails('invalid_retirement_response'),
          );
        } else {
          expect(await service.launch(id), status);
        }
      }
    },
  );

  test('launch refused status is a distinct proved refusal signal', () async {
    mockCredentialMethods(
      messenger,
      channel,
      (_) async => {'version': 1, 'id': id, 'status': 'refused'},
    );
    await expectLater(service.launch(id), fails('retirement_refused'));
    await expectLater(service.cancel(id), fails('invalid_retirement_response'));
  });

  test(
    'mismatched, expanded and ambiguous replies cannot authorize clearing',
    () async {
      for (final reply in [
        null,
        {},
        {'version': 1.0, 'id': id, 'status': 'removed'},
        {'version': 1, 'id': 'ff' * 32, 'status': 'removed'},
        {'version': 1, 'id': id, 'status': true},
        {'version': 1, 'id': id, 'status': 'empty'},
        {'version': 1, 'id': id, 'status': 'removed', 'approved': true},
      ]) {
        mockCredentialMethods(messenger, channel, (_) async => reply);
        await expectLater(
          service.launch(id),
          fails('invalid_retirement_response'),
        );
        await expectLater(
          service.cancel(id),
          fails('invalid_retirement_response'),
        );
      }
    },
  );

  test('invalid ids never dispatch native removal', () async {
    var calls = 0;
    mockCredentialMethods(messenger, channel, (_) async {
      calls++;
      return null;
    });
    for (final value in ['', 'a' * 63, 'A' * 64, 'z' * 64]) {
      await expectLater(service.launch(value), fails('invalid_retirement_id'));
      await expectLater(service.cancel(value), fails('invalid_retirement_id'));
    }
    expect(calls, 0);
  });

  test(
    'stable failure codes preserve cleanup uncertainty without provider text',
    () async {
      for (final code in [
        'vault_storage',
        'vault_busy',
        'vault_inactive',
        'vault_cancelled',
        'vault_unavailable',
        'private-detail',
      ]) {
        mockCredentialMethods(
          messenger,
          channel,
          (_) async =>
              throw PlatformException(code: code, message: 'never disclose'),
        );
        await expectLater(
          service.launch(id),
          fails(
            const {
                  'vault_storage',
                  'vault_busy',
                  'vault_inactive',
                  'vault_cancelled',
                }.contains(code)
                ? code
                : 'retirement_unconfirmed',
          ),
        );
      }
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => throw MissingPluginException(),
      );
      await expectLater(service.cancel(id), fails('retirement_unconfirmed'));
    },
  );
}
