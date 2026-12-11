import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/account_avatar_fakes.dart';
import 'support/account_name_fakes.dart';
import 'support/credential_terminal_fixture.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';

Future<void> _finish(WidgetTester tester, Future<void> operation) async {
  await tester.pumpAndSettle();
  await operation;
  await tester.pumpAndSettle();
}

void _expectPromptNames(AppController app) {
  for (final flow in [
    CredentialFlow.account,
    CredentialFlow.signing,
    CredentialFlow.change,
  ]) {
    expect(
      app.credentialContext(flow).vault?.name,
      'Custom',
      reason: flow.name,
    );
  }
}

void main() {
  for (final biometrics in [true, false]) {
    final action = biometrics
        ? 'biometric toggle'
        : 'PIN change with biometric on';
    for (final resumeFirst in [true, false]) {
      testWidgets(
        'OS sheet $action preserves prompt names resumeFirst=$resumeFirst',
        (tester) async {
          final vault = MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          );
          const channel = MethodChannel('com.keplr.vizor.vault/native');
          final messenger =
              TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
          mockCredentialMethods(
            messenger,
            channel,
            (call) async => switch (call.method) {
              'networkState' => {
                'version': 1,
                'network': 1,
                'epoch': signerNetworkState.epoch + 1,
              },
              'walletSelectionSession' => {
                'version': 1,
                'session': '0100000000000000',
              },
              'selectedWalletSummary' => {
                'version': 2,
                'number': 1,
                'count': 1,
              },
              _ => throw MissingPluginException(call.method),
            },
          );
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
          await verifyNativeSignerNetwork();
          final signer = VaultController(CustodyObservationNative());
          final app = AppController(
            signer,
            credentialOperations: const TerminalCredentialRunner(),
            vaultService: vault,
            passphraseService: PassphraseFake()..sessions = vault.sessions,
            accountDisplayNameStore: EditorStore()
              ..stored = AccountDisplayName.fromLocalInput('Custom'),
            accountAvatarStore: MemoryAvatarStore(),
          );
          addTearDown(() {
            app.dispose();
            signer.dispose();
          });
          vault.unlockSettings = const VaultUnlockSettings(
            usesPassword: false,
            biometricName: 'Face ID',
            biometricEnabled: true,
            biometricAvailable: true,
          );
          await app.refreshInventory();
          await tester.pumpAndSettle();
          app.selectSection(AppSection.settings);
          _expectPromptNames(app);
          final released = Completer<void>();
          var calls = 0;
          vault.onConfigureBiometrics = () {
            calls++;
            return released.future;
          };
          vault.onChangePasscode = (_) async {
            expect(vault.unlockSettings.biometricEnabled, isTrue);
            calls++;
            await released.future;
            return PasscodeChangeOutcome.changed;
          };
          final operation = biometrics
              ? app.configureVaultBiometrics(biometricName: 'Face ID')
              : app.changeVaultCredential();
          await tester.pump();
          expect(calls, 1);
          app.onLifecycle(AppLifecycleState.inactive);
          await tester.pump();
          expect(
            app.hasViewingContext,
            isTrue,
            reason: 'Host visibility cannot close the native context',
          );
          if (resumeFirst) {
            app.onLifecycle(AppLifecycleState.resumed);
            await tester.pump();
            // Transient OS sheets retain the same verified name; no inventory replay.
            expect(app.accountNameAvailable, isTrue);
            released.complete();
          } else {
            released.complete();
            await _finish(tester, operation);
            app.onLifecycle(AppLifecycleState.resumed);
          }
          await _finish(tester, operation);
          expect(app.stage, AppStage.shell);
          _expectPromptNames(app);
          expect(app.accountNameAvailable, isTrue);
        },
      );
    }
  }
}
