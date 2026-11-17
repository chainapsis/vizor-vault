import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/connection_state_controller.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/readiness_result_screen.dart';
import 'package:vault/ui/vault_icon.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart' show loadCaptureFonts;

void main() {
  setUpAll(loadCaptureFonts);
  for (final available in [true, false]) {
    for (final connected in [true, false]) {
      testWidgets(
        'only key protection decides readiness: available=$available, connected=$connected',
        (tester) async {
          tester.view.physicalSize = const Size(393, 852);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final native = CustodyObservationNative()
            ..status = available ? 'available' : 'unsupported';
          final rig = RetirementRig(native: native)..empty();
          addTearDown(rig.dispose);
          await rig.app.refreshInventory();
          await rig.app.begin();
          rig.app.continueSetupIntroduction();
          await rig.app.inspectProtection();
          final fake = ConnectionFake()
            ..result = connected
                ? const ConnectionObservation(
                    support: ConnectionSupport.observed,
                    airplaneMode: ConnectionSetting.off,
                    wifi: ConnectionSetting.on,
                    bluetooth: ConnectionSetting.on,
                    usbDebugging: UsbDebuggingSetting.on,
                  )
                : quietConnections;
          final connections = ConnectionStateController(fake)
            ..onLifecycle(AppLifecycleState.resumed);
          addTearDown(connections.dispose);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: ReadinessResultScreen(
                controller: rig.app,
                setupMode: RecoveryMode.create,
                connectionState: connections,
                onDetails: () {},
                onOtherOptions: () {},
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text(available ? 'Good' : 'Not ready'), findsOneWidget);
          expect(
            find.text(
              available
                  ? ScreenCopy.phoneCanBeVault
                  : ScreenCopy.phoneCannotBeVault,
            ),
            findsOneWidget,
          );
          expect(
            find
                .text(available ? 'Create Wallet' : 'Check again')
                .hitTestable(),
            findsOneWidget,
          );
          expect(find.text('Check again'), findsOneWidget);
          expect(
            tester.widget<FilledButton>(find.byType(FilledButton)).onPressed,
            isNotNull,
          );
          if (connected) {
            expect(find.text('On'), findsNWidgets(2));
          }
          expect(find.text('8/10'), findsNothing);
          final reads = fake.reads, probes = native.probeCalls;
          await tester.tap(find.text('Check again'));
          await tester.pumpAndSettle();
          expect(fake.reads, reads + 1);
          expect(native.probeCalls, probes + 1);
          expect(rig.recovery.calls, isEmpty);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
  testWidgets(
    'large text keeps readiness actions and status within the viewport',
    (tester) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final rig = RetirementRig()..empty();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await rig.app.begin();
      rig.app.continueSetupIntroduction();
      await rig.app.inspectProtection();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ReadinessResultScreen(
            controller: rig.app,
            setupMode: RecoveryMode.create,
            onDetails: () {},
            onOtherOptions: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('See details'));
      await tester.pumpAndSettle();
      expect(find.text('See details').hitTestable(), findsOneWidget);
      expect(find.text('Check again').hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets('unavailable gauge keeps caution label below its arc', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final native = CustodyObservationNative()..status = 'unsupported';
    final rig = RetirementRig(native: native)..empty();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    await rig.app.begin();
    rig.app.continueSetupIntroduction();
    await rig.app.inspectProtection();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ReadinessResultScreen(
          controller: rig.app,
          setupMode: RecoveryMode.create,
          onDetails: () {},
          onOtherOptions: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final gauge = find.byWidgetPredicate(
      (widget) => widget is CustomPaint && widget.painter is ReadinessGauge,
    );
    final status = find.text('Not ready');
    expect(
      tester.getTopLeft(status).dy,
      greaterThanOrEqualTo(tester.getBottomLeft(gauge).dy),
    );
    expect(
      find.byWidgetPredicate(
        (widget) => widget is VaultIcon && widget.glyph == VaultGlyph.warning,
      ),
      findsNWidgets(2),
    );
    expect(tester.takeException(), isNull);
  });
  testWidgets('a complete iOS profile stacks without shrinking or truncation', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final native = CustodyObservationNative()
      ..platform = 'ios'
      ..profile = 'ios-keychain-device-passcode';
    final rig = RetirementRig(native: native)..empty();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    await rig.app.begin();
    await rig.app.inspectProtection();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.dark),
        home: ReadinessResultScreen(
          controller: rig.app,
          setupMode: RecoveryMode.restore,
          onDetails: () {},
          onOtherOptions: () {},
        ),
      ),
    );
    await tester.pumpAndSettle();
    final label = tester.getRect(find.text('Device protected'));
    final value = tester.getRect(find.text('iOS device-only Keychain'));
    expect(value.top, greaterThan(label.bottom));
    expect(value.left, label.left);
    final text = tester.widget<Text>(find.text('iOS device-only Keychain'));
    expect(text.style?.fontSize, 18);
    expect(text.maxLines, isNull);
    expect(find.text('Import Wallet'), findsOneWidget);
    expect(find.text('Check in Settings'), findsNWidgets(3));
    expect(tester.takeException(), isNull);
  });
}
