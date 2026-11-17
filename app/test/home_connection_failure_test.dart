import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/semantics.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/connection_state_controller.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/app_controller.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final size in const [Size(375, 812), Size(390, 844), Size(430, 932)]) {
    for (final brightness in Brightness.values) {
      testWidgets(
        'connection warnings stay in protection details $size/$brightness',
        (t) async {
          t.view.physicalSize = size;
          t.view.devicePixelRatio = 1;
          addTearDown(t.view.reset);
          final semantics = t.ensureSemantics();
          try {
            final native = CustodyObservationNative();
            final rig = RetirementRig(native: native);
            addTearDown(rig.dispose);
            await rig.app.refreshInventory();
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
            expect(find.textContaining('Airplane Mode is off.'), findsNothing);
            expect(find.text('Open connection settings'), findsNothing);
            expect(find.byType(BottomSheet), findsNothing);
            expect(find.text('Connect wallet').hitTestable(), findsOneWidget);
            rig.app.selectSection(AppSection.settings);
            await t.pumpAndSettle();
            final row = find.bySemanticsIdentifier(
              'vault.settings.protection_details',
            );
            expect(row, findsOneWidget);
            await t.ensureVisible(row);
            await t.pumpAndSettle();
            final rowData = t.getSemantics(row).getSemanticsData();
            expect(rowData.label, contains('Protection details'));
            expect(rowData.hasAction(SemanticsAction.tap), isTrue);
            await t.tapAt(t.getCenter(row));
            await t.pumpAndSettle();
            expect(find.byType(BottomSheet), findsOneWidget);
            expect(find.text('Open connection settings'), findsOneWidget);
            expect(find.textContaining('Airplane Mode'), findsWidgets);
            final open = find.bySemanticsIdentifier(
              'vault.settings.protection_details.open_settings',
            );
            final recheck = find.bySemanticsIdentifier(
              'vault.settings.protection_details.recheck',
            );
            final close = find.bySemanticsIdentifier('vault.action.close');
            for (final action in [open, recheck]) {
              expect(action, findsOneWidget);
              await t.ensureVisible(action);
              await t.pumpAndSettle();
              final data = t.getSemantics(action).getSemanticsData();
              expect(
                data.hasAction(SemanticsAction.tap),
                isTrue,
                reason: 'The identified text action must expose tap: $data',
              );
            }
            // The shared Close identifier keeps its existing native-peer contract.
            expect(close, findsOneWidget);
            final opensBefore = service.opens;
            await t.ensureVisible(open);
            await t.tapAt(t.getCenter(open));
            await t.pumpAndSettle();
            expect(service.opens, opensBefore + 1);
            final probesBefore = native.probeCalls;
            final readsBefore = service.reads;
            await t.ensureVisible(recheck);
            await t.tapAt(t.getCenter(recheck));
            await t.pumpAndSettle();
            expect(native.probeCalls, probesBefore + 1);
            expect(service.reads, readsBefore + 1);
            expect(find.byType(BottomSheet), findsOneWidget);
            await t.tapAt(t.getCenter(close));
            await t.pumpAndSettle();
            expect(find.byType(BottomSheet), findsNothing);
            expect(rig.app.section, AppSection.settings);
            expect(t.takeException(), isNull);
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  }
}
