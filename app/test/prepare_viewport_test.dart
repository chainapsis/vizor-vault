import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/step_progress.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/setup/native/screen_lock_advice_client.dart';
import 'package:vizor_vault/features/setup/screens/setup_screens.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';

const _hinge = Rect.fromLTWH(420, 0, 24, 800);
const _safe = EdgeInsets.only(top: 47, bottom: 34);

class _Lock implements ScreenLockAdviceClient {
  @override
  Future<ScreenLockAdvice> read() async => ScreenLockAdvice.set;
}

void main() {
  setUpAll(() async {
    await loadIosCaptureFonts(useSdkTestFont: true);
    await loadCaptureFonts();
  });
  for (final (profile, size, platform) in const [
    ('open', Size(864, 800), TargetPlatform.android),
    ('standard', Size(390, 844), TargetPlatform.iOS),
  ]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('Prepare keeps one task on $profile at $scale', (
        tester,
      ) async {
        await _check(tester, (
          name: profile,
          size: size,
          textScale: scale,
          brightness: Brightness.light,
        ), platform);
      });
    }
  }
}

Future<void> _check(
  WidgetTester tester,
  CaptureViewport viewport,
  TargetPlatform platform,
) async {
  final ios = platform == TargetPlatform.iOS;
  configureCaptureViewport(tester, viewport, safeArea: true);
  final service = ConnectionFake();
  if (ios) {
    service.support = ConnectionSupport.iosPath;
    service.result = const ConnectionObservation.networkPath(
      NetworkConnectionStatus.detected,
      {ConnectionInterface.wifi},
      ConnectionSetting.on,
    );
  } else {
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

  final screen = find.byType(SetupPreparationScreen);
  final features = [
    if (!ios)
      ui.DisplayFeature(
        bounds: _hinge,
        type: ui.DisplayFeatureType.hinge,
        state: ui.DisplayFeatureState.postureHalfOpened,
      ),
  ];
  tester.view.displayFeatures = features;
  addTearDown(tester.view.resetDisplayFeatures);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(viewport.brightness, platform: platform),
      home: SetupPreparationScreen(
        controller: rig.app,
        connections: connections,
        screenLockAdvice: _Lock(),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(screen, findsOneWidget);
  expect(rig.app.stage, AppStage.checklist);
  final task = find.byType(StepScaffold);
  final element = tester.element(task);
  final width = ios ? 390.0 : 420.0;
  final pane = Rect.fromLTWH(0, 0, width, viewport.size.height);
  expect(tester.getRect(task), pane);
  expect(MediaQuery.paddingOf(element), _safe);
  expect(tester.getCenter(find.byType(StepProgress)), Offset(width / 2, 73));
  expect(find.byType(BackChevron).hitTestable(), findsOneWidget);
  final action = find.byType(VaultButton);
  final button = tester.getRect(action);
  expect(button.left, 24);
  expect(button.right, width - 24);
  expect(button.bottom, pane.bottom - (ios ? 34 : 50));
  expect(button.overlaps(_hinge), isFalse);

  final position = tester
      .state<ScrollableState>(find.byType(Scrollable))
      .position;
  position.jumpTo(position.maxScrollExtent);
  await tester.pumpAndSettle();
  final last = find.byType(ConfirmRow).last;
  expect(last.hitTestable(), findsOneWidget);
  await tester.tap(last);
  await tester.pumpAndSettle();
  expect(tester.widget<ConfirmRow>(last).checked, isTrue);
  expect(tester.getRect(action), button);
  final offset = position.pixels;

  if (!ios) {
    // Move the hinge without navigating or re-creating the checklist.
    tester.view.displayFeatures = [
      ui.DisplayFeature(
        bounds: const Rect.fromLTWH(400, 0, 44, 800),
        type: ui.DisplayFeatureType.hinge,
        state: ui.DisplayFeatureState.postureHalfOpened,
      ),
    ];
    await tester.pumpAndSettle();
    expect(tester.getRect(task), const Rect.fromLTWH(444, 0, 420, 800));
    expect(position.pixels, offset);
    expect(tester.element(task), same(element));
    expect(tester.widget<ConfirmRow>(last).checked, isTrue);
    expect(find.byType(StepProgress), findsOneWidget);
    expect(rig.app.stage, AppStage.checklist);

    // The lower region owns the bottom safe area but no status bar.
    tester.view.displayFeatures = [
      ui.DisplayFeature(
        bounds: const Rect.fromLTWH(0, 300, 864, 24),
        type: ui.DisplayFeatureType.hinge,
        state: ui.DisplayFeatureState.postureHalfOpened,
      ),
    ];
    await tester.pumpAndSettle();
    expect(tester.getRect(task), const Rect.fromLTWH(92, 324, 680, 476));
    expect(MediaQuery.paddingOf(element), const EdgeInsets.only(bottom: 34));
    expect(tester.getRect(action).bottom, 750);

    // An IME can move the task above the hinge. It must not resize twice.
    addTearDown(tester.view.resetViewInsets);
    tester.view.viewInsets = const FakeViewPadding(bottom: 400);
    await tester.pumpAndSettle();
    expect(tester.getRect(task), const Rect.fromLTWH(92, 0, 680, 300));
    expect(MediaQuery.paddingOf(element), const EdgeInsets.only(top: 47));
    expect(MediaQuery.viewInsetsOf(element), EdgeInsets.zero);
    expect(tester.getRect(action).bottom, 284);
    expect(tester.widget<ConfirmRow>(last).checked, isTrue);
    expect(tester.element(task), same(element));

    tester.view.viewInsets = const FakeViewPadding(bottom: 800);
    await tester.pumpAndSettle();
    expect(task, findsNothing);
    expect(action.hitTestable(), findsNothing);
    tester.view.resetViewInsets();
    await tester.pumpAndSettle();
    expect(tester.element(task), same(element));
  }
  await tester.pumpWidget(const SizedBox.shrink());
}
