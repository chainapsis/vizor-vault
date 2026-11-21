import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/qr_lifetime.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/screen_lock_advice_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/setup_metadata_service.dart';
import 'package:vault/data/wallet_selection_session.dart';
import 'package:vault/ui/account_screen.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/connection_state_controller.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/how_it_works_screen.dart';
import 'package:vault/ui/readiness_check_screen.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_ready_screen.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'prepare_draft_test.dart' show LockAdviceFake;
import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

class _Presentation implements QrPresentationService {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    binding.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'version': 1,
        'network': 1,
        'epoch': signerNetworkState.epoch + 1,
      },
    );
    await verifyNativeSignerNetwork();
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
  });
  for (final brightness in Brightness.values) {
    for (final (size, scale, profile) in [
      (const Size(393, 852), 1.0, '393'),
      (const Size(375, 812), 1.05, '375-105'),
      (const Size(320, 740), 2.0, '320-200'),
    ]) {
      final viewport = (
        name: '$profile-${brightness.name}',
        size: size,
        textScale: scale,
        brightness: brightness,
      );
      for (final scene in [
        'how',
        'prepare-ios',
        'prepare-android',
        'prepare-offline-ios',
        'prepare-offline-android',
        'checking',
        'result-ios',
        'result-android',
        'result-unavailable',
        'about-android',
        'about-ios',
        'about-unavailable',
        'ready',
        'connect-month',
        'connect-unknown',
        'qr-month',
        'qr-height',
      ]) {
        testWidgets('slice2 $scene ${viewport.name}', (tester) async {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          configureCaptureViewport(tester, viewport, safeArea: true);
          final native = CustodyObservationNative();
          if (scene.endsWith('ios')) {
            native.platform = 'ios';
            native.profile = 'ios-keychain-device-passcode';
          }
          if (scene.endsWith('-unavailable')) native.status = 'unsupported';
          final rig = RetirementRig(native: native);
          addTearDown(rig.dispose);
          final setup =
              !scene.startsWith('connect-') && !scene.startsWith('qr-');
          if (setup) rig.empty();
          await rig.app.refreshInventory();
          if (setup) {
            await rig.app.begin();
            rig.app.continueSetupIntroduction();
            if (scene.startsWith('result-') || scene.startsWith('about-')) {
              await rig.app.inspectProtection();
            }
          } else {
            final session = WalletSelectionSession.latest ?? '0100000000000000';
            WalletSelectionSession.observe(session);
            rig.app.setupMetadata = scene == 'connect-unknown'
                ? null
                : VaultSetupMetadata(
                    origin: VaultSetupOrigin.restored,
                    month: '2026-11',
                    startKind: scene == 'qr-height'
                        ? VaultWalletStartKind.height
                        : VaultWalletStartKind.month,
                    startValue: scene == 'qr-height' ? 419200 : 202205,
                    effectiveHeight: scene == 'qr-height' ? 419200 : 1643200,
                    network: PresentationNetwork.mainnet,
                    session: session,
                  );
            rig.app.setupMetadataKnown = true;
            rig.app.openAccountReveal();
            if (scene.startsWith('qr-')) {
              final height = rig.app.setupMetadata!.effectiveHeight!;
              expect(kSignerNetwork, 'mainnet');
              final display = AccountDisplay.fromNative(
                jsonDecode(
                  File('test/fixtures/wallet-start/$height.json')
                      .readAsStringSync(),
                ) as Map<String, dynamic>,
                lifetime: const UntimedQrLifetime(),
              );
              rig.account.onReveal = () async => display;
              rig.app.acknowledgeAccount(true);
              await rig.app.revealAccount();
              expect(
                rig.app.accountDisplay,
                isNotNull,
                reason:
                    'stage=${rig.app.stage}, locked=${rig.app.hasLockedVault}, context=${rig.app.hasViewingContext}, message=${rig.app.accountMessage}, calls=${rig.account.reveals.length}',
              );
              expect(rig.app.accountDisplay!.walletStartHeight, height);
            }
          }
          final service = ConnectionFake();
          if (scene.endsWith('ios')) {
            service.support = ConnectionSupport.staticOnly;
          }
          service.result = const ConnectionObservation(
            support: ConnectionSupport.observed,
            airplaneMode: ConnectionSetting.off,
            wifi: ConnectionSetting.on,
            bluetooth: ConnectionSetting.off,
            usbDebugging: UsbDebuggingSetting.unknown,
          );
          final connections = ConnectionStateController(service)
            ..onLifecycle(AppLifecycleState.resumed);
          addTearDown(connections.dispose);
          final child = switch (scene) {
            'how' => HowItWorksScreen(onBack: () {}, onContinue: () {}),
            'prepare-ios' ||
            'prepare-android' ||
            'prepare-offline-ios' ||
            'prepare-offline-android' => PreparationScreen(
              controller: rig.app,
              connectionState: connections,
              screenLockAdvice: LockAdviceFake(ScreenLockAdvice.set),
            ),
            'checking' => ReadinessCheckScreen(onBack: () {}),
            'ready' => VaultReadyScreen(onOpen: () {}),
            'result-ios' ||
            'result-android' ||
            'result-unavailable' ||
            'about-android' ||
            'about-ios' ||
            'about-unavailable' => ProtectionScreen(
              controller: rig.app,
              setupMode: RecoveryMode.restore,
              connectionState: connections,
              screenLockAdvice: LockAdviceFake(ScreenLockAdvice.set),
            ),
            _ => AccountScreen(
              controller: rig.app,
              presentationService: _Presentation(),
            ),
          };
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(brightness).copyWith(
                  platform: scene.endsWith('ios')
                      ? TargetPlatform.iOS
                      : TargetPlatform.android,
                ),
                home: child,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          if (scene.startsWith('prepare-offline-')) {
            await tester.tap(
              vaultControl(VaultSemanticIds.setupCheckProtection),
            );
            await tester.pumpAndSettle();
            expect(find.text(ScreenCopy.confirmOffline), findsOneWidget);
            expect(
              vaultControl(VaultSemanticIds.setupConfirmOffline),
              findsOneWidget,
            );
          }
          if (scene.startsWith('about-')) {
            final opener = vaultControl(
              VaultSemanticIds.setupProtectionDetails,
            );
            if (size.width == 393 && scene != 'about-unavailable') {
              expect(opener.hitTestable(), findsOneWidget);
            }
            await tester.ensureVisible(opener);
            await tester.pumpAndSettle();
            await tester.tap(opener);
            await tester.pumpAndSettle();
            expect(find.text(ScreenCopy.aboutReadiness), findsOneWidget);
            expect(
              vaultControl(VaultSemanticIds.settingsRecheck),
              findsOneWidget,
            );
          }
          if (scene == 'ready') expect(find.byTooltip('Back'), findsNothing);
          if (scene == 'qr-month') {
            expect(
              find.byKey(const ValueKey('account-birthdate')),
              findsOneWidget,
            );
          }
          if (scene == 'qr-height') {
            expect(
              find.byKey(const ValueKey('account-birthdate')),
              findsNothing,
            );
          }
          final actions = switch (scene) {
            'how' => [ScreenCopy.continueAction],
            'prepare-ios' || 'prepare-android' => [ScreenCopy.continueAction],
            'prepare-offline-ios' => [ScreenCopy.offlineAcknowledgement],
            'prepare-offline-android' => [ScreenCopy.continueAction],
            'ready' => [ScreenCopy.continueAction],
            'result-ios' || 'result-android' => [ScreenCopy.importWalletAction],
            'result-unavailable' => [ScreenCopy.checkAgain],
            'about-ios' ||
            'about-android' ||
            'about-unavailable' => [ScreenCopy.checkAgain],
            'checking' => <String>[],
            'connect-month' || 'connect-unknown' => [ScreenCopy.readyShowMyQr],
            _ => [ScreenCopy.done],
          };
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: scene,
            viewport: viewport,
            primaryControls: actions,
            evidence: {
              'publicFixturesOnly': true,
              'surface':
                  'production widgets; shipped fonts and exported assets',
            },
          );
          final scrolls = find.byType(Scrollable);
          if (scrolls.evaluate().isNotEmpty) {
            final scroll = tester
                .state<ScrollableState>(
                  scene.startsWith('about-') ? scrolls.last : scrolls.first,
                )
                .position;
            if (scroll.maxScrollExtent > 0) {
              scroll.jumpTo(scroll.maxScrollExtent);
              await tester.pumpAndSettle();
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: '$scene-bottom',
                viewport: viewport,
                primaryControls: actions,
              );
            }
          }
          await tester.pumpWidget(const SizedBox.shrink());
          if (scene.startsWith('qr-')) await rig.app.closeAccountReveal();
        });
      }
    }
  }
}
