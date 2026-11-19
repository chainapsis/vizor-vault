import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/custody_fault.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/slide_to_approve.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_problem.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(loadCaptureFonts);
  final viewports =
      const bool.fromEnvironment('VAULT_CAPTURE_393') &&
          !const bool.fromEnvironment('VAULT_CAPTURE_RULES')
      ? remainingScreenViewports.where((viewport) => viewport.size.width == 393)
      : captureViewports;
  for (final viewport in viewports) {
    for (final scene in [
      'preparation',
      'protection-pending',
      'protection-android',
      'protection-ios',
      'protection-unsupported',
      'protection-details',
      'loading',
      'storage-fault',
      'device-guide',
      'exposure-guide',
      'phrase-failure',
      'phrase-support',
    ]) {
      testWidgets('setup $scene ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport);
        tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
        tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
        addTearDown(tester.view.resetPadding);
        addTearDown(tester.view.resetViewPadding);
        final native = CustodyObservationNative();
        if (scene.endsWith('ios')) {
          native.platform = 'ios';
          native.profile = 'ios-keychain-device-passcode';
        }
        if (scene == 'protection-unsupported') native.status = 'unsupported';
        if (scene == 'protection-pending') {
          native.onProbe = () => Completer<Map<String, dynamic>>().future;
        }
        final signer = VaultController(native);
        final phrase = RecordingPhraseService();
        final isSetup =
            scene == 'preparation' || scene.startsWith('protection-');
        final vault = MemoryVaultService(
          state: isSetup ? VaultState.empty : VaultState.locked,
          profile: isSetup ? null : 'android-strongbox',
        );
        final app = AppController(
          signer,
          vaultService: vault,
          passphraseService: PassphraseFake(),
          phraseService: phrase,
        );
        addTearDown(() {
          app.dispose();
          signer.dispose();
        });
        if (scene != 'loading') await app.refreshInventory();
        if (isSetup) {
          await app.begin();
          app.continueSetupIntroduction();
          if (scene != 'preparation') {
            final assessment = app.inspectProtection();
            if (scene != 'protection-pending') await assessment;
          }
        } else if (scene == 'device-guide' || scene == 'exposure-guide') {
          app.openRecoveryGuide(
            topic: scene == 'device-guide'
                ? RecoveryTopic.deviceFault
                : RecoveryTopic.phraseExposure,
          );
        } else if (scene == 'storage-fault' || scene.startsWith('phrase-')) {
          phrase.onLaunch = () async => throw scene == 'storage-fault'
              ? const CustodyFault.corrupt()
              : const NativeFailure('phrase_unavailable');
          app.openPhraseView();
          app.acknowledgePhrase(true);
          await app.launchPhraseView();
        }
        final boundary = GlobalKey();
        final theme = buildAppTheme(viewport.brightness).copyWith(
          platform: scene.endsWith('ios')
              ? TargetPlatform.iOS
              : TargetPlatform.android,
        );
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: theme,
              home: ProductShell(controller: app),
            ),
          ),
        );
        if (scene == 'loading') {
          await tester.pump(const Duration(milliseconds: 200));
          expect(find.text('Opening your wallet…'), findsNothing);
          await tester.pump(const Duration(milliseconds: 100));
          expect(find.text('Opening your wallet…'), findsOneWidget);
        } else if (scene == 'protection-pending') {
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 300));
        } else {
          await tester.pumpAndSettle();
        }
        if (scene == 'protection-details' || scene == 'phrase-support') {
          final label = scene == 'protection-details'
              ? 'See details'
              : 'Details for support';
          await tester.scrollUntilVisible(find.text(label), 200);
          await tester.pumpAndSettle();
          await tester.tap(
            scene == 'phrase-support'
                ? vaultControl(VaultSemanticIds.reviewSupportDetails)
                : vaultControl(VaultSemanticIds.setupProtectionDetails),
          );
          await tester.pumpAndSettle();
          expect(find.byType(BottomSheet), findsOneWidget);
          if (scene == 'protection-details') {
            expect(find.text('Checked by the app'), findsOneWidget);
            expect(find.text('Available'), findsWidgets);
            expect(find.text('Software observation'), findsNothing);
            expect(find.text('Primitive observed'), findsNothing);
          }
        }
        if (scene.startsWith('phrase-')) {
          expect(app.stage, AppStage.phraseView);
          expect(find.text('Viewing stopped'), findsOneWidget);
          expect(phrase.launches, hasLength(1));
        }
        final statusEvidence = <String, Object?>{};
        if (scene == 'phrase-failure') {
          final layoutFinder = find.byType(VaultShortStatusLayout);
          expect(layoutFinder, findsOneWidget);
          final layout = tester.widget<VaultShortStatusLayout>(layoutFinder);
          final usable = tester.getRect(layoutFinder);
          final content = tester.getRect(find.byWidget(layout.child));
          final scroll = tester.state<ScrollableState>(find.byType(Scrollable));
          if (content.height <= usable.height) {
            expect(content.center.dy, closeTo(usable.center.dy, 0.1));
            expect(scroll.position.maxScrollExtent, lessThanOrEqualTo(1));
          } else {
            expect(content.top, closeTo(usable.top, 0.1));
            expect(scroll.position.maxScrollExtent, greaterThan(0));
          }
          statusEvidence.addAll({
            'statusBodyHeight': usable.height,
            'statusContentHeight': content.height,
            'statusContentCenterY': content.center.dy,
            'usableBodyCenterY': usable.center.dy,
            'statusMaxScrollExtent': scroll.position.maxScrollExtent,
          });
        }
        if (scene == 'protection-ios') {
          expect(find.text('Device passcode'), findsNothing);
        }
        if (scene == 'protection-android') {
          expect(find.text('Secure chip'), findsNothing);
        }
        if (viewport.textScale == 1 &&
            !isSetup &&
            scene != 'protection-details' &&
            scene != 'phrase-support') {
          for (final element in find.byType(Scrollable).evaluate()) {
            final scroll =
                (element as StatefulElement).state as ScrollableState;
            expect(
              scroll.position.maxScrollExtent,
              lessThanOrEqualTo(1),
              reason: '$scene fits without scrolling',
            );
          }
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'setup-$scene',
          viewport: viewport,
          primaryControls: [
            if (scene == 'preparation' || scene == 'protection-pending')
              'Check my phone protection',
            if (scene == 'protection-android' || scene == 'protection-ios')
              'Create Wallet',
            if (scene == 'protection-unsupported') 'Check again',
            if (scene.startsWith('unlock-')) 'Unlock wallet',
            if (scene == 'device-guide' || scene == 'exposure-guide') 'Back',
            if (scene.startsWith('phrase-')) 'Slide to view Seed Phrase',
          ],
          evidence: {
            'scope': 'production widgets; public synthetic custody outcomes',
            'safeAreaTop': 47,
            'safeAreaBottom': 34,
            'authenticationExecuted': false,
            ...statusEvidence,
          },
        );
        if (scene == 'phrase-failure' && viewport.textScale > 1) {
          final dock = find.byType(ReviewApprovalDock);
          final dockRect = tester.getRect(dock);
          await tester.ensureVisible(
            vaultControl(VaultSemanticIds.reviewSupportDetails),
          );
          await tester.pumpAndSettle();
          expect(
            find.text('Details for support').hitTestable(),
            findsOneWidget,
          );
          expect(tester.getRect(dock), dockRect);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'setup-phrase-failure-bottom',
            viewport: viewport,
            primaryControls: ['Slide to view Seed Phrase'],
            evidence: {'fixedDockAfterScrolling': true, ...statusEvidence},
          );
        }
      });
    }
  }
}
