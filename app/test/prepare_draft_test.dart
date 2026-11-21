import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/screen_lock_advice_service.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/connection_state_controller.dart';
import 'package:vault/ui/prepare_screen.dart';
import 'package:vault/ui/app_controller.dart' show AppStage;

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart' show loadCaptureFonts;

class LockAdviceFake implements ScreenLockAdviceService {
  LockAdviceFake(this.value);
  final ScreenLockAdvice value;
  int reads = 0;
  @override
  Future<ScreenLockAdvice> read() async {
    reads++;
    return value;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(
    () =>
        messenger.setMockMethodCallHandler(PlatformNativeService.channel, null),
  );
  test(
    'screen-lock advice keeps malformed and unavailable observations unknown',
    () async {
      const service = PlatformScreenLockAdviceService();
      for (final (reply, expected) in <(Object?, ScreenLockAdvice)>[
        ({'version': 1, 'state': 'set'}, ScreenLockAdvice.set),
        ({'version': 1, 'state': 'notSet'}, ScreenLockAdvice.notSet),
        ({'version': 1, 'state': 'unknown'}, ScreenLockAdvice.unknown),
        ({'version': true, 'state': 'set'}, ScreenLockAdvice.unknown),
        ({'version': 1.0, 'state': 'set'}, ScreenLockAdvice.unknown),
        ({'version': 1, 'state': 'set', 'extra': 0}, ScreenLockAdvice.unknown),
        (null, ScreenLockAdvice.unknown),
      ]) {
        messenger.setMockMethodCallHandler(PlatformNativeService.channel, (
          call,
        ) async {
          expect(call.method, 'readScreenLockAdvice');
          expect(call.arguments, {'version': 1});
          return reply;
        });
        expect(await service.read(), expected);
      }
      messenger.setMockMethodCallHandler(
        PlatformNativeService.channel,
        (_) async => throw PlatformException(code: 'unavailable'),
      );
      expect(await service.read(), ScreenLockAdvice.unknown);
    },
  );
  test('every Settings target is an enum projection and cellular never claims unknown data off', () async {
    final targets = <Object?>[];
    messenger.setMockMethodCallHandler(PlatformNativeService.channel, (
      call,
    ) async {
      expect(call.method, 'openConnectionSettings');
      expect((call.arguments as Map).keys.toSet(), {'version', 'target'});
      targets.add((call.arguments as Map)['target']);
      return null;
    });
    const service = PlatformConnectionStateService(
      platform: TargetPlatform.android,
    );
    for (final target in ConnectionSettingsTarget.values) {
      await service.openSettings(target: target);
    }
    expect(
      targets,
      ConnectionSettingsTarget.values.map((e) => e.name).toList(),
    );
    for (final airplane in ConnectionSetting.values) {
      final o = ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: airplane,
        wifi: ConnectionSetting.off,
        bluetooth: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      );
      expect(
        o.cellular,
        airplane == ConnectionSetting.on
            ? ConnectionSetting.off
            : ConnectionSetting.unknown,
      );
    }
  });
  for (final brightness in Brightness.values) {
    testWidgets(
      'Prepare keeps manual checks advisory and all radio controls reachable $brightness',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        tester.view.physicalSize = const Size(393, 852);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        rig.empty();
        await rig.app.refreshInventory();
        await rig.app.begin();
        rig.app.continueSetupIntroduction();
        final fake = ConnectionFake();
        final connection = ConnectionStateController(fake)
          ..onLifecycle(AppLifecycleState.resumed);
        addTearDown(connection.dispose);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: PreparationScreen(
              controller: rig.app,
              connectionState: connection,
              screenLockAdvice: LockAdviceFake(ScreenLockAdvice.notSet),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          find.text(
            'Set a screen lock for this phone before you create a wallet.',
          ),
          findsOneWidget,
        );
        expect(find.text('Continue').hitTestable(), findsOneWidget);
        final action = tester.widget<FilledButton>(find.byType(FilledButton));
        expect(action.onPressed, isNotNull);
        for (final label in [
          'Check the latest system update',
          'Prepare pen & paper',
        ]) {
          final row = find.ancestor(
            of: find.text(label),
            matching: find.byType(InkWell),
          );
          expect(tester.getSize(row).height, greaterThanOrEqualTo(48));
          await tester.tap(find.text(label));
        }
        await tester.pump();
        for (final label in [
          'Cellular',
          'Wi-Fi',
          'Bluetooth',
          'Airplane Mode',
        ]) {
          await tester.tap(find.bySemanticsLabel(label));
          await tester.pump();
        }
        expect(fake.targets, [
          ConnectionSettingsTarget.cellular,
          ConnectionSettingsTarget.wifi,
          ConnectionSettingsTarget.bluetooth,
          ConnectionSettingsTarget.airplane,
        ]);
        final phase = rig.app.stage;
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        expect(find.text('Did you set your phone offline?'), findsOneWidget);
        expect(rig.app.stage, phase);
        await tester.tap(find.byTooltip('Close'));
        await tester.pumpAndSettle();
        expect(rig.app.stage, phase);
        await tester.tap(find.text('Continue'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('My phone is offline'));
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.protection);
        expect(rig.recovery.calls, isEmpty);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'confirmed radio activity keeps a neutral action reachable at 200 percent',
    (tester) async {
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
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
      final fake = ConnectionFake()
        ..result = const ConnectionObservation(
          support: ConnectionSupport.observed,
          airplaneMode: ConnectionSetting.off,
          wifi: ConnectionSetting.on,
          bluetooth: ConnectionSetting.unknown,
          usbDebugging: UsbDebuggingSetting.unknown,
        );
      final connection = ConnectionStateController(fake)
        ..onLifecycle(AppLifecycleState.resumed);
      addTearDown(connection.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: PreparationScreen(
            controller: rig.app,
            connectionState: connection,
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Continue'));
      await tester.pumpAndSettle();
      expect(find.text('My phone is offline'), findsNothing);
      await tester.tap(find.text('Continue').hitTestable());
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.protection);
      expect(connection.observation.wifi, ConnectionSetting.on);
    },
  );
  testWidgets(
    'iPhone unknown icons make no On/Off claim and show Control Center advice',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      final fake = ConnectionFake()..support = ConnectionSupport.staticOnly;
      final connection = ConnectionStateController(fake)
        ..onLifecycle(AppLifecycleState.resumed);
      addTearDown(connection.dispose);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: PreparationScreen(
            controller: rig.app,
            connectionState: connection,
            screenLockAdvice: LockAdviceFake(ScreenLockAdvice.unknown),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('On'), findsNothing);
      expect(find.text('Off'), findsNothing);
      await tester.ensureVisible(find.bySemanticsLabel('Wi-Fi'));
      await tester.tap(find.bySemanticsLabel('Wi-Fi'));
      await tester.pumpAndSettle();
      expect(
        find.text('Open Control Center and turn on Airplane Mode.'),
        findsOneWidget,
      );
      expect(fake.opens, 0);
      expect(fake.reads, 0);
    },
  );
}
