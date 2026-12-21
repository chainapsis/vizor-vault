import 'support/setup_test_steps.dart';

import 'dart:async';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/core/design/widgets/step_progress.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/presentation/device_check_projection.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';
import 'package:vizor_vault/features/connectivity/widgets/device_check_groups.dart';
import 'package:vizor_vault/features/settings/screens/settings_screen.dart';
import 'package:vizor_vault/features/setup/native/screen_lock_advice_client.dart';
import 'package:vizor_vault/features/setup/screens/setup_screens.dart';

import 'prepare_platform_capability_test.dart' show LockAdviceFake;
import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final setup in [false, true]) {
      testWidgets(
        'shared observed and personal headings on $platform setup=$setup',
        (tester) async {
          final observation = platform == TargetPlatform.iOS
              ? const ConnectionObservation.networkPath(
                  NetworkConnectionStatus.detected,
                  {ConnectionInterface.wifi},
                  ConnectionSetting.unknown,
                )
              : const ConnectionObservation(
                  support: ConnectionSupport.observed,
                  airplaneMode: ConnectionSetting.unknown,
                  wifi: ConnectionSetting.on,
                  bluetooth: ConnectionSetting.unknown,
                  locationServices: ConnectionSetting.off,
                  usbDebugging: UsbDebuggingSetting.unknown,
                );
          final checks = DeviceCheckProjection(
            observation: observation,
            support: observation.support,
            setup: setup,
          );
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: Scaffold(
                body: SingleChildScrollView(
                  child: DeviceCheckGroups(
                    checks: checks,
                    confirmed: (_) => false,
                    onToggle: (_) {},
                    setup: setup,
                  ),
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(find.text('Vizor Vault checks'), findsOneWidget);
          expect(find.text('You confirm'), findsOneWidget);
          expect(
            tester.getBottomLeft(find.text('Vizor Vault checks')).dy,
            lessThan(tester.getTopLeft(find.byType(StatusRow).first).dy),
          );
          expect(
            tester.getBottomLeft(find.text('You confirm')).dy,
            lessThan(tester.getTopLeft(find.byType(ConfirmRow).first).dy),
          );
        },
      );
    }
  }

  test(
    'Android reports individual known switches with Airplane safety inverted',
    () {
      final checks = DeviceCheckProjection(
        observation: quietConnections,
        support: ConnectionSupport.observed,
        phonePasscode: ConnectionSetting.on,
        setup: true,
      );
      expect(checks.observed, [
        (id: DeviceCheckId.phonePasscode, value: DeviceCheckValue.on),
        (id: DeviceCheckId.airplaneMode, value: DeviceCheckValue.on),
        (id: DeviceCheckId.wifi, value: DeviceCheckValue.off),
        (id: DeviceCheckId.bluetooth, value: DeviceCheckValue.off),
        (id: DeviceCheckId.locationServices, value: DeviceCheckValue.off),
      ]);
      expect(checks.manual, [DeviceCheckId.systemUpdate, DeviceCheckId.paper]);
      expect(
        deviceCheckIsSafe((
          id: DeviceCheckId.airplaneMode,
          value: DeviceCheckValue.on,
        )),
        isTrue,
      );
      expect(
        deviceCheckIsSafe((
          id: DeviceCheckId.airplaneMode,
          value: DeviceCheckValue.off,
        )),
        isFalse,
      );
      expect(
        deviceCheckIsSafe((id: DeviceCheckId.wifi, value: DeviceCheckValue.on)),
        isFalse,
      );
      expect(
        deviceCheckIsSafe((
          id: DeviceCheckId.wifi,
          value: DeviceCheckValue.off,
        )),
        isTrue,
      );
    },
  );

  test('partial Android unknowns cannot become Off or mask a known risk', () {
    final checks = DeviceCheckProjection(
      observation: const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.off,
        wifi: ConnectionSetting.unknown,
        bluetooth: ConnectionSetting.on,
        locationServices: ConnectionSetting.unknown,
        usbDebugging: UsbDebuggingSetting.unknown,
      ),
      support: ConnectionSupport.observed,
      phonePasscode: ConnectionSetting.unknown,
      setup: true,
    );
    expect(checks.observed, [
      (id: DeviceCheckId.airplaneMode, value: DeviceCheckValue.off),
      (id: DeviceCheckId.bluetooth, value: DeviceCheckValue.on),
    ]);
    expect(checks.observed.where(deviceCheckIsSafe), isEmpty);
    expect(checks.manual, [
      DeviceCheckId.phonePasscode,
      DeviceCheckId.wifi,
      DeviceCheckId.locationServices,
      DeviceCheckId.systemUpdate,
      DeviceCheckId.paper,
    ]);
    // Android's switch readings never invent a network-path or cellular fact.
    expect(
      checks.observed.map((fact) => fact.id),
      isNot(contains(DeviceCheckId.networkPath)),
    );
  });

  test(
    'iOS detected path is a path fact, not Wi-Fi power or Airplane state',
    () {
      final checks = DeviceCheckProjection(
        observation: const ConnectionObservation.networkPath(
          NetworkConnectionStatus.detected,
          {ConnectionInterface.wifi},
          ConnectionSetting.off,
        ),
        support: ConnectionSupport.iosPath,
        setup: true,
      );
      expect(checks.observed, [
        (id: DeviceCheckId.networkPath, value: DeviceCheckValue.detected),
        (id: DeviceCheckId.locationServices, value: DeviceCheckValue.off),
      ]);
      expect(checks.manual, [
        DeviceCheckId.airplaneMode,
        DeviceCheckId.wifi,
        DeviceCheckId.bluetooth,
        DeviceCheckId.systemUpdate,
        DeviceCheckId.paper,
      ]);
      expect(deviceCheckIsSafe(checks.observed.first), isFalse);
    },
  );

  test(
    'iOS no detected path does not claim that unobserved radios are Off',
    () {
      final checks = DeviceCheckProjection(
        observation: const ConnectionObservation.networkPath(
          NetworkConnectionStatus.notDetected,
        ),
        support: ConnectionSupport.iosPath,
      );
      expect(checks.observed, [
        (id: DeviceCheckId.networkPath, value: DeviceCheckValue.notDetected),
      ]);
      expect(checks.manual, [
        DeviceCheckId.airplaneMode,
        DeviceCheckId.wifi,
        DeviceCheckId.bluetooth,
        DeviceCheckId.locationServices,
      ]);
      expect(deviceCheckIsSafe(checks.observed.single), isTrue);
    },
  );

  test('null observations and static-only support retain personal checks', () {
    final missing = DeviceCheckProjection(
      observation: null,
      support: ConnectionSupport.iosPath,
      phonePasscode: ConnectionSetting.unknown,
      setup: true,
    );
    expect(missing.observed, isEmpty);
    expect(missing.manual, [
      DeviceCheckId.phonePasscode,
      DeviceCheckId.networkPath,
      DeviceCheckId.airplaneMode,
      DeviceCheckId.wifi,
      DeviceCheckId.bluetooth,
      DeviceCheckId.locationServices,
      DeviceCheckId.systemUpdate,
      DeviceCheckId.paper,
    ]);
    final unsupported = DeviceCheckProjection(
      observation: const ConnectionObservation(
        support: ConnectionSupport.staticOnly,
        airplaneMode: ConnectionSetting.on,
        wifi: ConnectionSetting.off,
        bluetooth: ConnectionSetting.off,
        locationServices: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      ),
      support: ConnectionSupport.staticOnly,
    );
    expect(unsupported.observed, isEmpty);
    expect(unsupported.manual, [
      DeviceCheckId.airplaneMode,
      DeviceCheckId.wifi,
      DeviceCheckId.bluetooth,
      DeviceCheckId.locationServices,
    ]);
    final missingAndroid = DeviceCheckProjection(
      observation: null,
      support: ConnectionSupport.observed,
    );
    expect(missingAndroid.observed, isEmpty);
    expect(missingAndroid.manual, [
      DeviceCheckId.airplaneMode,
      DeviceCheckId.wifi,
      DeviceCheckId.bluetooth,
      DeviceCheckId.locationServices,
    ]);
  });

  test(
    'a known absent phone passcode stays a warning rather than a checkbox',
    () {
      final checks = DeviceCheckProjection(
        observation: quietConnections,
        support: ConnectionSupport.observed,
        phonePasscode: ConnectionSetting.off,
        setup: true,
      );
      expect(checks.observed.first, (
        id: DeviceCheckId.phonePasscode,
        value: DeviceCheckValue.off,
      ));
      expect(deviceCheckIsSafe(checks.observed.first), isFalse);
      expect(checks.manual, [DeviceCheckId.systemUpdate, DeviceCheckId.paper]);
    },
  );

  test(
    'failed observation reads produce manual checks, never false Off results',
    () async {
      final service = ConnectionFake()
        ..onRead = () async => throw StateError('observation unavailable');
      final connections = ConnectionStateController(service)
        ..onLifecycle(AppLifecycleState.resumed);
      addTearDown(connections.dispose);
      await connections.refresh();
      final checks = DeviceCheckProjection(
        observation: connections.observation,
        support: ConnectionSupport.observed,
      );
      expect(checks.observed, isEmpty);
      expect(checks.manual, [
        DeviceCheckId.airplaneMode,
        DeviceCheckId.wifi,
        DeviceCheckId.bluetooth,
        DeviceCheckId.locationServices,
      ]);
    },
  );

  testWidgets(
    'iOS preparation displays path status without inventing radio Off facts',
    (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final service = ConnectionFake()
        ..support = ConnectionSupport.iosPath
        ..result = const ConnectionObservation.networkPath(
          NetworkConnectionStatus.detected,
          {ConnectionInterface.wifi},
          ConnectionSetting.off,
        );
      final connections = ConnectionStateController(service)
        ..onLifecycle(AppLifecycleState.resumed);
      addTearDown(connections.dispose);
      final rig = RetirementRig(connections: connections)..empty();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await rig.app.begin();
      rig.app.continueSetupIntroduction();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light, platform: TargetPlatform.iOS),
          home: SetupPreparationScreen(
            controller: rig.app,
            connections: connections,
            screenLockAdvice: LockAdviceFake(ScreenLockAdvice.unknown),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('Vizor Vault checks'), findsOneWidget);
      expect(find.text('You confirm'), findsOneWidget);
      expect(
        tester
            .widgetList<StatusRow>(find.byType(StatusRow))
            .map((row) => (row.label, row.value)),
        [
          ('Network connection', 'Detected'),
          ('Turn off Location Services', 'Off'),
        ],
      );
      expect(
        tester
            .widgetList<ConfirmRow>(find.byType(ConfirmRow))
            .map((row) => row.label),
        [
          'Set a phone passcode',
          'Turn on Airplane mode',
          'Turn off Wi-Fi',
          'Turn off Bluetooth',
          'Update the system',
          'Have pen and paper',
        ],
      );
      expect(
        vaultControl(VaultSemanticIds.setupConfirmPhonePasscode),
        findsOneWidget,
      );
      expect(vaultControl(VaultSemanticIds.setupConfirmOffline), findsNothing);
      service.result = const ConnectionObservation.networkPath(
        NetworkConnectionStatus.notDetected,
        {},
        ConnectionSetting.off,
      );
      await connections.refresh();
      await tester.pump(const Duration(milliseconds: 450));
      expect(
        tester
            .widgetList<StatusRow>(find.byType(StatusRow))
            .map((row) => (row.label, row.value)),
        [
          ('Network connection', 'Not detected'),
          ('Turn off Location Services', 'Off'),
        ],
      );
      expect(vaultControl(VaultSemanticIds.setupConfirmWifi), findsOneWidget);
      expect(
        vaultControl(VaultSemanticIds.setupConfirmAirplane),
        findsOneWidget,
      );
      expect(
        vaultControl(VaultSemanticIds.setupConfirmBluetooth),
        findsOneWidget,
      );
      expect(rig.recovery.calls, isEmpty);
      expect(service.opens, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );

  for (final ios in [false, true]) {
    testWidgets(
      'Prepare retains partial and unknown manual identities: ios=$ios',
      (tester) async {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        final service = ConnectionFake()
          ..support = ios
              ? ConnectionSupport.iosPath
              : ConnectionSupport.observed
          ..result = ios
              ? const ConnectionObservation.unknown(ConnectionSupport.iosPath)
              : const ConnectionObservation(
                  support: ConnectionSupport.observed,
                  airplaneMode: ConnectionSetting.unknown,
                  wifi: ConnectionSetting.off,
                  bluetooth: ConnectionSetting.unknown,
                  locationServices: ConnectionSetting.off,
                  usbDebugging: UsbDebuggingSetting.unknown,
                );
        final connections = ConnectionStateController(service)
          ..onLifecycle(AppLifecycleState.resumed);
        addTearDown(connections.dispose);
        final rig = RetirementRig(connections: connections)..empty();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        await rig.app.begin();
        rig.app.continueSetupIntroduction();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: ios ? TargetPlatform.iOS : TargetPlatform.android,
            ),
            home: ListenableBuilder(
              listenable: rig.app,
              builder: (_, _) => SetupPreparationScreen(
                controller: rig.app,
                connections: connections,
                screenLockAdvice: LockAdviceFake(
                  ios ? ScreenLockAdvice.unknown : ScreenLockAdvice.set,
                ),
              ),
            ),
          ),
        );
        await tester.pump(const Duration(seconds: 1));
        await tester.pumpAndSettle();
        final progress = tester
            .widget<StepProgress>(find.byType(StepProgress))
            .position;
        expect(
          (progress.label, progress.index, progress.count),
          ('Prepare', 0, 3),
        );
        expect(
          find.text('Vizor Vault checks'),
          ios ? findsNothing : findsOneWidget,
        );
        expect(
          tester
              .widgetList<StatusRow>(find.byType(StatusRow))
              .map((row) => (row.label, row.value)),
          ios
              ? isEmpty
              : equals([
                  ('Set a phone passcode', 'On'),
                  ('Wi-Fi', 'Off'),
                  ('Turn off Location Services', 'Off'),
                ]),
        );
        expect(
          tester
              .widgetList<ConfirmRow>(find.byType(ConfirmRow))
              .map((row) => row.label),
          ios
              ? [
                  'Set a phone passcode',
                  'Check network connection',
                  'Turn on Airplane mode',
                  'Turn off Wi-Fi',
                  'Turn off Bluetooth',
                  'Turn off Location Services',
                  'Update the system',
                  'Have pen and paper',
                ]
              : [
                  'Turn on Airplane mode',
                  'Turn off Bluetooth',
                  'Update the system',
                  'Have pen and paper',
                ],
        );
        final airplane = vaultControl(VaultSemanticIds.setupConfirmAirplane);
        await tester.ensureVisible(airplane);
        await tester.tap(airplane);
        await tester.pumpAndSettle();
        expect(rig.app.setupConfirmed(DeviceCheckId.airplaneMode), isTrue);
        expect(connections.observation.airplaneMode, ConnectionSetting.unknown);
        expect(
          tester
              .widget<ConfirmRow>(
                vaultControlAncestor<ConfirmRow>(
                  VaultSemanticIds.setupConfirmAirplane,
                ),
              )
              .checked,
          isTrue,
        );
        expect(
          tester
              .widget<VaultButton>(
                find.widgetWithText(VaultButton, 'Check this phone'),
              )
              .onPressed,
          isNull,
        );
        expect(rig.app.canAttemptRecovery, isFalse);
        expect(rig.recovery.calls, isEmpty);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }

  for (final (scale, backFirst, restore) in [
    (1.0, false, false),
    (2.0, false, true),
    (1.0, true, false),
  ]) {
    testWidgets(
      'newly unknown checks return to Prepare: scale=$scale, backFirst=$backFirst, restore=$restore',
      (tester) async {
        tester.view.physicalSize = const Size(393, 852);
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        final service = ConnectionFake()
          ..result = const ConnectionObservation(
            support: ConnectionSupport.observed,
            airplaneMode: ConnectionSetting.on,
            wifi: ConnectionSetting.unknown,
            bluetooth: ConnectionSetting.unknown,
            locationServices: ConnectionSetting.off,
            usbDebugging: UsbDebuggingSetting.unknown,
          );
        final connections = ConnectionStateController(service)
          ..onLifecycle(AppLifecycleState.resumed);
        addTearDown(connections.dispose);
        final rig = RetirementRig(connections: connections)..empty();
        addTearDown(rig.dispose);
        await rig.app.refreshInventory();
        if (restore) {
          await rig.app.beginRestore();
        } else {
          await rig.app.begin();
        }
        final setupMode = rig.app.setupMode;
        rig.app.continueSetupIntroduction();
        final lock = LockAdviceFake(ScreenLockAdvice.set);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(
              Brightness.light,
              platform: TargetPlatform.android,
            ),
            home: ListenableBuilder(
              listenable: rig.app,
              builder: (_, _) => SetupPreparationScreen(
                controller: rig.app,
                connections: connections,
                checking: rig.app.stage == AppStage.protection,
                screenLockAdvice: lock,
              ),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(rig.app.stage, AppStage.checklist);
        expect(find.text('Vizor Vault checks'), findsOneWidget);
        expect(find.text('You confirm'), findsOneWidget);
        expect(
          tester
              .widgetList<ConfirmRow>(find.byType(ConfirmRow))
              .map((row) => row.label),
          [
            'Turn off Wi-Fi',
            'Turn off Bluetooth',
            'Update the system',
            'Have pen and paper',
          ],
        );
        expect(
          tester.widget<VaultButton>(find.byType(VaultButton)).onPressed,
          isNull,
        );
        for (final id in [
          VaultSemanticIds.setupConfirmWifi,
          VaultSemanticIds.setupConfirmBluetooth,
          VaultSemanticIds.setupConfirmUpdate,
          VaultSemanticIds.setupConfirmPaper,
        ]) {
          final control = vaultControl(id);
          await Scrollable.ensureVisible(
            tester.element(control),
            alignment: .5,
          );
          await tester.pump(const Duration(milliseconds: 450));
          expect(control.hitTestable(), findsOneWidget);
          await tester.tap(control);
          await tester.pump(const Duration(milliseconds: 200));
        }
        expect(rig.app.setupConfirmed(DeviceCheckId.wifi), isTrue);
        expect(rig.app.setupConfirmed(DeviceCheckId.bluetooth), isTrue);
        final nativeEntries = rig.vault.authenticatedInspections;
        await tester.tap(vaultControl(VaultSemanticIds.setupCheckProtection));
        await tester.pump();
        for (var frame = 0; frame < 4; frame++) {
          await tester.pump(const Duration(milliseconds: 420));
        }
        expect(rig.app.stage, AppStage.protection);
        expect(rig.app.recoveryProfiles, isNotEmpty);
        expect(
          tester
              .widget<VaultButton>(find.widgetWithText(VaultButton, 'Continue'))
              .onPressed,
          isNotNull,
        );
        service.result = const ConnectionObservation(
          support: ConnectionSupport.observed,
          airplaneMode: ConnectionSetting.on,
          wifi: ConnectionSetting.off,
          bluetooth: ConnectionSetting.unknown,
          locationServices: ConnectionSetting.off,
          usbDebugging: UsbDebuggingSetting.unknown,
        );
        await connections.refresh();
        await tester.pump(const Duration(milliseconds: 450));
        expect(vaultControl(VaultSemanticIds.setupConfirmWifi), findsNothing);
        expect(rig.app.setupConfirmed(DeviceCheckId.wifi), isFalse);
        expect(rig.app.setupConfirmed(DeviceCheckId.bluetooth), isTrue);
        expect(rig.app.setupConfirmed(DeviceCheckId.systemUpdate), isTrue);
        expect(rig.app.setupConfirmed(DeviceCheckId.paper), isTrue);
        service.result = const ConnectionObservation(
          support: ConnectionSupport.observed,
          airplaneMode: ConnectionSetting.on,
          wifi: ConnectionSetting.unknown,
          bluetooth: ConnectionSetting.unknown,
          locationServices: ConnectionSetting.off,
          usbDebugging: UsbDebuggingSetting.unknown,
        );
        await connections.refresh();
        if (backFirst) {
          tester.binding.addPostFrameCallback((_) {
            unawaited(rig.app.goBack());
          });
        }
        await tester.pump(const Duration(milliseconds: 450));
        await tester.pump();
        expect(rig.app.stage, AppStage.checklist);
        expect(rig.app.setupMode, setupMode);
        expect(rig.app.setupIntroductionPending, isFalse);
        expect(rig.app.canAttemptRecovery, isFalse);
        expect(find.text('Prepare this phone'), findsOneWidget);
        expect(find.text('Confirm the checks below'), findsNothing);
        expect(find.text('This phone is ready for Vizor Vault'), findsNothing);
        final returned = vaultControlAncestor<ConfirmRow>(
          VaultSemanticIds.setupConfirmWifi,
        );
        expect(tester.widget<ConfirmRow>(returned).checked, isFalse);
        expect(tester.widget<ConfirmRow>(returned).onChanged, isNotNull);
        for (final id in [DeviceCheckId.systemUpdate, DeviceCheckId.paper]) {
          expect(rig.app.setupConfirmed(id), isTrue);
          expect(
            tester
                .widget<ConfirmRow>(
                  vaultControlAncestor<ConfirmRow>(
                    id == DeviceCheckId.systemUpdate
                        ? VaultSemanticIds.setupConfirmUpdate
                        : VaultSemanticIds.setupConfirmPaper,
                  ),
                )
                .checked,
            isTrue,
          );
        }
        expect(
          tester
              .widget<ConfirmRow>(
                vaultControlAncestor<ConfirmRow>(
                  VaultSemanticIds.setupConfirmBluetooth,
                ),
              )
              .checked,
          isTrue,
        );
        expect(
          tester
              .widget<VaultButton>(
                find.widgetWithText(VaultButton, 'Check this phone'),
              )
              .onPressed,
          isNull,
        );
        final control = vaultControl(VaultSemanticIds.setupConfirmWifi);
        await Scrollable.ensureVisible(tester.element(control), alignment: .5);
        await tester.pump(const Duration(milliseconds: 450));
        expect(control.hitTestable(), findsOneWidget);
        await tester.tap(control);
        await tester.pump(const Duration(milliseconds: 450));
        expect(rig.app.setupConfirmed(DeviceCheckId.wifi), isTrue);
        expect(tester.widget<ConfirmRow>(returned).checked, isTrue);
        expect(
          tester
              .widget<VaultButton>(
                find.widgetWithText(VaultButton, 'Check this phone'),
              )
              .onPressed,
          isNotNull,
        );
        expect(rig.vault.authenticatedInspections, nativeEntries);
        expect(rig.recovery.calls, isEmpty);
        await launchRecoveryThroughLock(rig.app, rig.app.setupMode);
        expect(rig.recovery.calls, isEmpty);
        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.setupCheckProtection),
        );
        await tester.pumpAndSettle();
        await tester.tap(vaultControl(VaultSemanticIds.setupCheckProtection));
        await tester.pump();
        for (var frame = 0; frame < 4; frame++) {
          await tester.pump(const Duration(milliseconds: 420));
        }
        expect(rig.app.stage, AppStage.protection);
        expect(
          find.text('This phone is ready for Vizor Vault'),
          findsOneWidget,
        );
        expect(rig.recovery.calls, isEmpty);
        expect(service.opens, 0);
        expect(tester.takeException(), isNull);
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump();
      },
    );
  }

  testWidgets(
    'Settings confirmations are local and Done cannot ignore an active Home warning',
    (tester) async {
      tester.view.physicalSize = const Size(393, 852);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final service = ConnectionFake()
        ..result = const ConnectionObservation(
          support: ConnectionSupport.observed,
          airplaneMode: ConnectionSetting.unknown,
          wifi: ConnectionSetting.on,
          bluetooth: ConnectionSetting.unknown,
          locationServices: ConnectionSetting.off,
          usbDebugging: UsbDebuggingSetting.unknown,
        );
      final connections = ConnectionStateController(service)
        ..onLifecycle(AppLifecycleState.resumed);
      addTearDown(connections.dispose);
      final rig = RetirementRig(connections: connections);
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.selectSection(AppSection.settings);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(
            Brightness.light,
            platform: TargetPlatform.android,
          ),
          home: SettingsScreen(
            controller: rig.app,
            connectionState: connections,
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final opening = vaultControl(VaultSemanticIds.settingsProtection);
      await Scrollable.ensureVisible(tester.element(opening), alignment: .5);
      await tester.pump(const Duration(milliseconds: 450));
      await tester.tap(opening);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text('This phone is not offline'), findsOneWidget);
      final groups = find.byType(GroupCard);
      expect(groups, findsNWidgets(2));
      expect(
        tester.getBottomLeft(find.text('This phone is not offline')).dy,
        lessThan(tester.getTopLeft(groups.first).dy),
      );
      expect(
        tester.getBottomLeft(find.byType(ConnectionSignalPanel)).dy,
        lessThan(tester.getTopLeft(groups.first).dy),
      );
      for (final group in groups.evaluate()) {
        final decoration = tester
            .widgetList<DecoratedBox>(
              find.descendant(
                of: find.byWidget(group.widget),
                matching: find.byType(DecoratedBox),
              ),
            )
            .map((box) => box.decoration)
            .whereType<ShapeDecoration>()
            .first;
        expect(decoration.shadows, hasLength(4));
      }
      expect(
        tester
            .widgetList<StatusRow>(find.byType(StatusRow))
            .map((row) => (row.label, row.value)),
        [('Wi-Fi', 'On'), ('Location Services', 'Off')],
      );
      expect(
        tester
            .widgetList<ConfirmRow>(find.byType(ConfirmRow))
            .map((row) => row.label),
        ['Turn on Airplane Mode', 'Turn off Bluetooth'],
      );
      expect(find.text('Update the system'), findsNothing);
      expect(find.text('Have pen and paper'), findsNothing);
      expect(rig.app.homeConnectionBlocked, isTrue);
      final nativeEntries = rig.vault.authenticatedInspections;
      final nativeCalls = rig.request.channelCalls.length;
      for (final id in [
        'vault.settings.confirm_airplane',
        'vault.settings.confirm_bluetooth',
      ]) {
        final control = vaultControl(id);
        await Scrollable.ensureVisible(tester.element(control), alignment: .5);
        await tester.pump(const Duration(milliseconds: 450));
        expect(control.hitTestable(), findsOneWidget);
        await tester.tap(control);
        await tester.pump(const Duration(milliseconds: 200));
      }
      expect(rig.app.setupConfirmed(DeviceCheckId.airplaneMode), isFalse);
      expect(rig.app.setupConfirmed(DeviceCheckId.bluetooth), isFalse);

      // Folding must keep both checks until their observations change.
      const hinge = Rect.fromLTWH(420, 0, 24, 480);
      tester.view
        ..physicalSize = const Size(864, 480)
        ..displayFeatures = const [
          ui.DisplayFeature(
            bounds: hinge,
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
      await tester.pump(const Duration(milliseconds: 450));
      final heading = find.text('This phone is not offline');
      final done = find.widgetWithText(VaultButton, 'Done');
      for (final target in [heading, groups.first, groups.last, done]) {
        expect(tester.getRect(target).right, lessThanOrEqualTo(hinge.left));
      }
      expect(
        find.ancestor(of: heading, matching: find.byType(VaultTaskFrame)),
        findsOneWidget,
      );
      expect(
        tester
            .widgetList<ConfirmRow>(find.byType(ConfirmRow))
            .map((row) => row.checked),
        [true, true],
      );
      final bluetooth = vaultControl('vault.settings.confirm_bluetooth');
      await tester.ensureVisible(bluetooth);
      await tester.pump(const Duration(milliseconds: 450));
      expect(
        Scrollable.of(tester.element(bluetooth)).position.pixels,
        greaterThan(0),
      );
      expect(bluetooth.hitTestable(), findsOneWidget);
      expect(done.hitTestable(), findsOneWidget);
      expect(rig.app.homeConnectionBlocked, isTrue);

      service.result = const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.on,
        wifi: ConnectionSetting.on,
        bluetooth: ConnectionSetting.unknown,
        locationServices: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      );
      await connections.refresh();
      await tester.pump(const Duration(milliseconds: 450));
      expect(vaultControl('vault.settings.confirm_airplane'), findsNothing);
      expect(
        tester
            .widget<ConfirmRow>(
              vaultControlAncestor<ConfirmRow>(
                'vault.settings.confirm_bluetooth',
              ),
            )
            .checked,
        isTrue,
      );
      service.result = const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.unknown,
        wifi: ConnectionSetting.on,
        bluetooth: ConnectionSetting.unknown,
        locationServices: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      );
      await connections.refresh();
      await tester.pump(const Duration(milliseconds: 450));
      expect(
        tester
            .widget<ConfirmRow>(
              vaultControlAncestor<ConfirmRow>(
                'vault.settings.confirm_airplane',
              ),
            )
            .checked,
        isFalse,
      );
      expect(
        tester
            .widget<ConfirmRow>(
              vaultControlAncestor<ConfirmRow>(
                'vault.settings.confirm_bluetooth',
              ),
            )
            .checked,
        isTrue,
      );
      await tester.tap(done);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.byType(SettingsScreen), findsOneWidget);
      expect(find.byType(ConfirmRow), findsNothing);
      expect(rig.app.homeConnectionBlocked, isTrue);
      expect(rig.app.ignoredOfflineRisk, isFalse);
      expect(rig.vault.authenticatedInspections, nativeEntries);
      expect(rig.request.channelCalls.skip(nativeCalls), isEmpty);
      expect(service.opens, 0);
      expect(rig.recovery.calls, isEmpty);
      expect(rig.retirement.launches, isEmpty);
      await Scrollable.ensureVisible(tester.element(opening), alignment: .5);
      await tester.pump(const Duration(milliseconds: 450));
      await tester.tap(opening);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        tester
            .widgetList<ConfirmRow>(find.byType(ConfirmRow))
            .map((row) => row.checked),
        [false, false],
      );

      service.result = quietConnections;
      await connections.refresh();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 450));
      expect(find.text('Connection settings checked'), findsOneWidget);
      expect(find.byType(ConfirmRow), findsNothing);
      expect(rig.app.homeConnectionBlocked, isFalse);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(opening, findsOneWidget);
      expect(
        find.descendant(of: opening, matching: find.text('Offline')),
        findsOneWidget,
      );
      expect(service.opens, 0);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump();
    },
  );
}
