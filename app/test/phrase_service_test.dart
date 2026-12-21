import 'support/credential_terminal_fixture.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const id = 'abababababababababababababababababababababababababababababababab';
  Matcher fails(String code) =>
      throwsA(isA<NativeFailure>().having((value) => value.code, 'code', code));
  tearDown(() => mockCredentialMethods(messenger, channel, null));

  test('an exact cancelled purpose result stays a cancellation', () async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => {
        'version': 1,
        'operation': (call.arguments as Map)['operation'],
        'next': 'done',
        'result': {
          'outcome': 'cancelled',
          'selectionSession': null,
          'biometricEnrollmentRetired': false,
          'value': {'version': 1, 'id': id, 'status': 'cancelled'},
        },
      },
    );
    expect(
      await PlatformPhraseViewClient(
        credentialOperations: const TerminalCredentialRunner(),
      ).launch(id),
      PhraseOutcome.cancelled,
    );
  });
  test(
    'phrase authentication returns only exact word-free read authorization',
    () async {
      for (final outcome in [PhraseOutcome.readAuthorized]) {
        mockCredentialMethods(messenger, channel, (call) async {
          expect(call.method, 'launchPhraseView');
          expect(call.arguments, {'version': 1, 'id': id});
          return {'version': 1, 'id': id, 'status': outcome.name};
        });
        expect(
          await PlatformPhraseViewClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).launch(id),
          outcome,
        );
      }
      for (final status in ['closed', 'absent']) {
        mockCredentialMethods(messenger, channel, (call) async {
          expect(call.method, 'cancelPhraseView');
          expect(call.arguments, {'version': 1, 'id': id});
          return {'version': 1, 'id': id, 'status': status};
        });
        await PlatformPhraseViewClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).cancel(id);
      }
    },
  );

  test(
    'expanded secret-shaped or mismatched replies never become success',
    () async {
      for (final reply in [
        null,
        {},
        {'version': 1.0, 'id': id, 'status': 'closed'},
        {'version': 1, 'id': 'ff' * 32, 'status': 'closed'},
        {'version': 1, 'id': id, 'status': 'ready'},
        {
          'version': 1,
          'id': id,
          'status': 'closed',
          'words': [1],
        },
      ]) {
        mockCredentialMethods(messenger, channel, (_) async => reply);
        await expectLater(
          PlatformPhraseViewClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).launch(id),
          fails('invalid_phrase_result'),
        );
        await expectLater(
          PlatformPhraseViewClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).cancel(id),
          fails('vault_storage'),
        );
      }
    },
  );

  test('invalid ids are rejected before native launch', () async {
    var calls = 0;
    mockCredentialMethods(messenger, channel, (_) async {
      calls++;
      return null;
    });
    for (final bad in ['', 'a' * 63, 'A' * 64, 'z' * 64]) {
      await expectLater(
        PlatformPhraseViewClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).launch(bad),
        fails('invalid_phrase_id'),
      );
    }
    expect(calls, 0);
  });

  test(
    'unknown provider details cannot become product copy or an absence proof',
    () async {
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => throw PlatformException(
          code: 'private-detail',
          message: 'never forward this',
        ),
      );
      await expectLater(
        PlatformPhraseViewClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).launch(id),
        fails('phrase_unavailable'),
      );
      await expectLater(
        PlatformPhraseViewClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).cancel(id),
        fails('vault_storage'),
      );
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => throw MissingPluginException(),
      );
      await expectLater(
        PlatformPhraseViewClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).launch(id),
        fails('vault_unavailable'),
      );
    },
  );

  test(
    'phrase viewing preserves the stable interruption and capture reasons',
    () async {
      for (final code in const [
        'vault_phrase_interrupted',
        'vault_screen_capture_active',
        'vault_recovery_screenshot_exposure',
      ]) {
        mockCredentialMethods(
          messenger,
          channel,
          (_) async => throw PlatformException(code: code),
        );
        await expectLater(
          PlatformPhraseViewClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).launch(id),
          fails(code),
        );
      }
    },
  );

  test(
    'fixed diagnostics stay attached to normalized phrase failures',
    () async {
      for (final entry in {
        'vault_cancelled': 'vault_cancelled',
        'private-provider-code': 'phrase_unavailable',
      }.entries) {
        mockCredentialMethods(
          messenger,
          channel,
          (_) async => throw PlatformException(
            code: entry.key,
            message: 'provider-private body',
            details: {
              'version': 1,
              'phase': 'protected-postcheck',
              'reason': 'viewing-internal',
            },
          ),
        );
        try {
          await PlatformPhraseViewClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).launch(id);
          fail('launch should fail');
        } on NativeFailure catch (failure) {
          expect(failure.code, entry.value);
          expect(
            failure.diagnostic?.phase,
            entry.key == 'vault_cancelled' ? 'protected-postcheck' : null,
          );
          expect(
            failure.diagnostic?.reason,
            entry.key == 'vault_cancelled' ? 'viewing-internal' : null,
          );
        }
      }

      mockCredentialMethods(
        messenger,
        channel,
        (_) async => throw PlatformException(
          code: 'vault_custody_missing',
          details: {
            'version': 1,
            'phase': 'protected-payload',
            'reason': 'missing',
          },
        ),
      );
      try {
        await PlatformPhraseViewClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).launch(id);
        fail('launch should fail');
      } on CustodyFault catch (failure) {
        expect(failure.kind, CustodyFaultKind.missing);
        expect(failure.diagnostic?.phase, 'protected-payload');
        expect(failure.diagnostic?.reason, 'missing');
      }
    },
  );

  test(
    'malformed diagnostic details are discarded without changing the error',
    () async {
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => throw PlatformException(
          code: 'vault_cancelled',
          message: 'provider-private body',
          details: {
            'version': 1,
            'phase': 'inventory',
            'reason': 'cancelled',
            'body': 'provider-private body',
          },
        ),
      );
      try {
        await PlatformPhraseViewClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).launch(id);
        fail('launch should fail');
      } on NativeFailure catch (failure) {
        expect(failure.code, 'vault_cancelled');
        expect(failure.diagnostic, isNull);
      }
    },
  );
}
