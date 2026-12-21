import 'package:vizor_vault/core/native/session_state.dart';
import 'package:material_ui/material_ui.dart';

import 'dart:ui' show CheckedState;

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'dart:async';

import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/setup/screens/setup_screens.dart';
import 'package:vizor_vault/app/product_shell.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final result in [false, true]) {
    for (final target in [
      ConnectionSettingsTarget.airplane,
      ConnectionSettingsTarget.wifi,
      ConnectionSettingsTarget.bluetooth,
      ConnectionSettingsTarget.location,
    ]) {
      for (final restore in [false, true]) {
        for (final beforeResume in [false, true]) {
          testWidgets(
            'Prepare keeps checks after $target Settings, result=$result restore=$restore retirementBeforeResume=$beforeResume',
            (tester) async {
              tester.view.physicalSize = const Size(393, 852);
              tester.view.devicePixelRatio = 1;
              addTearDown(tester.view.reset);
              final rig = RetirementRig()..empty();
              addTearDown(rig.dispose);
              await rig.app.refreshInventory();
              if (restore) {
                await rig.app.beginRestore();
              } else {
                await rig.app.begin();
              }
              rig.app.continueSetupIntroduction();
              final service = ConnectionFake()
                ..result = ConnectionObservation(
                  support: ConnectionSupport.observed,
                  airplaneMode: target == ConnectionSettingsTarget.airplane
                      ? ConnectionSetting.off
                      : ConnectionSetting.on,
                  wifi: target == ConnectionSettingsTarget.wifi
                      ? ConnectionSetting.on
                      : ConnectionSetting.off,
                  bluetooth: target == ConnectionSettingsTarget.bluetooth
                      ? ConnectionSetting.on
                      : ConnectionSetting.off,
                  locationServices: target == ConnectionSettingsTarget.location
                      ? ConnectionSetting.on
                      : ConnectionSetting.off,
                  usbDebugging: UsbDebuggingSetting.unknown,
                );
              final connections = ConnectionStateController(service)
                ..onLifecycle(AppLifecycleState.resumed);
              addTearDown(connections.dispose);
              SessionState? retired;
              service.onOpen = () async {
                if (beforeResume) {
                  retired = rig.walletSelections.retire(1);
                }
                for (final state in [
                  AppLifecycleState.inactive,
                  AppLifecycleState.hidden,
                  AppLifecycleState.paused,
                ]) {
                  connections.onLifecycle(state);
                  rig.app.onLifecycle(state);
                }
              };
              final boundary = GlobalKey();
              await tester.pumpWidget(
                RepaintBoundary(
                  key: boundary,
                  child: MaterialApp(
                    debugShowCheckedModeBanner: false,
                    theme: buildAppTheme(
                      Brightness.light,
                      platform: TargetPlatform.android,
                    ),
                    home: ProductShell(
                      controller: rig.app,
                      connectionState: connections,
                    ),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              for (final text in ['Update the system', 'Have pen and paper']) {
                await tester.tap(find.text(text));
              }
              await tester.pump();
              if (result) {
                await rig.app.inspectProtection();
                await tester.pumpAndSettle();
                for (var i = 0; i < 4; i++) {
                  await tester.pump(const Duration(milliseconds: 420));
                }
                expect(rig.app.stage, AppStage.protection);
              }
              final expectedStage = rig.app.stage;
              final mode = rig.app.setupMode;
              final setting = vaultControl(
                'vault.connection.setting.${target.name}',
              );
              if (target == ConnectionSettingsTarget.wifi &&
                  !restore &&
                  !beforeResume) {
                await tester.pumpAndSettle();
                await captureDesignSurface(
                  tester,
                  boundaryKey: boundary,
                  scenario: result
                      ? 'android-prepare-result-settings'
                      : 'android-prepare-settings',
                  viewport: (
                    name: '393x852',
                    size: const Size(393, 852),
                    textScale: 1,
                    brightness: Brightness.light,
                  ),
                  primaryControls: [
                    'Turn on Airplane Mode',
                    'Turn off Wi-Fi',
                    'Turn off Bluetooth',
                    'Turn off Location Services',
                  ],
                  evidence: {
                    'stage': rig.app.stage.name,
                    'emptyPublicSetup': true,
                  },
                );
              }
              await tester.ensureVisible(setting);
              await tester.tap(setting);
              await tester.pumpAndSettle();
              expect(service.targets, [target]);
              final reads = service.reads;
              service.result = const ConnectionObservation(
                support: ConnectionSupport.observed,
                airplaneMode: ConnectionSetting.off,
                wifi: ConnectionSetting.on,
                bluetooth: ConnectionSetting.off,
                usbDebugging: UsbDebuggingSetting.unknown,
              );
              connections.onLifecycle(AppLifecycleState.resumed);
              rig.app.onLifecycle(AppLifecycleState.resumed);
              if (!beforeResume) {
                retired = rig.walletSelections.retire(1);
              }
              await tester.pumpAndSettle();
              expect(retired!.revision, greaterThan(0));
              expect(rig.app.stage, expectedStage);
              expect(rig.app.setupIntroductionPending, isFalse);
              expect(rig.app.setupMode, mode);
              expect(find.byType(SetupPreparationScreen), findsOneWidget);
              for (final text in ['Update the system', 'Have pen and paper']) {
                final step = find.ancestor(
                  of: find.text(text),
                  matching: find.byWidgetPredicate(
                    (widget) =>
                        widget is Semantics &&
                        widget.properties.checked != null,
                    description: 'checked setup step semantics',
                  ),
                );
                expect(step, findsOneWidget);
                expect(
                  tester
                      .getSemantics(step)
                      .getSemanticsData()
                      .flagsCollection
                      .isChecked,
                  CheckedState.isTrue,
                );
              }
              expect(service.reads, reads + 1);
              expect(connections.observation.wifi, ConnectionSetting.on);
              expect(rig.recovery.calls, isEmpty);
              expect(tester.takeException(), isNull);
              // The visit is over: a later ordinary background is not exempted.
              rig.app.onLifecycle(AppLifecycleState.hidden);
              rig.app.onLifecycle(AppLifecycleState.paused);
              rig.walletSelections.retire(2);
              rig.app.onLifecycle(AppLifecycleState.resumed);
              await tester.pumpAndSettle();
              expect(rig.app.stage, AppStage.welcome);
            },
          );
        }
      }
    }
  }
  testWidgets(
    'an added-wallet Settings visit still retires its one-use admission',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await rig.app.addWallet();
      await rig.app.begin();
      rig.app.continueSetupIntroduction();
      final before = rig.app.walletPresentationEpoch;
      final opening = Completer<VaultEntryResult>();
      rig.vault.onEntry = () => opening.future;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await rig.app.openPreparationSettings(() async {
        rig.walletSelections.retire(1);
        rig.app.onLifecycle(AppLifecycleState.hidden);
        rig.app.onLifecycle(AppLifecycleState.paused);
        return true;
      });
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(rig.app.walletPresentationEpoch, greaterThan(before));
      expect(rig.app.hasWalletAdditionRoute, isFalse);
      expect(rig.app.stage, AppStage.loading);
      expect(rig.vault.authenticatedInspections, greaterThanOrEqualTo(2));
      opening.complete(const VaultEntryCancelled());
      await tester.pumpAndSettle();
      expect(rig.app.stage, isNot(AppStage.checklist));
      expect(rig.recovery.calls, isEmpty);
    },
  );
  testWidgets(
    'a panel without a retirement event cannot retain a later background',
    (tester) async {
      final rig = RetirementRig()..empty();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await rig.app.begin();
      rig.app.continueSetupIntroduction();
      await rig.app.openPreparationSettings(() async {
        rig.app.onLifecycle(AppLifecycleState.inactive);
        return true;
      });
      rig.app.onLifecycle(AppLifecycleState.resumed);
      expect(rig.app.stage, AppStage.checklist);
      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.app.onLifecycle(AppLifecycleState.paused);
      rig.walletSelections.retire(1);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.welcome);
    },
  );
  testWidgets('a failed Settings open cannot exempt a later background', (
    tester,
  ) async {
    final rig = RetirementRig()..empty();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    await rig.app.begin();
    rig.app.continueSetupIntroduction();
    await rig.app.openPreparationSettings(() async => false);
    rig.app.onLifecycle(AppLifecycleState.hidden);
    rig.walletSelections.retire(1);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(rig.app.stage, AppStage.welcome);
  });
  testWidgets(
    'a Settings callback outside Prepare cannot affect private lifecycle',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      var opened = false;
      await rig.app.openPreparationSettings(() async {
        opened = true;
        return true;
      });
      expect(opened, isFalse);
      final before = rig.app.walletPresentationEpoch;
      rig.walletSelections.retire(1);
      await tester.pump();
      expect(rig.app.walletPresentationEpoch, greaterThan(before));
    },
  );
}
