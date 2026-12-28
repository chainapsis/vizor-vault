import 'support/credential_terminal_fixture.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => mockCredentialMethods(messenger, channel, null));

  Matcher fails(String code) => throwsA(
    isA<NativeFailure>().having((failure) => failure.code, 'code', code),
  );

  final reply = <String, Object>{
    'version': 1,
    'method': 'pin',
    'biometricName': 'Face ID',
    'biometricEnabled': true,
    'biometricAvailable': true,
    'policy': 'credential',
  };

  test(
    'signing settings reads no request data and both native choices',
    () async {
      for (final method in ['pin', 'password']) {
        for (final name in [
          'Face ID',
          'Touch ID',
          'Optic ID',
          'Fingerprint',
          'Biometrics',
        ]) {
          for (final policy in VaultSigningPolicy.values) {
            mockCredentialMethods(messenger, channel, (call) async {
              expect(call.method, 'readVaultSigningSettings');
              expect(call.arguments, isNull);
              return {
                ...reply,
                'method': method,
                'biometricName': name,
                'biometricAvailable': false,
                'policy': policy.name,
              };
            });
            final settings = await PlatformVaultClient(
              credentialOperations: const TerminalCredentialRunner(),
            ).readSigningSettings();
            expect(
              settings.credentialLabel,
              method == 'pin' ? 'PIN' : 'Password',
            );
            expect(settings.biometricName, name);
            expect(settings.biometricEnabled, isTrue);
            expect(settings.biometricAvailable, isFalse);
            expect(settings.policy, policy);
          }
        }
      }
    },
  );

  test('malformed or missing signing policy never becomes a default', () async {
    for (final invalid in <Object?>[
      null,
      [],
      for (final key in reply.keys) {...reply}..remove(key),
      {...reply, 'version': 1.0},
      {...reply, 'version': 2},
      {...reply, 'method': 'biometric'},
      {...reply, 'biometricName': 'Unknown'},
      {...reply, 'biometricEnabled': 1},
      {...reply, 'biometricAvailable': null},
      {...reply, 'policy': 'credential_then_biometric'},
      {...reply, 'policy': 'biometric'},
      {...reply, 'policy': null},
      {...reply, 'walletId': 'synthetic-private-identity'},
    ]) {
      mockCredentialMethods(messenger, channel, (_) async => invalid);
      await expectLater(
        PlatformVaultClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).readSigningSettings(),
        fails('invalid_vault_signing_settings'),
      );
    }
  });

  test(
    'configuration sends only the exact version and native policy',
    () async {
      for (final policy in VaultSigningPolicy.values) {
        for (final outcome in VaultSigningConfigurationOutcome.values) {
          mockCredentialMethods(messenger, channel, (call) async {
            expect(call.method, 'configureVaultSigningSettings');
            expect(call.arguments, {'version': 1, 'policy': policy.name});
            return {'version': 1, 'status': outcome.name};
          });
          expect(
            await PlatformVaultClient(
              credentialOperations: const TerminalCredentialRunner(),
            ).configureSigningSettings(policy),
            outcome,
          );
        }
      }
    },
  );

  test('configuration requires an exact terminal status map', () async {
    for (final invalid in <Object?>[
      null,
      [],
      {'version': 1},
      {'status': 'configured'},
      {'version': 1.0, 'status': 'configured'},
      {'version': 2, 'status': 'configured'},
      {'version': 1, 'status': 'pending'},
      {'version': 1, 'status': true},
      {'version': 1, 'status': 'configured', 'policy': 'credential'},
    ]) {
      mockCredentialMethods(messenger, channel, (_) async => invalid);
      await expectLater(
        PlatformVaultClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).configureSigningSettings(VaultSigningPolicy.credential),
        fails(
          invalid is List
              ? 'vault_unavailable'
              : 'invalid_vault_signing_configuration_result',
        ),
      );
    }
  });

  test(
    'native cancellation and faults retain the existing failure domain',
    () async {
      for (final code in ['vault_cancelled', 'vault_denied', 'vault_storage']) {
        mockCredentialMethods(messenger, channel, (_) async {
          throw PlatformException(code: code);
        });
        await expectLater(
          PlatformVaultClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).readSigningSettings(),
          fails(code),
        );
        await expectLater(
          PlatformVaultClient(
            credentialOperations: const TerminalCredentialRunner(),
          ).configureSigningSettings(VaultSigningPolicy.credential),
          fails(code),
        );
      }
    },
  );
}
