import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

const _amber = ConnectionObservation(
  support: ConnectionSupport.observed,
  airplaneMode: ConnectionSetting.off,
  wifi: ConnectionSetting.on,
  bluetooth: ConnectionSetting.on,
  locationServices: ConnectionSetting.on,
  usbDebugging: UsbDebuggingSetting.unknown,
);
const _mixed = ConnectionObservation(
  support: ConnectionSupport.observed,
  airplaneMode: ConnectionSetting.on,
  wifi: ConnectionSetting.on,
  bluetooth: ConnectionSetting.off,
  locationServices: ConnectionSetting.unknown,
  usbDebugging: UsbDebuggingSetting.unknown,
);
const _targets = [
  ConnectionSettingsTarget.airplane,
  ConnectionSettingsTarget.wifi,
  ConnectionSettingsTarget.bluetooth,
  ConnectionSettingsTarget.location,
];

void main() {
  setUpAll(loadCaptureFonts);
  setUp(() {
    ConnectionSignalPanel.debugDisableMotion = true;
    addTearDown(() => ConnectionSignalPanel.debugDisableMotion = false);
  });
  Future<(ConnectionFake, ConnectionStateController, GlobalKey)> mount(
    WidgetTester tester,
    CaptureViewport viewport,
    ConnectionObservation result,
  ) async {
    configureCaptureViewport(tester, viewport, safeArea: true);
    final service = ConnectionFake()..result = _amber;
    final connections = ConnectionStateController(service)
      ..onLifecycle(AppLifecycleState.resumed);
    final rig = RetirementRig(connections: connections);
    addTearDown(() async {
      await rig.dispose();
      connections.dispose();
    });
    await rig.app.refreshInventory();
    await connections.refresh();
    final boundary = GlobalKey();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(
            viewport.brightness,
            platform: TargetPlatform.android,
          ),
          home: ProductShell(controller: rig.app, connectionState: connections),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(vaultControl(VaultSemanticIds.homeConnectionWarning));
    await tester.pumpAndSettle();
    service.result = result;
    await connections.refresh();
    await tester.pumpAndSettle();
    return (service, connections, boundary);
  }

  Finder row(ConnectionSettingsTarget target) =>
      find.byKey(ValueKey('vault.connection.setting.${target.name}'));
  for (final (name, observation, active) in [
    ('all-amber', _amber, _targets),
    (
      'mixed',
      _mixed,
      [ConnectionSettingsTarget.wifi, ConnectionSettingsTarget.location],
    ),
    (
      'unreadable',
      const ConnectionObservation.unknown(ConnectionSupport.observed),
      _targets,
    ),
  ]) {
    for (final viewport in captureViewports) {
      testWidgets(
        '$name Android rows open exact settings at ${viewport.name}',
        (tester) async {
          final (service, _, boundary) = await mount(
            tester,
            viewport,
            observation,
          );
          final heights = [
            for (final target in _targets) tester.getRect(row(target)).height,
          ];
          expect(heights.every((h) => (h - heights.first).abs() < .01), isTrue);
          expect(heights.first, greaterThanOrEqualTo(44));
          final body = tester
              .state<ScrollableState>(
                find
                    .descendant(
                      of: find.byType(BottomSheet),
                      matching: find.byType(Scrollable),
                    )
                    .last,
              )
              .position;
          expect(heights.first, lessThanOrEqualTo(body.viewportDimension));
          expect(find.text('Open connection settings'), findsNothing);
          expect(find.text('Open location settings'), findsNothing);
          expect(
            find.text(ScreenCopy.homeConnectionSettingsAdvice),
            findsNothing,
          );
          expect(
            find.text(ScreenCopy.homeLocationSettingsAdvice),
            findsNothing,
          );
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'android-network-a-$name',
            viewport: viewport,
            primaryControls: const ['Check again'],
            evidence: {'publicFixturesOnly': true, 'rowHeights': heights},
          );
          for (final target in _targets) {
            await tester.ensureVisible(row(target));
            await tester.pumpAndSettle();
            final data = tester.getSemantics(row(target)).getSemanticsData();
            expect(data.flagsCollection.isButton, active.contains(target));
            expect(
              data.hasAction(SemanticsAction.tap),
              active.contains(target),
            );
            if (active.contains(target)) {
              expect(data.label, endsWith('opens settings'));
              await tester.ensureVisible(row(target));
              await tester.pumpAndSettle();
              await tester.tap(row(target));
              await tester.pumpAndSettle();
            }
          }
          expect(service.targets, active);
          if (viewport.textScale == 2) {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'android-network-a-$name-end',
              viewport: viewport,
              primaryControls: const ['Check again'],
              evidence: const {'publicFixturesOnly': true},
            );
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
  testWidgets(
    'Android rows are inert while checking and preserve settings-open errors',
    (tester) async {
      final (service, connections, _) = await mount(
        tester,
        captureViewports.first,
        _amber,
      );
      service.onOpen = () async =>
          throw StateError('synthetic settings unavailable');
      await tester.tap(row(ConnectionSettingsTarget.wifi));
      await tester.pumpAndSettle();
      expect(connections.settingsFailure, isNotNull);
      expect(
        find.text(controllerMessageText(connections.settingsFailure!)),
        findsOneWidget,
      );
      final pending = Completer<ConnectionObservation>();
      service.onRead = () => pending.future;
      addTearDown(() {
        if (!pending.isCompleted) pending.complete(_amber);
      });
      await tester.tap(find.text('Check again'));
      await tester.pump();
      for (final target in _targets) {
        final data = tester.getSemantics(row(target)).getSemanticsData();
        expect(data.flagsCollection.isEnabled, Tristate.isFalse);
        expect(data.hasAction(SemanticsAction.tap), isFalse);
      }
      pending.complete(_amber);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );
}
