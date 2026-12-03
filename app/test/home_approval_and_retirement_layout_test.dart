import 'package:vizor_vault/core/design/widgets/vault_button.dart'
    as foundation;
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:flutter/services.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/vault_semantic_finders.dart';
import 'support/vault_icon_finders.dart';

const _surfaceViewports = <CaptureViewport>[
  (
    name: '375x812-light',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '375x812-dark',
    size: Size(375, 812),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: '320x568-200-light',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.light,
  ),
  (
    name: '320x568-200-dark',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.dark,
  ),
];

({VaultController signer, AppController app}) _app(
  MemoryVaultService vault, {
  RetirementClient? retirement,
}) {
  final signer = VaultController(CustodyObservationNative());
  return (
    signer: signer,
    app: AppController(
      signer,
      vaultService: vault,
      networkService: RemovalNetworkService(),
      passphraseService: PassphraseFake(),
      retirementService: retirement,
      accountService: RecordingAccountService(),
    ),
  );
}

Widget _surface({
  required GlobalKey boundary,
  required CaptureViewport viewport,
  required AppController app,
}) => RepaintBoundary(
  key: boundary,
  child: MaterialApp(
    debugShowCheckedModeBanner: false,
    theme: buildAppTheme(viewport.brightness),
    home: ProductShell(controller: app),
  ),
);

void main() {
  setUpAll(loadCaptureFonts);

  for (final viewport in _surfaceViewports) {
    testWidgets('Home ready and busy ${viewport.name}', (tester) async {
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      );
      final rig = _app(vault);
      addTearDown(() {
        rig.app.dispose();
        rig.signer.dispose();
      });
      await rig.app.refreshInventory();
      final observed = await vault.inventory();
      final boundary = GlobalKey();
      await tester.pumpWidget(
        _surface(boundary: boundary, viewport: viewport, app: rig.app),
      );
      await tester.pump(const Duration(milliseconds: 300));

      expect(vaultControl(VaultSemanticIds.homeWalletName), findsOneWidget);
      final homeFinder = find.byType(HomeContent, skipOffstage: false);
      final homeState = tester.state(homeFinder);
      expect(tester.widget<HomeContent>(homeFinder).scanBusy, isFalse);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'home-ready',
        viewport: viewport,
        primaryControls: const ['Scan request'],
        evidence: const {'state': 'ready', 'homeSeal': false},
        devicePixelRatio: 3,
      );

      final pendingInventory = Completer<VaultInventory>();
      vault.onInventory = () => pendingInventory.future;
      final refresh = rig.app.refreshInventory();
      await tester.pump(const Duration(milliseconds: 300));
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.text(
          'Finish the current action on this phone before scanning or changing settings.',
        ),
        findsNothing,
      );
      expect(rig.app.inventoryBusy, isTrue);
      expect(rig.app.busy, isTrue);
      expect(rig.app.stage, AppStage.shell);
      expect(tester.state(homeFinder), same(homeState));
      final home = tester.widget<HomeContent>(homeFinder);
      expect(home.scanBusy, isTrue);
      expect(home.onScan, isNull);
      expect(home.onSettings, isNull);
      expect(home.onConnect, isNull);
      expect(home.onAddress, isNull);
      expect(vaultControl(VaultSemanticIds.actionScanRequest), findsNothing);
      final progress = find.descendant(
        of: find.byKey(const ValueKey('home-scan-busy')),
        matching: findVaultIcon(VaultGlyph.hourglass),
      );
      // Capture viewports request reduced motion, so the compact slot is static.
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(progress, findsOneWidget);
      expect(tester.getSize(progress), const Size(16, 16));
      expect(find.text(ShellCopy.loading), findsOneWidget);
      await rig.app.openUnifiedScan();
      expect(rig.app.stage, AppStage.shell);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'home-busy',
        viewport: viewport,
        primaryControls: const [],
        evidence: const {'state': 'inventory-busy'},
        devicePixelRatio: 3,
      );
      pendingInventory.complete(observed);
      await refresh;
      await tester.pumpAndSettle();
      expect(rig.app.inventoryBusy, isFalse);
      expect(rig.app.stage, AppStage.shell);
      expect(tester.state(homeFinder), same(homeState));
      expect(tester.widget<HomeContent>(homeFinder).scanBusy, isFalse);
      expect(tester.widget<HomeContent>(homeFinder).onScan, isNotNull);
      expect(find.text(ShellCopy.loading), findsNothing);
      expect(vaultControl(VaultSemanticIds.actionScanRequest), findsOneWidget);
    });

    for (final (scene, fullLabel, compactLabel, cancelLabel) in const [
      ('account-consent', 'Show account QR', null, 'Back'),
      (
        'phrase-consent',
        'Slide to view secret passphrase',
        'View secret passphrase',
        'Close secret passphrase viewing',
      ),
      ('removal-consent', 'Slide to remove', 'Remove vault', 'Keep vault'),
    ]) {
      testWidgets('$scene approval ${viewport.name}', (tester) async {
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        final rig = _app(
          MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
        );
        addTearDown(() {
          rig.app.dispose();
          rig.signer.dispose();
        });
        await rig.app.refreshInventory();
        switch (scene) {
          case 'account-consent':
            rig.app.openAccountReveal();
            break;
          case 'phrase-consent':
            rig.app.openPhraseView();
            break;
          case 'removal-consent':
            rig.app.openRetirement();
            break;
        }
        final boundary = GlobalKey();
        await tester.pumpWidget(
          _surface(boundary: boundary, viewport: viewport, app: rig.app),
        );
        await tester.pump(const Duration(milliseconds: 300));

        final expectedVisualLabel = fullLabel;
        if (scene == 'account-consent') {
          expect(find.byType(SlideToApprove), findsNothing);
          expect(
            tester
                .widget<foundation.VaultButton>(
                  vaultControlAncestor<foundation.VaultButton>(
                    VaultSemanticIds.accountExportApprove,
                  ),
                )
                .onPressed,
            isNotNull,
          );
        } else {
          expect(
            tester
                .widget<SlideToApprove>(find.byType(SlideToApprove))
                .compactLabel,
            compactLabel,
          );
        }
        expect(find.text(expectedVisualLabel).hitTestable(), findsOneWidget);
        expect(find.bySemanticsLabel(fullLabel).hitTestable(), findsOneWidget);
        expect(
          find.bySemanticsLabel(cancelLabel).hitTestable(),
          findsOneWidget,
        );
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: scene,
          viewport: viewport,
          primaryControls: [expectedVisualLabel, cancelLabel],
          evidence: {
            'approvalSemanticLabel': fullLabel,
            'approvalVisualLabel': expectedVisualLabel,
          },
          devicePixelRatio: 3,
        );
      });
    }

    testWidgets('retirement busy and cancelled ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      );
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        PlatformCapabilityClient.channel,
        (call) async {
          if (call.method == 'recommendedToastTimeout') {
            return {'version': 1, 'milliseconds': 4000};
          }
          throw MissingPluginException();
        },
      );
      addTearDown(() {
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          PlatformCapabilityClient.channel,
          null,
        );
      });
      final retirement = RecordingRetirementService();
      final rig = _app(vault, retirement: retirement);
      addTearDown(() {
        rig.app.dispose();
        rig.signer.dispose();
      });
      await rig.app.refreshInventory();
      rig.app.openRetirement();
      final boundary = GlobalKey();
      await tester.pumpWidget(
        _surface(boundary: boundary, viewport: viewport, app: rig.app),
      );
      await tester.pump(const Duration(milliseconds: 300));

      final receipt = Completer<RetirementStatus>();
      retirement.onLaunch = (_) => receipt.future;
      tester.widget<SlideToApprove>(find.byType(SlideToApprove)).onCompleted();
      await tester.pump(const Duration(milliseconds: 300));
      expect(retirement.launches, hasLength(1));
      expect(rig.app.retirementBusy, isTrue);
      expect(find.bySemanticsLabel('Removing vault…'), findsOneWidget);
      expect(find.text('Remove this vault?'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
      expect(find.bySemanticsIdentifier(VaultSemanticIds.toast), findsNothing);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'retirement-busy',
        viewport: viewport,
        primaryControls: const [],
        evidence: const {'state': 'native-removal-pending'},
        devicePixelRatio: 3,
      );

      receipt.complete(RetirementStatus.cancelled);
      await tester.pumpAndSettle();
      await tester.pump(const Duration(milliseconds: 351));
      await tester.pump();
      expect(rig.app.retirementMessage, AppMessage.removalCancelled);
      expect(rig.app.retirementBusy, isFalse);
      expect(rig.app.canLaunchRetirement, isTrue);
      final toast = find.bySemanticsIdentifier(VaultSemanticIds.toast);
      expect(toast, findsOneWidget);
      expect(
        tester.getSemantics(toast).label,
        AppCopy.message(AppMessage.removalCancelled),
      );
      expect(find.text('Removal cancelled'), findsNothing);
      expect(find.text('Your vault remains on this phone.'), findsNothing);
      expect(find.text('Remove this vault?'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.text('Slide to remove').hitTestable(), findsOneWidget);
      expect(
        vaultControl(VaultSemanticIds.retirementKeep).hitTestable(),
        findsOneWidget,
      );
      expect(
        tester.widget<SlideToApprove>(find.byType(SlideToApprove)).enabled,
        isTrue,
      );
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'retirement-cancelled-toast',
        viewport: viewport,
        primaryControls: const ['Slide to remove', 'Keep vault'],
        evidence: const {'state': 'cancelled', 'scroll': 'initial-page'},
        devicePixelRatio: 3,
      );
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      expect(toast, findsNothing);
      await rig.app.refreshInventory();
      await tester.pumpAndSettle();
      expect(toast, findsNothing);
      expect(rig.app.retirementMessage, AppMessage.removalCancelled);
      await tester.tap(
        vaultControl(VaultSemanticIds.retirementKeep).hitTestable(),
      );
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.shell);
      expect(retirement.launches, hasLength(1));
    });

    for (final topic in [
      RecoveryTopic.deviceFault,
      RecoveryTopic.phraseExposure,
    ]) {
      testWidgets('recovery ${topic.name} full scroll ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        );
        final rig = _app(vault);
        addTearDown(() {
          rig.app.dispose();
          rig.signer.dispose();
        });
        await rig.app.refreshInventory();
        rig.app.openRecoveryGuide(topic: topic);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          _surface(boundary: boundary, viewport: viewport, app: rig.app),
        );
        await tester.pump(const Duration(milliseconds: 300));

        final scenario = topic == RecoveryTopic.deviceFault
            ? 'recovery-device'
            : 'recovery-exposure';
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: '$scenario-top',
          viewport: viewport,
          primaryControls: const ['Back'],
          evidence: {'topic': topic.name, 'scroll': 'top'},
          devicePixelRatio: 3,
        );

        await tester.scrollUntilVisible(
          vaultControl(VaultSemanticIds.retirementEntry),
          180,
        );
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.text('Danger'), findsOneWidget);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: '$scenario-bottom',
          viewport: viewport,
          primaryControls: const ['Back', 'Remove vault from this phone'],
          evidence: {'topic': topic.name, 'scroll': 'danger-visible'},
          devicePixelRatio: 3,
        );
      });
    }
  }
}
