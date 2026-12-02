import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/setup/native/screen_lock_advice_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/setup/screens/setup_screens.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'prepare_platform_capability_test.dart' show LockAdviceFake;
import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

typedef _CaptureState = ({
  String name,
  ConnectionObservation observation,
  String? copy,
});

const _states = <_CaptureState>[
  (
    name: 'detected-wifi-location-on',
    observation: ConnectionObservation.networkPath(
      NetworkConnectionStatus.detected,
      {ConnectionInterface.wifi},
      ConnectionSetting.on,
    ),
    copy: 'Wi-Fi connection detected.',
  ),
  (
    name: 'detected-cellular-location-off',
    observation: ConnectionObservation.networkPath(
      NetworkConnectionStatus.detected,
      {ConnectionInterface.cellular},
      ConnectionSetting.off,
    ),
    copy: 'Cellular connection detected.',
  ),
  (
    name: 'detected-wired-location-unknown',
    observation: ConnectionObservation.networkPath(
      NetworkConnectionStatus.detected,
      {ConnectionInterface.wired},
    ),
    copy: 'Wired connection detected.',
  ),
  (
    name: 'detected-other-location-off',
    observation: ConnectionObservation.networkPath(
      NetworkConnectionStatus.detected,
      {ConnectionInterface.other},
      ConnectionSetting.off,
    ),
    copy: 'Network connection detected.',
  ),
  (
    name: 'not-detected-location-on',
    observation: ConnectionObservation.networkPath(
      NetworkConnectionStatus.notDetected,
      {},
      ConnectionSetting.on,
    ),
    copy: 'No Wi-Fi, cellular or wired connection detected.',
  ),
  (
    name: 'unknown-location-unknown',
    observation: ConnectionObservation.networkPath(
      NetworkConnectionStatus.unknown,
    ),
    copy: null,
  ),
];

final _viewports = <CaptureViewport>[
  for (final (sizeName, size) in [
    ('393', const Size(393, 852)),
    ('320', const Size(320, 740)),
  ])
    for (final (scaleName, scale) in [('100', 1.0), ('200', 2.0)])
      for (final brightness in Brightness.values)
        (
          name: '$sizeName-$scaleName-${brightness.name}',
          size: size,
          textScale: scale,
          brightness: brightness,
        ),
];

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  for (final state in _states) {
    for (final viewport in _viewports) {
      testWidgets('captures iOS connection ${state.name} at ${viewport.name}', (
        tester,
      ) async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await _exercise(
          tester,
          viewport,
          state,
          const _CustodyObservationProfile.ios(),
        );
      }, timeout: const Timeout(Duration(minutes: 3)));
    }
  }

  for (final location in ConnectionSetting.values) {
    for (final viewport in _viewports.where(
      (item) =>
          item.name == '393-100-light' ||
          (location == ConnectionSetting.off &&
              (item.name.startsWith('393-100-') ||
                  item.name.startsWith('320-200-'))),
    )) {
      testWidgets(
        'Android shows Location Services ${location.name} at ${viewport.name}',
        (tester) async {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          await _exercise(tester, viewport, (
            name: 'android-location-${location.name}',
            observation: ConnectionObservation(
              support: ConnectionSupport.observed,
              airplaneMode: ConnectionSetting.on,
              wifi: ConnectionSetting.off,
              bluetooth: ConnectionSetting.off,
              locationServices: location,
              usbDebugging: UsbDebuggingSetting.unknown,
            ),
            copy: null,
          ), const _CustodyObservationProfile.android());
        },
      );
    }
  }
}

final class _CustodyObservationProfile {
  const _CustodyObservationProfile.ios() : ios = true;
  const _CustodyObservationProfile.android() : ios = false;
  final bool ios;

  TargetPlatform get platform =>
      ios ? TargetPlatform.iOS : TargetPlatform.android;
  CustodyObservationNative make() => ios
      ? (CustodyObservationNative()
          ..platform = 'ios'
          ..profile = 'ios-keychain-device-passcode')
      : CustodyObservationNative();
}

final class _CountingConnection extends ConnectionFake {
  int _pathObservations = 0;
  int get observations => reads + _pathObservations;

  @override
  Stream<ConnectionObservation> watchPath(int generation) {
    _pathObservations++;
    return super.watchPath(generation);
  }
}

Future<void> _exercise(
  WidgetTester tester,
  CaptureViewport viewport,
  _CaptureState state,
  _CustodyObservationProfile profile,
) async {
  configureCaptureViewport(tester, viewport, safeArea: true);
  final observation = state.observation;
  final service = _CountingConnection()
    ..support = observation.support
    ..result = observation;
  final connections = ConnectionStateController(service)
    ..onLifecycle(AppLifecycleState.resumed);
  addTearDown(connections.dispose);
  await tester.pump();
  expect(connections.observation, same(observation));
  expect(ModelCopy.connectionPath(observation), state.copy);

  final preparation = RetirementRig(native: profile.make())..empty();
  addTearDown(preparation.dispose);
  await preparation.app.refreshInventory();
  await preparation.app.beginRestore();
  preparation.app.continueSetupIntroduction();
  final prepareBoundary = GlobalKey();
  await _pumpSurface(
    tester,
    boundary: prepareBoundary,
    viewport: viewport,
    platform: profile.platform,
    child: ListenableBuilder(
      listenable: preparation.app,
      builder: (_, _) => SetupPreparationScreen(
        controller: preparation.app,
        connections: connections,
        checking: preparation.app.stage == AppStage.protection,
        screenLockAdvice: LockAdviceFake(ScreenLockAdvice.set),
      ),
    ),
  );

  final check = vaultControl(VaultSemanticIds.setupCheckProtection);
  final semantics = tester.ensureSemantics();
  try {
    expect(
      tester
          .getSemantics(check)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isFalse,
    );
    expect(find.text('Prepare this phone'), findsOneWidget);
    _expectStatus(tester, 'Set a phone passcode', 'On', CheckState.ok);
    final combinedHasRisk =
        observation.locationServices == ConnectionSetting.on ||
        observation.bluetooth == ConnectionSetting.on;
    final combinedOff =
        observation.locationServices == ConnectionSetting.off &&
        observation.bluetooth == ConnectionSetting.off;
    _expectStatus(
      tester,
      'Turn off Location Services & Bluetooth',
      combinedHasRisk
          ? 'On'
          : combinedOff
          ? 'Off'
          : 'Check manually',
      combinedHasRisk
          ? CheckState.warn
          : combinedOff
          ? CheckState.ok
          : CheckState.idle,
    );
    if (profile.ios) {
      expect(vaultControl(VaultSemanticIds.actionOpenSettings), findsNothing);
      final path = observation.networkStatus;
      final wifi = observation.interfaces.contains(ConnectionInterface.wifi);
      _expectStatus(
        tester,
        'Disconnect from all networks',
        path == NetworkConnectionStatus.detected
            ? (wifi ? 'Wi-Fi' : 'Active')
            : path == NetworkConnectionStatus.notDetected
            ? 'None detected'
            : 'Check manually',
        path == NetworkConnectionStatus.detected
            ? CheckState.warn
            : CheckState.idle,
      );
    }
    for (final id in [
      VaultSemanticIds.setupConfirmAirplane,
      VaultSemanticIds.setupConfirmUpdate,
      VaultSemanticIds.setupConfirmPaper,
    ]) {
      final confirmation = vaultControl(id);
      await tester.ensureVisible(confirmation);
      await tester.pumpAndSettle();
      expect(confirmation.hitTestable(), findsOneWidget);
      await tester.tap(confirmation);
      await tester.pumpAndSettle();
    }
    expect(
      tester
          .getSemantics(check)
          .getSemanticsData()
          .hasAction(SemanticsAction.tap),
      isTrue,
    );
    expect(service.opens, 0);
    await _capture(
      tester,
      boundary: prepareBoundary,
      viewport: viewport,
      state: state,
      surface: 'prepare',
      primaryControls: ['Check this phone'],
    );
    await tester.tap(check);
    await tester.pumpAndSettle();
    expect(
      find.byType(BottomSheet),
      findsNothing,
      reason: 'The confirmations now live on Prepare.',
    );
    expect(preparation.app.stage, AppStage.protection);
    _expectLocation(tester, observation.locationServices);
    final risk = observation.homeBlockingCauses.isNotEmpty;
    final primary = risk ? 'Continue anyway' : 'Continue';
    expect(find.text(primary).hitTestable(), findsOneWidget);
    expect(
      vaultControl(VaultSemanticIds.actionRetry),
      risk ? findsOneWidget : findsNothing,
    );
    expect(find.text('You confirmed'), findsOneWidget);
    for (final label in [
      'Airplane mode is on',
      'System is up to date',
      'Pen and paper are ready',
    ]) {
      _expectStatus(tester, label, null, CheckState.ok);
    }
    if (risk) {
      final retry = vaultControl(VaultSemanticIds.actionRetry);
      final probesBefore = service.observations;
      await tester.tap(retry);
      await tester.pumpAndSettle();
      expect(service.observations, greaterThan(probesBefore));
      expect(preparation.app.stage, AppStage.protection);
      _expectLocation(tester, observation.locationServices);
    }
    expect(service.opens, 0);
    await _capture(
      tester,
      boundary: prepareBoundary,
      viewport: viewport,
      state: state,
      surface: 'readiness',
      primaryControls: [primary],
    );

    final settings = RetirementRig(native: profile.make());
    addTearDown(settings.dispose);
    await settings.app.refreshInventory();
    settings.app.selectSection(AppSection.settings);
    final settingsBoundary = GlobalKey();
    await _pumpSurface(
      tester,
      boundary: settingsBoundary,
      viewport: viewport,
      platform: profile.platform,
      child: ProductShell(
        controller: settings.app,
        connectionState: connections,
      ),
    );
    final offline = vaultControl(VaultSemanticIds.settingsProtection);
    await Scrollable.ensureVisible(tester.element(offline), alignment: .5);
    await tester.pumpAndSettle();
    expect(offline.hitTestable(), findsOneWidget);
    await tester.tap(offline);
    await tester.pumpAndSettle();
    final section = find.text(profile.ios ? 'Vault checked' : 'This phone now');
    expect(section, findsOneWidget);
    final group = find.byType(GroupCard).first;
    expect(
      tester.getTopLeft(section).dx,
      closeTo(tester.getTopLeft(group).dx + 4, 1),
    );
    if (profile.ios) {
      expect(
        tester.getTopLeft(find.text('You check')).dx,
        closeTo(tester.getTopLeft(section).dx, 1),
      );
    }
    _expectLocation(tester, observation.locationServices);
    final path = observation.networkStatus;
    if (profile.ios) {
      _expectStatus(tester, 'Bluetooth', 'Check manually', CheckState.idle);
      _expectStatus(tester, 'Airplane mode', 'Check manually', CheckState.idle);
      _expectStatus(tester, 'Wi-Fi', 'Check manually', CheckState.idle);
      expect(find.text('This phone is offline'), findsNothing);
      final interfaces = observation.interfaces;
      final interface = interfaces.contains(ConnectionInterface.wifi)
          ? 'Wi-Fi'
          : interfaces.contains(ConnectionInterface.cellular)
          ? 'Cellular'
          : interfaces.contains(ConnectionInterface.wired)
          ? 'Wired'
          : 'Active';
      _expectStatus(
        tester,
        'Network connection',
        path == NetworkConnectionStatus.detected
            ? interface
            : path == NetworkConnectionStatus.notDetected
            ? 'Not detected'
            : 'Check manually',
        path == NetworkConnectionStatus.detected
            ? CheckState.warn
            : path == NetworkConnectionStatus.notDetected
            ? CheckState.ok
            : CheckState.idle,
      );
    } else {
      _expectStatus(tester, 'Bluetooth', 'Off', CheckState.ok);
      _expectStatus(tester, 'Network connection', 'Off', CheckState.ok);
    }
    final done = find.text('Done');
    expect(done.hitTestable(), findsOneWidget);
    await _capture(
      tester,
      boundary: settingsBoundary,
      viewport: viewport,
      state: state,
      surface: 'settings-offline-check',
      primaryControls: ['Done'],
    );
    await tester.tap(done);
    await tester.pumpAndSettle();
    expect(section, findsNothing);
    expect(offline, findsOneWidget);
    expect(service.opens, 0);
    expect(tester.takeException(), isNull);
  } finally {
    semantics.dispose();
  }
}

Future<void> _pumpSurface(
  WidgetTester tester, {
  required GlobalKey boundary,
  required CaptureViewport viewport,
  required Widget child,
  required TargetPlatform platform,
}) async {
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(viewport.brightness).copyWith(platform: platform),
        home: child,
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(tester.takeException(), isNull);
}

void _expectStatus(
  WidgetTester tester,
  String label,
  String? value,
  CheckState state,
) {
  final row = find.byWidgetPredicate(
    (widget) => widget is StatusRow && widget.label == label,
    description: 'status row for $label',
  );
  expect(row, findsOneWidget);
  final status = tester.widget<StatusRow>(row);
  expect(status.value, value, reason: label);
  expect(status.state, state, reason: label);
}

void _expectLocation(WidgetTester tester, ConnectionSetting setting) =>
    _expectStatus(
      tester,
      'Location Services',
      switch (setting) {
        ConnectionSetting.on => 'On',
        ConnectionSetting.off => 'Off',
        ConnectionSetting.unknown => 'Check manually',
      },
      switch (setting) {
        ConnectionSetting.on => CheckState.warn,
        ConnectionSetting.off => CheckState.ok,
        ConnectionSetting.unknown => CheckState.idle,
      },
    );

Future<void> _capture(
  WidgetTester tester, {
  required GlobalKey boundary,
  required CaptureViewport viewport,
  required _CaptureState state,
  required String surface,
  required List<String> primaryControls,
}) => captureDesignSurface(
  tester,
  boundaryKey: boundary,
  scenario: 'ios-connection-${state.name}-$surface',
  viewport: viewport,
  primaryControls: primaryControls,
  evidence: {
    'publicFixturesOnly': true,
    'surface': surface,
    'connectionState': state.name,
    'locationServices': state.observation.locationServices.name,
    'iOSPathIsAdvisoryOnly': true,
  },
);
