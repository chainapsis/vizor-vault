import 'support/wallet_context_fixture.dart';
import 'support/credential_terminal_fixture.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/address_check/native/address_check_client.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final id = 'ab' * 32, handle = 'cd' * 32;
  tearDown(() => mockCredentialMethods(messenger, channel, null));

  test(
    'address custody errors retain only admitted typed diagnostics',
    () async {
      for (final details in <Object?>[
        {
          'version': 1,
          'phase': 'signing-protected-read',
          'reason': 'item-not-found',
          'osStatus': -25300,
        },
        {'version': 1, 'phase': 'private-provider-detail', 'reason': 'missing'},
        {
          'version': 1,
          'phase': 'protected-read',
          'reason': 'missing',
          'private': 1,
        },
        null,
      ]) {
        mockCredentialMethods(messenger, channel, (_) async {
          throw PlatformException(
            code: 'vault_custody_missing',
            details: details,
            message: 'never-forward-provider-text',
          );
        });
        final admitted = NativeSupportDiagnostic.tryParse(details);
        await expectLater(
          PlatformAddressCheckClient(selectedContext: fixtureWalletContext)
              .verify(id, handle),
          throwsA(
            isA<CustodyFault>()
                .having((fault) => fault.code, 'code', 'vault_custody_missing')
                .having(
                  (fault) => fault.diagnostic?.phase,
                  'phase',
                  admitted?.phase,
                )
                .having(
                  (fault) => fault.diagnostic?.osStatus,
                  'status',
                  admitted?.osStatus,
                ),
          ),
        );
      }
    },
  );

  List<Future<Object?> Function()> protectedActions() {
    return [
      () => PlatformAccountClient(
        selectedContext: fixtureWalletContext,
        credentialOperations: const TerminalCredentialRunner(),
      ).reveal(id),
      () => PlatformPhraseViewClient(
        credentialOperations: const TerminalCredentialRunner(),
      ).launch(id),
      () =>
          PlatformAddressCheckClient(selectedContext: fixtureWalletContext)
              .verify(id, handle),
    ];
  }

  test(
    'only exact protected-storage codes enter the typed custody domain',
    () async {
      for (final (code, kind) in [
        ('vault_custody_missing', CustodyFaultKind.missing),
        ('vault_custody_corrupt', CustodyFaultKind.corrupt),
      ]) {
        mockCredentialMethods(messenger, channel, (_) async {
          throw PlatformException(
            code: code,
            message: 'provider-private-detail',
          );
        });
        for (final action in protectedActions()) {
          await expectLater(
            action(),
            throwsA(
              isA<CustodyFault>().having((fault) => fault.kind, 'kind', kind),
            ),
          );
        }
      }
    },
  );

  test(
    'draft, operation and lookalike errors never classify a stored key fault',
    () async {
      for (final code in [
        'vault_missing',
        'vault_corrupt',
        'vault_native',
        'vault_denied',
        'vault_custody_corrupt_extra',
        'vault_custody_missing\n',
        'private-provider-code',
      ]) {
        mockCredentialMethods(messenger, channel, (_) async {
          throw PlatformException(
            code: code,
            message: 'provider-private-detail',
          );
        });
        for (final action in protectedActions()) {
          await expectLater(
            action(),
            throwsA(
              isA<NativeFailure>().having(
                (failure) => failure is CustodyFault,
                'custody classification',
                false,
              ),
            ),
          );
        }
      }
    },
  );
}
