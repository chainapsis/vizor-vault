import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/semantics.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/features/home/screens/home_status_content.dart';

import 'support/vault_semantic_finders.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);
  setUp(() {
    ConnectionSignalPanel.debugDisableMotion = true;
    addTearDown(() => ConnectionSignalPanel.debugDisableMotion = false);
  });
  testWidgets(
    'a pending recheck does not offer the same active warning again',
    (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final native = CustodyObservationNative();
      final service = ConnectionFake()
        ..result = const ConnectionObservation(
          support: ConnectionSupport.observed,
          airplaneMode: ConnectionSetting.off,
          wifi: ConnectionSetting.on,
          bluetooth: ConnectionSetting.off,
          locationServices: ConnectionSetting.off,
          usbDebugging: UsbDebuggingSetting.unknown,
        );
      final connections = ConnectionStateController(service)
        ..onLifecycle(AppLifecycleState.resumed);
      addTearDown(connections.dispose);
      final rig = RetirementRig(native: native, connections: connections);
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await connections.refresh();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app, connectionState: connections),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      await tester.tap(vaultControl(VaultSemanticIds.homeConnectionWarning));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text(ScreenCopy.setPhoneOffline), findsNothing);
      expect(find.text('This phone is connected to a network'), findsOneWidget);
      expect(find.text(ScreenCopy.openLocationSettings), findsNothing);
      expect(find.text(ScreenCopy.homeLocationSettingsAdvice), findsNothing);
      final semantics = tester.ensureSemantics();
      try {
        final wifi = tester
            .getSemantics(find.text(ScreenCopy.turnOffWifi))
            .getSemanticsData();
        expect(wifi.label, contains(ScreenCopy.turnOffWifi));
        expect(wifi.label, contains('On'));
        expect(wifi.hasAction(SemanticsAction.tap), isTrue);
        final pending = Completer<ConnectionObservation>();
        addTearDown(() {
          if (!pending.isCompleted) pending.complete(service.result);
        });
        service.onRead = () => pending.future;
        final probes = native.probeCalls;
        await tester.tap(find.text('Check again'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 100));
        expect(find.text(ScreenCopy.homeCheckingConnection), findsOneWidget);
        expect(find.bySemanticsLabel(ScreenCopy.checkAgain), findsNothing);
        final check = tester
            .getSemantics(find.text(ScreenCopy.homeCheckingConnection))
            .getSemanticsData();
        expect(check.flagsCollection.isEnabled, Tristate.isFalse);
        expect(check.hasAction(SemanticsAction.tap), isFalse);
        expect(find.byType(HomeContent), findsOneWidget);
        expect(find.byType(HomeStatusContent), findsNothing);
        pending.complete(service.result);
        await tester.pumpAndSettle();
        expect(find.byType(BottomSheet), findsOneWidget);
        await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
        await tester.pumpAndSettle();
        await tester.pump(const Duration(seconds: 2));
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.byType(HomeContent), findsOneWidget);
        expect(rig.app.ignoredOfflineRisk, isFalse);
        expect(native.probeCalls, probes);
      } finally {
        semantics.dispose();
      }
    },
  );
  for (final size in const [Size(375, 812), Size(390, 844), Size(430, 932)]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'Offline check is read-only and Home remediation can open and recheck $size/$brightness',
        (t) async {
          t.view.physicalSize = size;
          t.view.devicePixelRatio = 1;
          addTearDown(t.view.reset);
          final semantics = t.ensureSemantics();
          try {
            final native = CustodyObservationNative();
            final service = ConnectionFake()
              ..result = const ConnectionObservation(
                support: ConnectionSupport.observed,
                airplaneMode: ConnectionSetting.off,
                wifi: ConnectionSetting.on,
                bluetooth: ConnectionSetting.on,
                usbDebugging: UsbDebuggingSetting.on,
              )
              ..onOpen = () async => throw StateError('public fixture');
            final connection = ConnectionStateController(service)
              ..onLifecycle(AppLifecycleState.resumed);
            addTearDown(connection.dispose);
            final rig = RetirementRig(native: native, connections: connection);
            addTearDown(rig.dispose);
            await rig.app.refreshInventory();
            await connection.refresh();
            await connection.openSettings();
            await t.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(brightness),
                home: ProductShell(
                  controller: rig.app,
                  connectionState: connection,
                ),
              ),
            );
            await t.pumpAndSettle();
            expect(find.byType(BottomSheet), findsNothing);
            await t.tap(vaultControl(VaultSemanticIds.homeConnectionWarning));
            await t.pumpAndSettle();
            expect(find.byType(BottomSheet), findsOneWidget);
            await t.tap(vaultControl(VaultSemanticIds.actionClose).last);
            await t.pumpAndSettle();
            expect(find.textContaining('Airplane Mode is off.'), findsNothing);
            expect(find.text('Open connection settings'), findsNothing);
            expect(find.byType(BottomSheet), findsNothing);
            expect(
              vaultControl(VaultSemanticIds.actionScanRequest),
              findsNothing,
            );
            expect(
              vaultControl(VaultSemanticIds.homeConnectionWarning),
              findsOneWidget,
            );
            rig.app.selectSection(AppSection.settings);
            await t.pumpAndSettle();
            final offline = vaultControl(VaultSemanticIds.settingsProtection);
            await Scrollable.ensureVisible(t.element(offline), alignment: .5);
            await t.pumpAndSettle();
            final rowData = t.getSemantics(offline).getSemanticsData();
            expect(rowData.label, contains('Offline check'));
            expect(rowData.hasAction(SemanticsAction.tap), isTrue);
            await t.tap(offline);
            await t.pumpAndSettle();
            expect(find.text('This phone is not offline'), findsOneWidget);
            expect(find.text('Network connection'), findsNothing);
            expect(
              t
                  .widgetList<StatusRow>(find.byType(StatusRow))
                  .map((row) => (row.label, row.value)),
              [('Airplane Mode', 'Off'), ('Wi-Fi', 'On'), ('Bluetooth', 'On')],
            );
            expect(
              t
                  .widgetList<ConfirmRow>(find.byType(ConfirmRow))
                  .map((row) => (row.label, row.checked)),
              [('Turn off Location Services', false)],
            );
            expect(find.text('Wi-Fi'), findsOneWidget);
            expect(find.text('Open connection settings'), findsNothing);
            await t.tap(find.text('Done'));
            await t.pumpAndSettle();
            expect(rig.app.section, AppSection.settings);
            await t.tap(vaultControl(VaultSemanticIds.actionBack));
            await t.pumpAndSettle();

            final warning = vaultControl(
              VaultSemanticIds.homeConnectionWarning,
            );
            expect(warning.hitTestable(), findsOneWidget);
            await t.tap(warning);
            await t.pumpAndSettle();
            expect(find.byType(BottomSheet), findsOneWidget);
            final open = find.byKey(
              const ValueKey('vault.connection.setting.wifi'),
            );
            final recheck = find.text('Check again');
            for (final action in [open, recheck]) {
              expect(action, findsOneWidget);
              await t.ensureVisible(action);
              await t.pumpAndSettle();
              expect(action.hitTestable(), findsOneWidget);
            }
            final opensBefore = service.opens;
            await t.ensureVisible(open);
            await t.tap(open);
            await t.pumpAndSettle();
            expect(service.opens, opensBefore + 1);
            final probesBefore = native.probeCalls;
            final readsBefore = service.reads;
            await t.ensureVisible(recheck);
            await t.tap(recheck);
            await t.pumpAndSettle();
            expect(service.reads, readsBefore + 1);
            expect(native.probeCalls, probesBefore);
            expect(find.byType(BottomSheet), findsOneWidget);
            await t.tap(vaultControl(VaultSemanticIds.actionClose).last);
            await t.pumpAndSettle();
            expect(find.byType(BottomSheet), findsNothing);
            expect(rig.app.section, AppSection.home);
            expect(t.takeException(), isNull);
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  }
}
