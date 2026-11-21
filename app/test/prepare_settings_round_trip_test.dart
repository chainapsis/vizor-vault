import 'package:material_ui/material_ui.dart';

import 'dart:ui' show CheckedState;

import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/data/privacy_events.dart';
import 'package:vault/data/vault_service.dart';

import 'dart:async';

import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/connection_state_controller.dart';
import 'package:vault/ui/product_shell.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final restore in [false, true]) {
    for (final (label, target) in [
      ('Airplane Mode', ConnectionSettingsTarget.airplane),
      ('Wi-Fi', ConnectionSettingsTarget.wifi),
      ('Bluetooth', ConnectionSettingsTarget.bluetooth),
      ('Cellular', ConnectionSettingsTarget.cellular),
    ]) {
      testWidgets(
        'first-wallet Prepare keeps its checks after $target Settings, restore=$restore',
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
          final service = ConnectionFake();
          final connections = ConnectionStateController(service)
            ..onLifecycle(AppLifecycleState.resumed);
          addTearDown(connections.dispose);
          WalletSelectionRetirement? retired;
          final beforeResume =
              target == ConnectionSettingsTarget.airplane ||
              target == ConnectionSettingsTarget.bluetooth;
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
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: ProductShell(
                controller: rig.app,
                connectionState: connections,
              ),
            ),
          );
          await tester.pumpAndSettle();
          for (final text in [
            'Check the latest system update',
            'Prepare pen & paper',
          ]) {
            await tester.tap(find.text(text));
          }
          await tester.pump();
          final mode = rig.app.setupMode;
          await tester.tap(find.bySemanticsLabel(label));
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
          expect(await retired!.rendered, isTrue);
          expect(rig.app.stage, AppStage.checklist);
          expect(rig.app.setupIntroductionPending, isFalse);
          expect(rig.app.setupMode, mode);
          expect(find.byType(PreparationScreen), findsOneWidget);
          for (final text in [
            'Check the latest system update',
            'Prepare pen & paper',
          ]) {
            final step = find.ancestor(
              of: find.text(text),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is Semantics && widget.properties.checked != null,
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
          rig.app.onLifecycle(AppLifecycleState.resumed);
          await tester.pumpAndSettle();
          expect(rig.app.stage, AppStage.welcome);
        },
      );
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
        MaterialApp(home: ProductShell(controller: rig.app)),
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
