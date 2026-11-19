import 'package:vault/ui/home_presentation.dart';
import 'package:vault/ui/slide_to_approve.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/retirement_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/vault_components.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_problem.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/vault_semantic_finders.dart';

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
  RetirementService? retirement,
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

      expect(find.text('Account 0'), findsOneWidget);
      expect(find.byType(VaultZcashSeal), findsNothing);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'home-ready',
        viewport: viewport,
        primaryControls: const ['Scan Request'],
        evidence: const {'state': 'ready', 'homeSeal': false},
        devicePixelRatio: 3,
      );

      final pendingInventory = Completer<VaultInventory>();
      vault.onInventory = () => pendingInventory.future;
      final refresh = rig.app.refreshInventory();
      await tester.pump(const Duration(milliseconds: 300));
      expect(
        find.text(
          'Finish the current action on this phone before scanning or changing settings.',
        ),
        findsNothing,
      );
      final dial = tester.widget<HomeDialButton>(find.byType(HomeDialButton));
      expect(dial.loading, isTrue);
      expect(dial.onTap, isNull);
      expect(find.text('Ready to sign'), findsNothing);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'home-busy',
        viewport: viewport,
        primaryControls: const ['Scan Request'],
        evidence: const {'state': 'inventory-busy'},
        devicePixelRatio: 3,
      );
      pendingInventory.complete(observed);
      await refresh;
    });

    for (final (scene, fullLabel, compactLabel, cancelLabel) in const [
      (
        'account-consent',
        "I'm ready, show my QR code",
        null,
        'Close account QR',
      ),
      (
        'phrase-consent',
        'Slide to view Seed Phrase',
        'View Seed Phrase',
        'Close Seed Phrase viewing',
      ),
      ('removal-consent', 'Slide to remove', 'Remove wallet', 'Keep wallet'),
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
            tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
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
      final pending = rig.app.launchRetirement();
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Removing wallet…'), findsOneWidget);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'retirement-busy',
        viewport: viewport,
        primaryControls: const ['Close'],
        evidence: const {'state': 'native-removal-pending'},
        devicePixelRatio: 3,
      );

      receipt.complete(RetirementStatus.cancelled);
      await pending;
      await tester.pump(const Duration(milliseconds: 300));
      final cancelled = find.text('Removal cancelled');
      await tester.scrollUntilVisible(cancelled, 180);
      await tester.pump(const Duration(milliseconds: 300));
      expect(find.text('Your wallet remains on this phone.'), findsOneWidget);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'retirement-cancelled-bottom',
        viewport: viewport,
        primaryControls: const ['Slide to remove', 'Keep wallet'],
        evidence: const {'state': 'cancelled', 'scroll': 'notice-visible'},
        devicePixelRatio: 3,
      );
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
          primaryControls: const ['Back', 'Remove wallet from this phone'],
          evidence: {'topic': topic.name, 'scroll': 'danger-visible'},
          devicePixelRatio: 3,
        );
      });
    }
  }
}
