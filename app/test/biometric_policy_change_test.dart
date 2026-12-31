import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';

import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/biometric_policy_copy.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/biometric_policy_change.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/native_outcome.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'account_service_test.dart' show fixture;
import 'retirement_controller_test.dart' show RetirementRig, settle;
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<RetirementRig> opened() async {
    final rig = RetirementRig(waitForHiddenFrame: () async {});
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    return rig;
  }

  AccountDisplay display() => AccountDisplay.fromNative(fixture());

  test(
    'only the fixed native and normalized names become terminal notices',
    () {
      for (final change in BiometricPolicyChange.values) {
        final message = biometricPolicyChangeText(change);
        expect(
          AppCopy.message(biometricPolicyChangeAppMessage(change)),
          message,
        );
        expect(
          controllerMessageText(
            ControllerMessage.biometricPolicyChanged(change),
          ),
          message,
        );
        for (final prefix in ['', 'vault_']) {
          final code = '${prefix}biometric_policy_changed_${change.codeSuffix}';
          expect(BiometricPolicyChange.fromCode(code), change);
          final failure = NativeFailureInfo.fromPlatform(
            PlatformException(
              code: code,
              message: 'synthetic ignored native message',
            ),
            NativeOperation.account,
          );
          expect(failure.code, code);
          expect(
            NativeFailureInfo(failure).kind,
            NativeFailureKind.unavailable,
          );
          expect(NativeFailureInfo(failure).scope, NativeFaultScope.operation);
          expect(NativeFailureInfo(failure).terminal, isTrue);
          final event = SharedSpendEvent.fromNative({
            'version': 1,
            'kind': 'sharedSpend',
            'id': 'ab' * 32,
            'phase': 'error',
            'result': {'code': code},
          });
          expect((event as SharedSpendError).failure.code, code);
        }
      }
      for (final invalid in [
        'vault_biometric_policy_changed_unknown',
        'vault_biometric_policy_changed_Face ID',
        'vault_biometric_policy_changed_face_id_extra',
      ]) {
        expect(BiometricPolicyChange.fromCode(invalid), isNull);
        expect(NativeFailureInfo(NativeFailure(invalid)).terminal, isFalse);
      }
    },
  );

  testWidgets('ended signing shows one reason, no Support, QR or retry', (
    tester,
  ) async {
    final rig = await opened();
    final pending = Completer<SharedSpendResponse>();
    rig.request.onFinish = (_, _) => pending.future;
    await rig.app.openRequestReview();
    final id = rig.app.requests.operationId!;
    rig.request.emitScanReady(id);
    await tester.pump();
    await rig.request.emitReview(id);
    final approval = rig.app.requests.approve();
    await tester.pump();
    final revision = rig.app.walletSecuritySettingsRevision;
    pending.completeError(
      const NativeFailure('biometric_policy_changed_face_id'),
    );
    await tester.pumpAndSettle();
    await approval;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SharedRequestScreen(
          controller: rig.app.requests,
          onExit: rig.app.closeRequestReview,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(
      find.text(biometricPolicyChangeText(BiometricPolicyChange.faceId)),
      findsOneWidget,
    );
    expect(vaultControl(VaultSemanticIds.reviewSupportDetails), findsNothing);
    expect(vaultControl(VaultSemanticIds.actionRetry), findsNothing);
    expect(find.byType(QrFramePlayer), findsNothing);
    expect(rig.app.requests.response, isNull);
    expect(rig.app.requests.hasOwner, isFalse);
    expect(rig.app.requests.canStart, isFalse);
    expect(rig.app.walletSecuritySettingsRevision, revision + 1);
    await rig.app.requests.start();
    expect(rig.request.starts, [id]);
    expect(rig.request.cancelledReviews.map((binding) => binding.id), [id]);
    expect(tester.takeException(), isNull);
  });

  test('revoked signing retains the exact late policy reason and invalidates metadata', () async {
    final rig = await opened();
    final pending = Completer<SharedSpendResponse>();
    rig.request.onFinish = (_, _) => pending.future;
    await rig.app.openRequestReview();
    final id = rig.app.requests.operationId!;
    rig.request.emitScanReady(id);
    await settle();
    await rig.request.emitReview(id);
    final approval = rig.app.requests.approve();
    await settle();
    rig.request.emitRevoked(id);
    while (rig.app.requests.hasOwner) {
      await settle();
    }
    final revision = rig.app.walletSecuritySettingsRevision;
    pending.completeError(
      const NativeFailure('biometric_policy_changed_optic_id'),
    );
    await approval;
    await settle();
    expect(rig.app.walletSecuritySettingsRevision, revision + 1);
    expect(
      controllerMessageText(rig.app.requests.message!),
      biometricPolicyChangeText(BiometricPolicyChange.opticId),
    );
    expect(rig.app.requests.canStart, isFalse);
    expect(rig.app.requests.response, isNull);
    expect(rig.request.starts, [id]);
  });

  testWidgets('account notice stays clear of the hinge without retrying', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(864, 800);
    addTearDown(tester.view.reset);
    final rig = await opened();
    rig.account.onReveal = () async =>
        throw const NativeFailure('vault_biometric_policy_changed_fingerprint');
    rig.app.openAccountReveal();
    rig.app.acknowledgeAccount(true);
    await rig.app.revealAccount();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: AccountScreen(controller: rig.app),
      ),
    );

    final back = vaultControl(VaultSemanticIds.actionBack);
    final close = vaultControl(VaultSemanticIds.actionClose);
    final message = find.text(
      biometricPolicyChangeText(BiometricPolicyChange.fingerprint),
    );
    for (final (x, left, right) in [
      (420.0, 0.0, 420.0),
      (360.0, 384.0, 864.0),
    ]) {
      tester.view.displayFeatures = [
        ui.DisplayFeature(
          bounds: Rect.fromLTWH(x, 0, 24, 800),
          type: ui.DisplayFeatureType.hinge,
          state: ui.DisplayFeatureState.postureHalfOpened,
        ),
      ];
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<StepScaffold>(find.byType(StepScaffold))
            .handlesSystemBack,
        isFalse,
      );
      for (final target in [back, find.text('Notice'), message, close]) {
        final rect = tester.getRect(target);
        expect(rect.left, greaterThanOrEqualTo(left));
        expect(rect.right, lessThanOrEqualTo(right));
      }
      expect(back.hitTestable(), findsOneWidget);
      expect(close.hitTestable(), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.accountExportApprove), findsNothing);
      expect(find.byType(QrFramePlayer), findsNothing);
    }
    await tester.tap(close);
    await tester.pumpAndSettle();
    expect(rig.app.stage, AppStage.shell);
    expect(rig.account.reveals, hasLength(1));
  });

  testWidgets('ended account action has one notice and next Settings reloads', (
    tester,
  ) async {
    final rig = await opened();
    rig.app.selectSection(AppSection.settings);
    rig.vault.unlockSettings = const VaultUnlockSettings(
      usesPassword: false,
      biometricName: 'Touch ID',
      biometricEnabled: true,
      biometricAvailable: true,
    );
    rig.vault.signingSettings = const VaultSigningSettings(
      usesPassword: false,
      biometricName: 'Touch ID',
      biometricEnabled: true,
      biometricAvailable: true,
      policy: VaultSigningPolicy.credentialThenBiometrics,
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    final epoch = rig.app.walletPresentationEpoch;
    final reads = rig.vault.signingSettingsReads;
    final unlockReads = rig.vault.unlockSettingsReads;
    rig.account.onReveal = () async {
      rig.vault.signingSettings = const VaultSigningSettings(
        usesPassword: false,
        biometricName: 'Touch ID',
        biometricEnabled: false,
        biometricAvailable: true,
        policy: VaultSigningPolicy.credential,
      );
      rig.vault.unlockSettings = const VaultUnlockSettings(
        usesPassword: false,
        biometricName: 'Touch ID',
        biometricEnabled: false,
        biometricAvailable: true,
      );
      throw const NativeFailure('vault_biometric_policy_changed_touch_id');
    };
    rig.app.openAccountReveal();
    rig.app.acknowledgeAccount(true);
    await rig.app.revealAccount();
    await tester.pumpAndSettle();
    expect(
      find.text(biometricPolicyChangeText(BiometricPolicyChange.touchId)),
      findsOneWidget,
    );
    expect(vaultControl(VaultSemanticIds.accountExportApprove), findsNothing);
    expect(vaultControl(VaultSemanticIds.reviewSupportDetails), findsNothing);
    expect(find.byType(QrFramePlayer), findsNothing);
    rig.app.acknowledgeAccount(true);
    await rig.app.revealAccount();
    expect(rig.account.reveals, hasLength(1));
    await tester.tap(vaultControl(VaultSemanticIds.actionClose));
    await tester.pumpAndSettle();
    expect(rig.app.section, AppSection.settings);
    expect(rig.app.walletPresentationEpoch, epoch);
    expect(rig.vault.signingSettingsReads, greaterThan(reads));
    expect(rig.vault.unlockSettingsReads, greaterThan(unlockReads));
    expect(
      find.descendant(
        of: vaultControl(VaultSemanticIds.settingsSigning),
        matching: find.text('PIN'),
      ),
      findsOneWidget,
    );
    expect(rig.app.accountDisplay, isNull);
    final unlock = vaultControl(VaultSemanticIds.settingsUnlockMethod);
    await Scrollable.ensureVisible(tester.element(unlock), alignment: .5);
    await tester.pumpAndSettle();
    await tester.tap(unlock);
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<Semantics>(vaultControl(VaultSemanticIds.settingsBiometrics))
          .properties
          .toggled,
      isFalse,
    );
  });

  for (final cancel in [false, true]) {
    test(
      'pending account authentication tolerates transient inactive ${cancel ? 'cancel' : 'completion'}',
      () async {
        final rig = await opened();
        final pending = Completer<AccountDisplay>();
        rig.account.onReveal = () => pending.future;
        rig.app.openAccountReveal();
        rig.app.acknowledgeAccount(true);
        final epoch = rig.app.walletPresentationEpoch;
        final reveal = rig.app.revealAccount();
        rig.app.onLifecycle(AppLifecycleState.inactive);
        expect(rig.app.walletPresentationEpoch, epoch);
        final value = cancel ? null : display();
        if (cancel) {
          pending.completeError(const NativeFailure('vault_cancelled'));
        } else {
          pending.complete(value);
        }
        await settle();
        expect(rig.app.accountDisplay, isNull);
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await reveal;
        expect(rig.account.reveals, hasLength(1));
        expect(rig.app.accountDisplay, value);
        if (!cancel) {
          rig.app.onLifecycle(AppLifecycleState.inactive);
          expect(value!.isClosed, isTrue);
          expect(rig.app.accountDisplay, isNull);
        }
      },
    );
  }

  test('native background revocation cancels held authentication and closes late QR', () async {
    final rig = await opened();
    final pending = Completer<AccountDisplay>();
    rig.account.onReveal = () => pending.future;
    rig.app.openAccountReveal();
    rig.app.acknowledgeAccount(true);
    final reveal = rig.app.revealAccount();
    rig.app.onLifecycle(AppLifecycleState.paused);
    rig.account.privacy.add(rig.account.reveals.single);
    await settle();
    final late = display();
    pending.complete(late);
    await reveal;
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    expect(late.isClosed, isTrue);
    expect(rig.app.accountDisplay, isNull);
    expect(rig.account.reveals, hasLength(1));
    expect(rig.account.cancellations, rig.account.reveals);
  });

  test(
    'late invalidation from a replaced account owner is not published',
    () async {
      final rig = await opened();
      final pending = Completer<AccountDisplay>();
      rig.account.onReveal = () => pending.future;
      rig.app.openAccountReveal();
      rig.app.acknowledgeAccount(true);
      final reveal = rig.app.revealAccount();
      final revision = rig.app.walletSecuritySettingsRevision;
      rig.walletSelections.retire(1);
      await settle();
      pending.completeError(
        const NativeFailure('vault_biometric_policy_changed_face_id'),
      );
      await reveal;
      expect(rig.app.accountBiometricPolicyChanged, isFalse);
      expect(rig.app.walletSecuritySettingsRevision, revision);
      expect(rig.app.accountDisplay, isNull);
    },
  );
}
