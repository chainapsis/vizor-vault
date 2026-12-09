import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/presentation/device_check_projection.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/setup/native/screen_lock_advice_client.dart';
import 'package:vizor_vault/features/setup/screens/setup_screens.dart';
import 'package:vizor_vault/features/setup/widgets/setup_device_check_groups.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

class _Lock implements ScreenLockAdviceClient {
  @override
  Future<ScreenLockAdvice> read() async => ScreenLockAdvice.set;
}

void main() {
  setUpAll(loadCaptureFonts);
  testWidgets(
    'Android grouped Settings targets advance as each unsafe fact is fixed',
    (tester) async {
      final targets = <ConnectionSettingsTarget>[];
      Future<void> mount(
        ConnectionObservation observation, {
        bool preparing = true,
      }) async {
        final checks = DeviceCheckProjection(
          observation: observation,
          support: observation.support,
          phonePasscode: ConnectionSetting.on,
          setup: true,
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: Scaffold(
              body: SingleChildScrollView(
                child: Column(
                  children: SetupDeviceCheckGroups(
                    checks: checks,
                    confirmed: (_) => true,
                    onToggle: (_) {},
                    preparing: preparing,
                    onOpenSettings: targets.add,
                  ).sections,
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
      }

      await mount(
        const ConnectionObservation(
          support: ConnectionSupport.observed,
          airplaneMode: ConnectionSetting.off,
          wifi: ConnectionSetting.on,
          bluetooth: ConnectionSetting.on,
          locationServices: ConnectionSetting.on,
          usbDebugging: UsbDebuggingSetting.unknown,
        ),
      );
      await tester.tap(find.text('Disconnect from all networks'));
      await tester.tap(find.text('Turn off Location Services & Bluetooth'));
      expect(targets, [
        ConnectionSettingsTarget.airplane,
        ConnectionSettingsTarget.location,
      ]);
      targets.clear();
      await mount(
        const ConnectionObservation(
          support: ConnectionSupport.observed,
          airplaneMode: ConnectionSetting.on,
          wifi: ConnectionSetting.on,
          bluetooth: ConnectionSetting.on,
          locationServices: ConnectionSetting.off,
          usbDebugging: UsbDebuggingSetting.unknown,
        ),
      );
      await tester.tap(find.text('Disconnect from all networks'));
      await tester.tap(find.text('Turn off Location Services & Bluetooth'));
      expect(targets, [
        ConnectionSettingsTarget.wifi,
        ConnectionSettingsTarget.bluetooth,
      ]);
      targets.clear();
      await mount(
        const ConnectionObservation(
          support: ConnectionSupport.observed,
          airplaneMode: ConnectionSetting.on,
          wifi: ConnectionSetting.off,
          bluetooth: ConnectionSetting.on,
          locationServices: ConnectionSetting.off,
          usbDebugging: UsbDebuggingSetting.unknown,
        ),
        preparing: false,
      );
      await tester.tap(find.text('Network & Bluetooth'));
      expect(targets, [ConnectionSettingsTarget.bluetooth]);
      await mount(quietConnections);
      expect(
        find.bySemanticsIdentifier(RegExp('vault.connection.setting.')),
        findsNothing,
      );
    },
  );
  testWidgets(
    'a new unknown sibling remains an actionable personal check on an unsafe result',
    (tester) async {
      final checks = DeviceCheckProjection(
        observation: const ConnectionObservation(
          support: ConnectionSupport.observed,
          airplaneMode: ConnectionSetting.on,
          wifi: ConnectionSetting.on,
          bluetooth: ConnectionSetting.unknown,
          locationServices: ConnectionSetting.off,
          usbDebugging: UsbDebuggingSetting.unknown,
        ),
        support: ConnectionSupport.observed,
        phonePasscode: ConnectionSetting.on,
        setup: true,
      );
      DeviceCheckId? toggled;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: Column(
                children: SetupDeviceCheckGroups(
                  checks: checks,
                  confirmed: (id) => id != DeviceCheckId.bluetooth,
                  onToggle: (id) => toggled = id,
                  preparing: false,
                ).sections,
              ),
            ),
          ),
        ),
      );
      expect(find.text('You confirm'), findsOneWidget);
      expect(find.text('You confirmed'), findsNothing);
      expect(find.text('Network & Bluetooth'), findsNothing);
      expect(find.text('Check manually'), findsNothing);
      await tester.tap(find.text('Turn off Bluetooth'));
      expect(toggled, DeviceCheckId.bluetooth);
    },
  );
  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final scene in ['prepare', 'pending', 'ready', 'warning']) {
      testWidgets('${platform.name} design Prepare $scene', (tester) async {
        const viewport = (
          name: '390-light',
          size: Size(390, 844),
          textScale: 1.0,
          brightness: Brightness.light,
        );
        configureCaptureViewport(tester, viewport, safeArea: true);
        final warning = scene == 'warning' || scene == 'prepare';
        final service = ConnectionFake();
        if (platform == TargetPlatform.iOS) {
          service.support = ConnectionSupport.iosPath;
          service.result = ConnectionObservation.networkPath(
            warning
                ? NetworkConnectionStatus.detected
                : NetworkConnectionStatus.notDetected,
            warning ? {ConnectionInterface.wifi} : {},
            warning ? ConnectionSetting.on : ConnectionSetting.off,
          );
        } else if (warning) {
          service.result = const ConnectionObservation(
            support: ConnectionSupport.observed,
            airplaneMode: ConnectionSetting.on,
            wifi: ConnectionSetting.on,
            bluetooth: ConnectionSetting.on,
            locationServices: ConnectionSetting.on,
            usbDebugging: UsbDebuggingSetting.unknown,
          );
        }
        final connections = ConnectionStateController(service)
          ..onLifecycle(AppLifecycleState.resumed);
        addTearDown(connections.dispose);
        final rig = RetirementRig(connections: connections)..empty();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        await rig.app.begin();
        rig.app.continueSetupIntroduction();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: ListenableBuilder(
                listenable: rig.app,
                builder: (_, _) => SetupPreparationScreen(
                  controller: rig.app,
                  connections: connections,
                  checking: rig.app.stage == AppStage.protection,
                  screenLockAdvice: _Lock(),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (scene != 'prepare') {
          await confirmPreparationChecks(tester);
          await rig.app.inspectProtection();
          await tester.pump();
          if (scene == 'pending') {
            await tester.pump(const Duration(milliseconds: 200));
          } else {
            for (var i = 0; i < 3; i++) {
              await tester.pump(const Duration(milliseconds: 420));
            }
            await tester.pumpAndSettle();
            expect(find.byType(ConfirmRow), findsNothing);
            expect(find.text('You confirmed'), findsOneWidget);
          }
        }
        if (platform == TargetPlatform.android) {
          final observed = tester
              .widgetList<StatusRow>(find.byType(StatusRow))
              .take(3)
              .toList();
          expect(observed.length, 3);
          expect(
            observed[1].label,
            scene == 'prepare'
                ? 'Disconnect from all networks'
                : 'Network & Bluetooth',
          );
          if (scene == 'pending') {
            expect(
              observed.map((row) => row.state),
              everyElement(CheckState.pending),
            );
          }
        } else {
          expect(find.text('Network & Bluetooth'), findsNothing);
          expect(find.text('Check manually'), findsNothing);
        }
        expect(tester.takeException(), isNull);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: '${platform.name}-$scene',
          viewport: viewport,
          primaryControls: [
            scene == 'prepare'
                ? 'Check this phone'
                : scene == 'warning'
                ? 'Check again'
                : 'Continue',
          ],
          evidence: {
            'publicFixtureOnly': true,
            'hostPlatformTheme': platform.name,
            'nativeDeviceFlowClaimed': false,
          },
        );
        await tester.pumpWidget(const SizedBox());
      });
    }
  }
}
