import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'retirement_controller_test.dart' show RetirementRig, settle;

const _credential = VaultSigningSettings(
  usesPassword: false,
  biometricName: 'Face ID',
  biometricEnabled: true,
  biometricAvailable: true,
  policy: VaultSigningPolicy.credential,
);
const _biometric = VaultSigningSettings(
  usesPassword: true,
  biometricName: 'Touch ID',
  biometricEnabled: true,
  biometricAvailable: true,
  policy: VaultSigningPolicy.credentialThenBiometrics,
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<RetirementRig> opened() async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    rig.vault.signingSettings = _credential;
    await rig.app.refreshInventory();
    rig.app.selectSection(AppSection.settings);
    return rig;
  }

  for (final outcome in VaultSigningConfigurationOutcome.values) {
    test(
      '$outcome reloads native settings without selecting the request',
      () async {
        final rig = await opened();
        rig.vault.onConfigureSigningSettings = (_) async => outcome;
        final settings = await rig.app.configureVaultSigningSettings(
          VaultSigningPolicy.credentialThenBiometrics,
        );
        expect(settings, same(_credential));
        expect(rig.vault.signingSettingsReads, 1);
        expect(rig.vault.signingSettingsChanges, [
          VaultSigningPolicy.credentialThenBiometrics,
        ]);
        expect(rig.app.busy, isFalse);
        expect(rig.app.nativePresentationCovered, isFalse);
      },
    );
  }

  test(
    'configured returns only authoritative credential and policy metadata',
    () async {
      final rig = await opened();
      rig.vault.onConfigureSigningSettings = (_) async {
        rig.vault.signingSettings = _biometric;
        return VaultSigningConfigurationOutcome.configured;
      };
      expect(
        await rig.app.configureVaultSigningSettings(
          VaultSigningPolicy.credentialThenBiometrics,
        ),
        same(_biometric),
      );
    },
  );

  test(
    'native owner blocks duplicate changes and presentation reads',
    () async {
      final rig = await opened();
      final pending = Completer<VaultSigningConfigurationOutcome>();
      rig.vault.onConfigureSigningSettings = (_) => pending.future;
      final first = rig.app.configureVaultSigningSettings(
        VaultSigningPolicy.credentialThenBiometrics,
      );
      expect(rig.app.busy, isTrue);
      expect(rig.app.nativePresentationCovered, isTrue);
      expect(await rig.app.readVaultSigningSettings(), isNull);
      expect(
        await rig.app.configureVaultSigningSettings(
          VaultSigningPolicy.credential,
        ),
        isNull,
      );
      expect(rig.vault.signingSettingsChanges, hasLength(1));
      expect(rig.vault.signingSettingsReads, 0);
      pending.complete(VaultSigningConfigurationOutcome.cancelled);
      expect(await first, same(_credential));
    },
  );

  test(
    'guide exit owns the deferred inventory read, not a later Face ID',
    () async {
      final rig = await opened();
      rig.app.openRecoveryGuide();
      expect(rig.app.stage, AppStage.recoveryGuide);
      final beforeGuide = rig.vault.inspections;
      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      expect(rig.vault.inspections, beforeGuide);
      await rig.app.closeRecoveryGuide();
      expect(rig.app.stage, AppStage.shell);
      // The guide's exit owns the deferred post-background observation.
      expect(rig.vault.inspections, beforeGuide + 1);
      final inspections = rig.vault.inspections;

      final inventory = Completer<VaultInventory>();
      rig.vault.onInventory = () => inventory.future;
      addTearDown(() {
        if (!inventory.isCompleted) {
          inventory.complete(
            VaultInventory.fromNative({
              'version': 1,
              'state': 'locked',
              'profile': 'android-strongbox',
              'recoveryEligible': true,
            }),
          );
        }
      });
      rig.vault.onConfigureSigningSettings = (_) async {
        rig.app.onLifecycle(AppLifecycleState.inactive);
        rig.app.onLifecycle(AppLifecycleState.resumed);
        return VaultSigningConfigurationOutcome.cancelled;
      };
      expect(
        await rig.app.configureVaultSigningSettings(
          VaultSigningPolicy.credentialThenBiometrics,
        ),
        same(_credential),
      );
      expect(rig.app.inventoryBusy, isFalse);
      expect(rig.vault.inspections, inspections);
      expect(rig.vault.signingSettingsReads, 1);

      // A subsequent real foreground still owns one fresh inventory read.
      rig.vault.onInventory = null;
      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      expect(rig.vault.inspections, inspections + 1);
    },
  );

  for (final returnToSettings in [false, true]) {
    test(
      'late settings reads after leaving Settings, return=$returnToSettings',
      () async {
        final rig = await opened();
        final unlock = Completer<VaultUnlockSettings>();
        final signing = Completer<VaultSigningSettings>();
        rig.vault.onReadUnlockSettings = () => unlock.future;
        rig.vault.onReadSigningSettings = () => signing.future;
        final unlockRead = rig.app.readVaultUnlockSettings();
        final signingRead = rig.app.readVaultSigningSettings();
        expect(rig.vault.unlockSettingsReads, 1);
        expect(rig.vault.signingSettingsReads, 1);

        if (returnToSettings) {
          rig.app.openRecoveryGuide();
          expect(rig.app.stage, AppStage.recoveryGuide);
          await rig.app.closeRecoveryGuide();
          expect(rig.app.canReadWalletUnlockSettings, isTrue);
          expect(rig.app.canManageWalletSecurity, isTrue);
        } else {
          rig.app.selectSection(AppSection.home);
        }
        unlock.complete(rig.vault.unlockSettings);
        signing.complete(_credential);
        expect(await unlockRead, isNull);
        expect(await signingRead, isNull);
      },
    );
  }

  test('late read is rejected after selected wallet retirement', () async {
    final rig = await opened();
    final pending = Completer<VaultSigningSettings>();
    rig.vault.onReadSigningSettings = () => pending.future;
    final read = rig.app.readVaultSigningSettings();
    rig.walletSelections.retire(1);
    await settle();
    pending.complete(_credential);
    expect(await read, isNull);
  });

  test(
    'security mutation rejects overlapping pre-change signing metadata',
    () async {
      final rig = await opened();
      final pending = Completer<VaultSigningSettings>();
      rig.vault.onReadSigningSettings = () => pending.future;
      final unlock = Completer<VaultUnlockSettings>();
      rig.vault.onReadUnlockSettings = () => unlock.future;
      final oldUnlock = rig.app.readVaultUnlockSettings();
      final oldRead = rig.app.readVaultSigningSettings();
      rig.vault.onConfigureBiometrics = () async {};
      final revision = rig.app.walletSecuritySettingsRevision;
      await rig.app.configureVaultBiometrics();
      expect(rig.app.walletSecuritySettingsRevision, greaterThan(revision));
      pending.complete(_credential);
      unlock.complete(rig.vault.unlockSettings);
      expect(await oldUnlock, isNull);
      expect(await oldRead, isNull);
    },
  );

  test('late configuration cannot reload after wallet replacement', () async {
    final rig = await opened();
    final pending = Completer<VaultSigningConfigurationOutcome>();
    rig.vault.onConfigureSigningSettings = (_) => pending.future;
    final change = rig.app.configureVaultSigningSettings(
      VaultSigningPolicy.credentialThenBiometrics,
    );
    rig.walletSelections.retire(1);
    await settle();
    pending.complete(VaultSigningConfigurationOutcome.configured);
    expect(await change, isNull);
    expect(rig.vault.signingSettingsReads, 0);
    expect(rig.app.walletSecurityMessage, isNull);
  });

  test('native modal cover preserves wallet epoch but publishes no inactive result', () async {
    final rig = await opened();
    final epoch = rig.app.walletPresentationEpoch;
    final pending = Completer<VaultSigningConfigurationOutcome>();
    rig.vault.onConfigureSigningSettings = (_) => pending.future;
    final change = rig.app.configureVaultSigningSettings(
      VaultSigningPolicy.credentialThenBiometrics,
    );
    rig.app.onLifecycle(AppLifecycleState.paused);
    expect(rig.app.walletPresentationEpoch, epoch);
    expect(rig.app.nativePresentationCovered, isTrue);
    pending.complete(VaultSigningConfigurationOutcome.cancelled);
    expect(await change, isNull);
    expect(rig.vault.signingSettingsReads, 0);
    expect(rig.app.nativePresentationCovered, isFalse);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    expect(rig.app.busy, isFalse);
    expect(await rig.app.readVaultSigningSettings(), same(_credential));
  });

  test(
    'terminal cancellation reloads and denial never invents a choice',
    () async {
      final rig = await opened();
      rig.vault.onConfigureSigningSettings = (_) async =>
          throw const NativeFailure('vault_cancelled');
      expect(
        await rig.app.configureVaultSigningSettings(
          VaultSigningPolicy.credential,
        ),
        same(_credential),
      );
      final reads = rig.vault.signingSettingsReads;
      rig.vault.onConfigureSigningSettings = (_) async =>
          throw const NativeFailure('vault_denied');
      await expectLater(
        rig.app.configureVaultSigningSettings(VaultSigningPolicy.credential),
        throwsA(isA<NativeFailure>()),
      );
      expect(rig.vault.signingSettingsReads, reads);
      expect(rig.app.canManageWalletSecurity, isTrue);
      expect(
        rig.app.walletSecurityMessage,
        AppMessage.vaultSigningPolicyChangeFailed,
      );
    },
  );

  for (final (code, expected) in [
    ('vault_screen_capture_active', AppMessage.securityChangeCapture),
    ('vault_screenshot_taken', AppMessage.securityChangeScreenshot),
    ('vault_invalid_input', AppMessage.securityChangeInvalid),
    ('vault_expired', AppMessage.securityChangeExpired),
  ]) {
    test('security refusal stays local: $code', () async {
      final rig = await opened();
      rig.vault.onConfigureSigningSettings = (_) async =>
          throw NativeFailure(code);
      await expectLater(
        rig.app.configureVaultSigningSettings(VaultSigningPolicy.credential),
        throwsA(isA<NativeFailure>()),
      );
      expect(rig.app.walletSecurityMessage, expected);
      expect(rig.app.canManageWalletSecurity, isTrue);
      rig.vault.onConfigureBiometrics = () async => throw NativeFailure(code);
      await rig.app.configureVaultBiometrics();
      expect(rig.app.walletSecurityMessage, expected);
      expect(rig.app.canManageWalletSecurity, isTrue);
    });
  }

  test('unreadable state never falls back to credential-only', () async {
    final rig = await opened();
    rig.vault.onReadSigningSettings = () async =>
        throw const NativeFailure('invalid_vault_signing_settings');
    expect(await rig.app.readVaultSigningSettings(), isNull);
    expect(
      await rig.app.configureVaultSigningSettings(
        VaultSigningPolicy.credential,
      ),
      isNull,
    );
  });

  test(
    'uncertain native completion blocks the wallet security surface',
    () async {
      final rig = await opened();
      rig.vault.onConfigureSigningSettings = (_) async =>
          throw const NativeFailure(
            'invalid_vault_signing_configuration_result',
          );
      expect(
        await rig.app.configureVaultSigningSettings(
          VaultSigningPolicy.credential,
        ),
        isNull,
      );
      expect(rig.app.canManageWalletSecurity, isFalse);
      expect(rig.vault.signingSettingsReads, 0);
    },
  );
}
