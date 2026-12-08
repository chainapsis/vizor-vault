import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/core/wallet/setup_metadata_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/features/setup/screens/how_it_works_screen.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/current_account_display_fixture.dart';
import 'support/design_capture.dart';

class _Presentation implements QrPresentationClient {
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
            final session =
                WalletSelectionController.latest ?? '0100000000000000';
            WalletSelectionController.observe(session);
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
                currentAccountDisplayFixture(walletStartHeight: height),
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
          if (scene == 'qr-month') {
            expect(
              find.byKey(const ValueKey('account-birthdate')),
              findsNothing,
            );
            expect(
              find.text('Pick when you first created this vault.'),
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
