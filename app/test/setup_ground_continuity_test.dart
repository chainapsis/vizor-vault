import 'dart:async';

import 'package:vizor_vault/features/home/widgets/padlock_preload.dart';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/connectivity/presentation/device_check_projection.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/screens/setup_lock_screen.dart';
import 'package:vizor_vault/features/setup/screens/setup_screens.dart';
import 'package:vizor_vault/features/setup/screens/welcome_screen.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'setup_flow_controller_test.dart' show ControlledSetupClient;
import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        '${platform.name} public completed setup ground waits for inventory ${brightness.name}',
        (tester) async {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          final view = (
            name: '${platform.name}-375-${brightness.name}',
            size: const Size(375, 812),
            textScale: 1.0,
            brightness: brightness,
          );
          configureCaptureViewport(tester, view, safeArea: true);
          final native = ControlledSetupClient()
            ..continueReply = Completer<SetupFlowSnapshot>();
          final rig = RetirementRig(recoveryClient: native)..empty();
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            await rig.dispose();
          });
          await rig.app.refreshInventory();
          await rig.app.begin();
          rig.app.continueSetupIntroduction();
          await rig.app.inspectProtection();
          final running = rig.app.launchRecovery(RecoveryMode.create);
          final boundary = GlobalKey();
          await tester.pumpWidget(
            MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(brightness, platform: platform),
              home: RepaintBoundary(
                key: boundary,
                child: ProductShell(controller: rig.app),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.byType(SetupLockScreen), findsOneWidget);
          final continuation = rig.app.setupFlow.continueFlow();
          await tester.pump();
          final profile = rig.app.selectedProfile!;
          rig.vault
            ..state = VaultState.locked
            ..profile = profile.wireId;
          final inventory = Completer<VaultInventory>();
          rig.vault.onInventory = () => inventory.future;
          native.continueReply!.complete(
            native.receipt(SetupFlowPhase.completed),
          );
          await continuation;
          await tester.pumpAndSettle();
          expect(rig.app.setupFlow.active, isFalse);
          expect(rig.app.recoveryPresentationCovered, isTrue);
          expect(find.byType(SetupLockScreen), findsOneWidget);
          expect(find.byType(HomeContent), findsNothing);
          expect(rig.app.setupLockCanContinue, isFalse);
          expect(rig.app.setupFlowCanGoBack, isFalse);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'setup-completed-pending-inventory-ground',
            viewport: view,
            primaryControls: const [],
            evidence: const {
              'scope': 'Public setup result fixture; no credential or recovery words, no native creation claim',
            },
          );
          inventory.complete(
            VaultInventory.fromNative({
              'version': 1,
              'state': 'locked',
              'profile': profile.wireId,
              'recoveryEligible': true,
            }),
          );
          await running;
          await tester.pumpAndSettle();
          expect(find.byType(SetupLockScreen), findsNothing);
          expect(rig.app.recoveryPresentationCovered, isFalse);
          expect(find.byType(HomeContent), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
      for (final addition in [false, true]) {
        testWidgets(
          '${platform.name} public ${addition ? 'addition' : 'setup admission'} ground ${brightness.name}',
          (tester) async {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
            final view = (
              name: '${platform.name}-375-${brightness.name}',
              size: const Size(375, 812),
              textScale: 1.0,
              brightness: brightness,
            );
            configureCaptureViewport(tester, view, safeArea: true);
            final native = ControlledSetupClient()
              ..beginReply = Completer<SetupFlowSnapshot>();
            final rig = RetirementRig(recoveryClient: native);
            final transfer = Completer<WalletAdditionResult>();
            addTearDown(() async {
              await tester.pumpWidget(const SizedBox.shrink());
              if (!transfer.isCompleted) {
                transfer.complete(WalletAdditionResult.locked);
              }
              if (!native.beginReply!.isCompleted && native.owner != null) {
                native.beginReply!.complete(native.owner!);
              }
              await rig.dispose();
            });
            if (!addition) rig.empty();
            await rig.app.refreshInventory();
            if (addition) {
              await rig.app.addWallet();
              rig.app.continueAdditionIntroduction();
              rig.vault.onBeginAddition = () => transfer.future;
            } else {
              await rig.app.begin();
              rig.app.continueSetupIntroduction();
              await rig.app.inspectProtection();
              for (final id in DeviceCheckId.values) {
                rig.app.toggleSetupConfirmation(id);
              }
            }
            final boundary = GlobalKey();
            await tester.pumpWidget(
              MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(brightness, platform: platform),
                home: RepaintBoundary(
                  key: boundary,
                  child: ProductShell(controller: rig.app),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final origin = addition
                ? find.byType(WelcomeScreen)
                : find.byType(SetupPreparationScreen);
            expect(origin, findsOneWidget);
            final element = tester.element(origin);
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: addition ? 'addition-origin' : 'setup-admission-origin',
              viewport: view,
              primaryControls: const [],
              evidence: const {
                'scope': 'Public synthetic setup only; no credential or recovery words',
              },
            );
            final running = addition
                ? rig.app.begin()
                : rig.app.launchRecovery(RecoveryMode.create);
            await tester.pumpAndSettle();
            expect(rig.app.recoveryPresentationCovered, isTrue);
            expect(origin, findsOneWidget);
            expect(tester.element(origin), same(element));
            expect(find.byType(EditableText), findsNothing);
            expect(find.byType(SetupLockScreen), findsNothing);
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: addition
                  ? 'addition-pending-ground'
                  : 'setup-admission-pending-ground',
              viewport: view,
              primaryControls: const [],
              evidence: const {
                'scope': 'Public origin retained through held native result; no authorization bypass',
              },
            );
            if (addition) {
              expect(rig.vault.walletAdditions, 1);
              transfer.complete(WalletAdditionResult.locked);
              await running;
              expect(rig.app.stage, AppStage.checklist);
            } else {
              native.beginReply!.complete(native.owner!);
              await tester.pumpAndSettle();
              expect(find.byType(SetupLockScreen), findsOneWidget);
              await rig.app.setupFlow.cancel();
              await running;
              expect(native.cancellations, 1);
            }
            expect(tester.takeException(), isNull);
            await tester.pumpWidget(const SizedBox.shrink());
            PadlockPreload.debugReset();
          },
        );
      }
    }
  }
}
