import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/action_dock.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/haze_status_title.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/disclosure_row.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_problem.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_icon_finders.dart';

void main() {
  setUpAll(loadCaptureFonts);

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      '${platform.name} causes expand independently in place and reset on entry',
      (tester) async {
        final rig = await _UnlockHelpRig.create(openHelp: true);
        addTearDown(rig.dispose);
        await _pumpShell(tester, rig, platform: platform);
        final android = platform == TargetPlatform.android;
        final firstAnswer = android
            ? ScreenCopy.unlockAndroidInstruction
            : ScreenCopy.unlockIosInstruction;
        final secondTitle = android
            ? ScreenCopy.androidScreenLockTemporarilyLocked
            : ScreenCopy.iosPasscodeTemporarilyLocked;
        final secondAnswer = android
            ? ScreenCopy.androidUnlockPhoneInstruction
            : ScreenCopy.iosUnlockPhoneInstruction;
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is HazeStatusTitle &&
                widget.title == ScreenCopy.retryScreenLock,
          ),
          findsOneWidget,
        );
        expect(find.byType(HazeDisclosureRow), findsNWidgets(4));
        expect(find.text(firstAnswer), findsNothing);
        expect(find.text(secondAnswer), findsNothing);
        final circle = find
            .ancestor(
              of: findVaultIcon(VaultGlyph.lock),
              matching: find.byType(Container),
            )
            .first;
        expect(
          tester.getRect(circle).top -
              tester.getRect(find.byType(AppBar)).bottom,
          20,
        );
        await tester.tap(find.text(ScreenCopy.unlockingDidNotFinish));
        await tester.pumpAndSettle();
        expect(find.text(firstAnswer), findsOneWidget);
        expect(find.byType(BottomSheet), findsNothing);
        await tester.ensureVisible(find.text(secondTitle));
        await tester.tap(find.text(secondTitle));
        await tester.pumpAndSettle();
        expect(find.text(firstAnswer), findsOneWidget);
        expect(find.text(secondAnswer), findsOneWidget);
        expect(find.byType(BottomSheet), findsNothing);
        await tester.ensureVisible(find.text(ScreenCopy.unlockingDidNotFinish));
        await tester.tap(find.text(ScreenCopy.unlockingDidNotFinish));
        await tester.pumpAndSettle();
        expect(find.text(firstAnswer), findsNothing);
        expect(find.text(secondAnswer), findsOneWidget);
        expect(rig.vault.authenticatedInspections, 0);
        await tester.tap(vaultControl(VaultSemanticIds.actionBack));
        await tester.pumpAndSettle();
        rig.app.openRecoveryGuide(topic: RecoveryTopic.unlockHelp);
        await tester.pumpAndSettle();
        expect(find.text(firstAnswer), findsNothing);
        expect(find.text(secondAnswer), findsNothing);
        expect(rig.vault.authenticatedInspections, 0);
        expect(find.text('Unlock wallet'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'iOS interaction-required storage opens unlock help without protected work or removal',
    (tester) async {
      final rig = await _UnlockHelpRig.create();
      addTearDown(rig.dispose);
      await _pumpShell(tester, rig);

      expect(find.text('Wallet locked'), findsOneWidget);
      expect(find.text('Trouble unlocking?'), findsOneWidget);
      expect(find.text('Remove wallet from this phone'), findsNothing);
      expect(rig.vault.authenticatedInspections, 0);

      await tester.tap(vaultControl(VaultSemanticIds.recoverySteps));
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.recoveryGuide);
      expect(rig.app.recoveryTopic, RecoveryTopic.unlockHelp);
      expect(rig.app.canOpenRetirement, isFalse);
      rig.app.openRetirement();
      expect(rig.app.stage, AppStage.recoveryGuide);
      expect(find.text('Trouble unlocking'), findsOneWidget);
      expect(find.text('Unlock wallet'), findsOneWidget);
      expect(rig.vault.authenticatedInspections, 0);
      expect(find.text('Remove wallet from this phone'), findsNothing);

      await tester.drag(find.byType(Scrollable).first, const Offset(0, -500));
      await tester.pumpAndSettle();
      expect(find.text('Recovery options'), findsOneWidget);
      expect(find.text(ScreenCopy.recoveryOptionsDetail), findsNothing);
      await tester.tap(vaultControl(VaultSemanticIds.recoveryExposure));
      await tester.pumpAndSettle();
      expect(
        find.textContaining('restore this wallet with your recovery words'),
        findsOneWidget,
      );
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text(ScreenCopy.recoveryOptionsDetail), findsNothing);
      expect(rig.app.recoveryTopic, RecoveryTopic.unlockHelp);
      expect(find.text('Remove wallet from this phone'), findsNothing);
      expect(rig.vault.authenticatedInspections, 0);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'cancelled help retry stays on help with a neutral notice, then succeeds',
    (tester) async {
      var attempts = 0;
      final rig = await _UnlockHelpRig.create(
        onInspect: () async {
          attempts++;
          if (attempts <= 2) throw const NativeFailure('vault_cancelled');
          return _lockedInventory;
        },
      );
      addTearDown(rig.dispose);
      await _pumpShell(tester, rig);

      await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(
        rig.app.storageProblem.kind,
        VaultProblemKind.authenticationRequired,
      );
      expect(find.text('Wallet locked'), findsOneWidget);
      expect(find.textContaining('Code:'), findsNothing);
      expect(find.text('Trouble unlocking?'), findsOneWidget);
      expect(find.text('Review recovery steps'), findsNothing);
      expect(find.text('Remove wallet from this phone'), findsNothing);
      expect(rig.vault.authenticatedInspections, 1);

      await tester.tap(vaultControl(VaultSemanticIds.recoverySteps));
      await tester.pumpAndSettle();
      expect(rig.app.recoveryTopic, RecoveryTopic.unlockHelp);
      await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
      await tester.pumpAndSettle();

      expect(attempts, 2);
      expect(rig.vault.authenticatedInspections, 2);
      expect(rig.app.stage, AppStage.recoveryGuide);
      expect(rig.app.recoveryTopic, RecoveryTopic.unlockHelp);
      expect(find.text('Trouble unlocking'), findsOneWidget);
      expect(find.text('Not unlocked. You can try again.'), findsOneWidget);
      expect(find.text('Review recovery steps'), findsNothing);
      expect(find.text('Remove wallet from this phone'), findsNothing);

      await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
      await tester.pumpAndSettle();

      expect(attempts, 3);
      expect(rig.vault.authenticatedInspections, 3);
      expect(rig.app.stage, AppStage.shell);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.actionScanRequest), findsOneWidget);
      expect(find.text('Trouble unlocking'), findsNothing);
      expect(find.text('Not unlocked. You can try again.'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('storage failure during help retry opens fault recovery', (
    tester,
  ) async {
    final rig = await _UnlockHelpRig.create(
      openHelp: true,
      onInspect: () async => throw const NativeFailure('vault_storage'),
    );
    addTearDown(rig.dispose);
    await _pumpShell(tester, rig);

    await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
    await tester.pumpAndSettle();

    expect(rig.vault.authenticatedInspections, 1);
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.app.storageProblem.kind, VaultProblemKind.unavailable);
    expect(find.text('Storage could not be checked'), findsOneWidget);
    expect(find.text('Review recovery steps'), findsOneWidget);
    expect(find.text('Trouble unlocking'), findsNothing);
    expect(find.text('Not unlocked. You can try again.'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('denied help authentication remains locked and can retry', (
    tester,
  ) async {
    var attempts = 0;
    final rig = await _UnlockHelpRig.create(
      openHelp: true,
      onInspect: () async {
        if (++attempts == 1) throw const NativeFailure('vault_denied');
        return _lockedInventory;
      },
    );
    addTearDown(rig.dispose);
    await _pumpShell(tester, rig);

    await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
    await tester.pumpAndSettle();
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(
      rig.app.storageProblem.kind,
      VaultProblemKind.authenticationRequired,
    );
    expect(find.text('Wallet locked'), findsOneWidget);
    expect(find.textContaining('Code:'), findsNothing);
    expect(find.text('Review recovery steps'), findsNothing);
    expect(find.text('Remove wallet from this phone'), findsNothing);

    await tester.tap(vaultControl(VaultSemanticIds.recoverySteps));
    await tester.pumpAndSettle();
    expect(rig.app.recoveryTopic, RecoveryTopic.unlockHelp);
    expect(rig.app.canOpenRetirement, isFalse);
    await tester.tap(vaultControl(VaultSemanticIds.settingsRecheck));
    await tester.pumpAndSettle();
    expect(attempts, 2);
    expect(rig.app.stage, AppStage.shell);
    expect(find.byType(HomeScreen), findsOneWidget);
    expect(vaultControl(VaultSemanticIds.actionScanRequest), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('Back returns to the locked screen without authentication', (
    tester,
  ) async {
    final rig = await _UnlockHelpRig.create();
    addTearDown(rig.dispose);
    await _pumpShell(tester, rig);
    await tester.tap(vaultControl(VaultSemanticIds.recoverySteps));
    await tester.pumpAndSettle();

    await tester.tap(vaultControl(VaultSemanticIds.actionBack));
    await tester.pumpAndSettle();
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(find.text('Wallet locked'), findsOneWidget);
    expect(find.text('Trouble unlocking?'), findsOneWidget);
    expect(rig.vault.authenticatedInspections, 0);
    expect(tester.takeException(), isNull);
  });

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final viewport in captureViewports) {
      testWidgets(
        '${platform.name} unlock help uses device terms with a fixed action at ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport);
          final rig = await _UnlockHelpRig.create(openHelp: true);
          addTearDown(rig.dispose);
          final boundary = GlobalKey();
          await _pumpShell(
            tester,
            rig,
            brightness: viewport.brightness,
            platform: platform,
            boundaryKey: boundary,
          );
          final android = platform == TargetPlatform.android;
          expect(find.text('Unlocking didn’t finish'), findsOneWidget);
          expect(
            find.textContaining(
              android ? 'passcode' : 'PIN, pattern or password',
            ),
            findsNothing,
          );
          expect(
            find.textContaining(
              android
                  ? 'Enter your phone’s PIN, pattern or password'
                  : 'Enter your phone’s passcode',
            ),
            findsNothing,
          );

          final action = find
              .ancestor(
                of: find.text('Unlock wallet'),
                matching: find.bySubtype<ButtonStyleButton>(),
              )
              .first;
          expect(action.hitTestable(), findsOneWidget);
          expect(
            find.ancestor(of: action, matching: find.byType(HazeActionDock)),
            findsOneWidget,
          );
          final before = tester.getRect(action);
          expect(before.height, greaterThanOrEqualTo(56));
          expect(viewport.size.height - before.bottom, lessThanOrEqualTo(72));

          if (const bool.fromEnvironment('UIUX_ROUND2_CAPTURE')) {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'unlock-help-${platform.name}',
              viewport: viewport,
              primaryControls: const ['Unlock wallet', 'Back'],
              evidence: {
                'fixture': 'public synthetic IOS-K03 storage observation',
                'route': 'Wallet locked -> Trouble unlocking',
                'presentationPlatform': platform.name,
                'platformAuthenticationExecuted': false,
                'capturePosition': 'initial viewport',
                'protectedCalls': 0,
                'deviceValidated': false,
              },
            );
          }
          for (final title
              in android
                  ? const [
                      'Screen lock is temporarily locked',
                      'Screen lock was turned off',
                      'I forgot this phone’s screen lock',
                    ]
                  : const [
                      'The phone’s passcode is temporarily locked',
                      'The phone’s passcode was turned off',
                      'I forgot this phone’s passcode',
                    ]) {
            await tester.scrollUntilVisible(find.text(title), 240);
            await tester.pumpAndSettle();
            expect(find.text(title).hitTestable(), findsOneWidget);
          }
          expect(tester.getRect(action), before);
          expect(action.hitTestable(), findsOneWidget);
          expect(find.text('Remove wallet from this phone'), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}

final _lockedInventory = VaultInventory.fromNative({
  'version': 1,
  'state': 'locked',
  'profile': 'ios-keychain-device-passcode',
  'recoveryEligible': true,
});

VaultInventory _interactionRequiredInventory() => VaultInventory.fromNative({
  'version': 1,
  'state': 'unavailable',
  'recoveryEligible': false,
  'inspectionCode': 'IOS-K03',
});

final class _UnlockHelpRig {
  _UnlockHelpRig._({required this.openHelp, this.onInspect})
    : native = CustodyObservationNative(),
      vault = MemoryVaultService(),
      account = RecordingAccountService() {
    signer = VaultController(native);
    vault.onInventory = () async => _interactionRequiredInventory();
    vault.onInspect = onInspect;
    app = AppController(
      signer,
      passphraseService: PassphraseFake(),
      vaultService: vault,
      accountService: account,
    );
  }

  static Future<_UnlockHelpRig> create({
    bool openHelp = false,
    Future<VaultInventory> Function()? onInspect,
  }) async {
    final rig = _UnlockHelpRig._(openHelp: openHelp, onInspect: onInspect);
    await rig.app.refreshInventory();
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(
      rig.app.storageProblem.kind,
      VaultProblemKind.authenticationRequired,
    );
    if (openHelp) {
      rig.app.openRecoveryGuide(topic: RecoveryTopic.unlockHelp);
      expect(rig.app.stage, AppStage.recoveryGuide);
    }
    return rig;
  }

  final bool openHelp;
  final Future<VaultInventory> Function()? onInspect;
  final CustodyObservationNative native;
  final MemoryVaultService vault;
  final RecordingAccountService account;
  late final VaultController signer;
  late final AppController app;

  Future<void> dispose() async {
    app.dispose();
    signer.dispose();
    await account.privacy.close();
  }
}

Future<void> _pumpShell(
  WidgetTester tester,
  _UnlockHelpRig rig, {
  Brightness brightness = Brightness.light,
  TargetPlatform platform = TargetPlatform.iOS,
  GlobalKey? boundaryKey,
}) async {
  final shell = ProductShell(controller: rig.app);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(brightness).copyWith(platform: platform),
      home: boundaryKey == null
          ? shell
          : RepaintBoundary(key: boundaryKey, child: shell),
    ),
  );
  await tester.pumpAndSettle();
}
