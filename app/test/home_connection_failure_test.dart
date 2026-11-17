import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/connection_state_controller.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/app_controller.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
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
          final rig = RetirementRig();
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
          await t.scrollUntilVisible(find.text('Protection details'), 180);
          await t.tap(find.text('Protection details'));
          await t.pumpAndSettle();
          expect(find.text('Open connection settings'), findsOneWidget);
          expect(find.textContaining('Airplane Mode'), findsWidgets);
          expect(t.takeException(), isNull);
        },
      );
    }
  }
}
