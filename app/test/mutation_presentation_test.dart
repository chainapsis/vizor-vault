import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';

import 'support/credential_operation_actor.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';

Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final flow in [
    CredentialFlow.change,
    CredentialFlow.biometricRemoval,
    CredentialFlow.signingPolicy,
    CredentialFlow.removal,
  ]) {
    for (final end in ['ready', 'inactive', 'failure']) {
      test(
        '${flow.name} retains cleared paint through $end purpose and readback',
        () async {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          final native = CredentialOperationActor()
            ..terminal = const CredentialResult(
              CredentialOutcome.completed,
              '0100000000000000',
              false,
              null,
            );
          late AppController app;
          final credentials = CredentialRouteController(
            native,
            contextFor: (flow) => app.credentialContext(flow),
          );
          final vault = MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          );
          final retirement = RecordingRetirementService();
          final signer = VaultController(CustodyObservationNative());
          app = AppController(
            signer,
            vaultService: vault,

            passphraseService: PassphraseFake(sessions: vault.sessions),
            retirementService: retirement,
            networkService: RemovalNetworkService(),
            credentialOperations: credentials,
          );
          final purpose = Completer<void>();
          final painted = Completer<void>();
          final operation = 'd' * 64;
          Future<void> authorized() async {
            await credentials.run(
              operation,
              flow,
              () async => native.need(
                operation,
                purpose: flow == CredentialFlow.change
                    ? CredentialPurpose.current
                    : flow == CredentialFlow.removal
                    ? CredentialPurpose.delete
                    : CredentialPurpose.authorize,
              ),
            );
            await purpose.future;
          }

          vault.onChangePasscode = (_) async {
            await authorized();
            return PasscodeChangeOutcome.changed;
          };
          vault.onConfigureBiometrics = authorized;
          vault.onConfigureSigningSettings = (_) async {
            await authorized();
            return VaultSigningConfigurationOutcome.configured;
          };
          retirement.onLaunch = (_) async {
            await authorized();
            return RetirementStatus.removed;
          };
          addTearDown(() async {
            credentials.dispose();
            app.dispose();
            signer.dispose();
            if (!purpose.isCompleted) purpose.complete();
            if (!painted.isCompleted) painted.complete();
            await flush();
            await native.dispose();
          });
          await app.refreshInventory();
          app.selectSection(AppSection.settings);
          Future<void> running;
          switch (flow) {
            case CredentialFlow.change:
              running = app.changeVaultCredential(
                resultPresentation: painted.future,
              );
            case CredentialFlow.biometricRemoval:
              running = app.configureVaultBiometrics(
                resultPresentation: painted.future,
              );
            case CredentialFlow.signingPolicy:
              running = app
                  .configureVaultSigningSettings(
                    VaultSigningPolicy.credentialThenBiometrics,
                    resultPresentation: painted.future,
                  )
                  .then((_) {});
            case CredentialFlow.removal:
              app.openRetirement();
              running = app.launchRetirement();
            default:
              throw StateError('Unsupported fixture');
          }
          if (flow == CredentialFlow.signingPolicy && end == 'failure') {
            running = running.catchError((Object error) {
              expect(error, isA<NativeFailure>());
            });
          }
          await flush();
          expect(credentials.inputEnabled, isTrue);
          await credentials.submit(
            SecretPayload.pin(Uint8List.fromList([49, 50, 51, 52, 53, 54])),
          );
          await flush();
          final frame = credentials.frame;
          expect(frame, isNotNull);
          expect(credentials.phase, CredentialRoutePhase.checking);
          expect(credentials.inputEnabled, isFalse);
          if (end == 'inactive') {
            app.onLifecycle(AppLifecycleState.inactive);
            credentials.setForeground(false);
            expect(credentials.showsCheckingCover, isTrue);
          }
          if (end == 'failure') {
            purpose.completeError(const NativeFailure('vault_expired'));
          } else {
            purpose.complete();
          }
          await flush();
          if (end == 'inactive') {
            expect(credentials.showsCheckingCover, isTrue);
            expect(credentials.inputEnabled, isFalse);
            app.onLifecycle(AppLifecycleState.resumed);
            credentials.setForeground(true);
          }
          await running;
          if (flow != CredentialFlow.removal) {
            // Existing native settlement must not wait for a local UI promise.
            expect(app.busy, isFalse);
            expect(credentials.phase, CredentialRoutePhase.checking);
            expect(credentials.frame, same(frame));
            painted.complete();
          } else if (end != 'failure') {
            expect(app.stage, AppStage.walletRemoved);
          }
          await flush();
          expect(credentials.phase, CredentialRoutePhase.absent);
          expect(credentials.frame, isNull);
          expect(credentials.showsCheckingCover, isFalse);
          expect(native.comparisons, 1);
          expect(native.readyCalls, isEmpty);
        },
      );
    }
  }
}
