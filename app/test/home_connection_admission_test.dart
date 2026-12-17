import 'package:vizor_vault/core/design/widgets/vault_icon.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

const mixedSettings = ConnectionObservation(
  support: ConnectionSupport.observed,
  airplaneMode: ConnectionSetting.off,
  wifi: ConnectionSetting.on,
  bluetooth: ConnectionSetting.on,
  locationServices: ConnectionSetting.on,
  usbDebugging: UsbDebuggingSetting.unknown,
);

void main() {
  setUpAll(loadCaptureFonts);
  setUp(() {
    ConnectionSignalPanel.debugDisableMotion = true;
    addTearDown(() => ConnectionSignalPanel.debugDisableMotion = false);
  });
  Future<RetirementRig> host(
    WidgetTester tester,
    ConnectionFake service,
    CaptureViewport viewport, {
    GlobalKey? boundary,
  }) async {
    final connections = ConnectionStateController(service)
      ..onLifecycle(AppLifecycleState.resumed);
    final rig = RetirementRig(connections: connections);
    addTearDown(() async {
      await rig.dispose();
      connections.dispose();
    });
    configureCaptureViewport(tester, viewport, safeArea: true);
    await rig.app.refreshInventory();
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(viewport.brightness),
          home: ProductShell(
            controller: rig.app,
            connectionState: connections,
            cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(rig.app.stage, AppStage.shell);
    expect(find.byType(BottomSheet), findsNothing);
    return rig;
  }

  for (final viewport in [
    ...captureViewports,
    ...remainingScreenViewports.where(
      (viewport) => viewport.name.startsWith('393'),
    ),
  ]) {
    for (final ios in [true, false]) {
      testWidgets(
        'home remediation ${ios ? 'iOS' : 'Android'} ${viewport.name}',
        (tester) async {
          final boundary = GlobalKey();
          final service = ConnectionFake();
          if (ios) {
            service.support = ConnectionSupport.iosPath;
            service.result = const ConnectionObservation.networkPath(
              NetworkConnectionStatus.detected,
              {ConnectionInterface.wifi},
              ConnectionSetting.on,
            );
          } else {
            service.result = mixedSettings;
          }
          final rig = await host(tester, service, viewport, boundary: boundary);
          final app = rig.app;
          expect(app.homeConnectionBlocked, isTrue);
          expect(
            vaultControl(VaultSemanticIds.settingsEntry).hitTestable(),
            findsOneWidget,
          );
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'f8-${ios ? 'ios' : 'android'}-blocked',
            viewport: viewport,
            primaryControls: ['Settings'],
          );
          app.openAccountReveal();
          app.openAddressCheck();
          await app.openUnifiedScan();
          await app.openRequestReview();
          expect(app.stage, AppStage.shell);
          expect(rig.request.starts, isEmpty);
          final action = vaultControl(VaultSemanticIds.homeConnectionWarning);
          await tester.ensureVisible(action);
          await tester.tap(action);
          await tester.pumpAndSettle();
          expect(find.text('Set this phone offline'), findsNothing);
          expect(find.text('This phone now'), findsNothing);
          expect(
            find.text('This phone is connected to a network'),
            findsOneWidget,
          );
          expect(find.byType(BottomSheet), findsOneWidget);
          expect(find.byType(ConnectionSignalPanel), findsOneWidget);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'f8-${ios ? 'ios' : 'android'}-remediation-top',
            viewport: viewport,
            primaryControls: [
              ScreenCopy.checkAgain,
              ScreenCopy.ignoreAndProceed,
            ],
          );
          if (ios) {
            expect(find.text(ShellCopy.checkManually), findsNWidgets(3));
          } else {
            final location = find.byKey(
              const ValueKey('vault.connection.setting.location'),
            );
            await tester.ensureVisible(location);
            await tester.tap(location);
            await tester.pumpAndSettle();
            expect(service.targets, [ConnectionSettingsTarget.location]);
          }
          final ignore = find.text(ScreenCopy.ignoreAndProceed);
          await tester.ensureVisible(ignore);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'f8-${ios ? 'ios' : 'android'}-remediation',
            viewport: viewport,
            primaryControls: [
              ScreenCopy.checkAgain,
              ScreenCopy.ignoreAndProceed,
            ],
          );
          final epoch = app.walletPresentationEpoch;
          await tester.tap(ignore);
          await tester.pumpAndSettle();
          expect(app.homeConnectionBlocked, isFalse);
          expect(app.ignoredOfflineRisk, isTrue);
          expect(
            vaultControl(VaultSemanticIds.homeConnectionWarning),
            findsNothing,
          );
          expect(
            vaultControl(VaultSemanticIds.homeConnectionNotice),
            findsOneWidget,
          );
          expect(
            vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
            findsOneWidget,
          );
          app.openAccountReveal();
          expect(app.stage, AppStage.accountReveal);
          await app.closeAccountReveal();
          await tester.pumpAndSettle();
          await app.lockWallet();
          await tester.pumpAndSettle();
          expect(app.walletPresentationEpoch, isNot(epoch));
          expect(app.hasViewingContext, isTrue);
          expect(app.ignoredOfflineRisk, isTrue);
          expect(app.homeConnectionBlocked, isFalse);
          expect(find.text('Online · Ignored'), findsOneWidget);
          expect(
            vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
            findsOneWidget,
          );
        },
      );
    }
  }

  for (final viewport in remainingScreenViewports) {
    testWidgets('Android checked settings panel ${viewport.name}', (
      tester,
    ) async {
      final boundary = GlobalKey();
      final rig = await host(
        tester,
        ConnectionFake(),
        viewport,
        boundary: boundary,
      );
      expect(rig.app.homeConnectionBlocked, isFalse);
      await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
      await tester.pumpAndSettle();
      final offlineCheck = vaultControl(VaultSemanticIds.settingsProtection);
      await Scrollable.ensureVisible(
        tester.element(offlineCheck),
        alignment: .5,
      );
      await tester.pumpAndSettle();
      await tester.tap(offlineCheck);
      await tester.pumpAndSettle();
      expect(find.text('Connection settings checked'), findsOneWidget);
      final airplane = tester.widget<StatusRow>(
        find.byWidgetPredicate(
          (widget) => widget is StatusRow && widget.label == 'Airplane Mode',
        ),
      );
      expect(airplane.state, CheckState.ok);
      expect(airplane.value, 'On');
      expect(
        tester
            .widget<ConnectionSignalPanel>(find.byType(ConnectionSignalPanel))
            .signal,
        ConnectionSignal.observedOff,
      );
      expect(find.text('Done').hitTestable(), findsOneWidget);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'settings-android-offline',
        viewport: viewport,
        primaryControls: ['Done'],
      );
    });
  }

  testWidgets('Android rechecks settings without granting an override', (
    tester,
  ) async {
    final service = ConnectionFake()..result = mixedSettings;
    final rig = await host(tester, service, captureViewports[1]);
    await tester.tap(vaultControl(VaultSemanticIds.homeConnectionWarning));
    await tester.pumpAndSettle();
    final modalOwner = tester.element(find.byType(BottomSheet));
    Color airplaneMarkColor() {
      final row = find.byKey(
        const ValueKey('vault.connection.setting.airplane'),
      );
      return tester
          .widget<VaultIcon>(
            find.descendant(of: row, matching: find.byType(VaultIcon)),
          )
          .color!;
    }

    final rowColors = tester
        .element(find.text(ScreenCopy.homeTurnOnAirplaneMode))
        .colors;
    expect(airplaneMarkColor(), rowColors.warnInk);
    service.result = const ConnectionObservation(
      support: ConnectionSupport.observed,
      airplaneMode: ConnectionSetting.on,
      wifi: ConnectionSetting.on,
      bluetooth: ConnectionSetting.on,
      locationServices: ConnectionSetting.on,
      usbDebugging: UsbDebuggingSetting.unknown,
    );
    await rig.app.connections!.refresh();
    await tester.pumpAndSettle();
    expect(tester.element(find.byType(BottomSheet)), same(modalOwner));
    expect(airplaneMarkColor(), rowColors.ok);
    await tester.ensureVisible(find.text(ScreenCopy.checkAgain));
    await tester.tap(find.text(ScreenCopy.checkAgain));
    await tester.pumpAndSettle();
    expect(tester.element(find.byType(BottomSheet)), same(modalOwner));
    expect(find.text('Set this phone offline'), findsNothing);
    expect(rig.app.homeConnectionBlocked, isTrue);
    service.result = const ConnectionObservation(
      support: ConnectionSupport.observed,
      airplaneMode: ConnectionSetting.off,
      wifi: ConnectionSetting.unknown,
      bluetooth: ConnectionSetting.unknown,
      usbDebugging: UsbDebuggingSetting.unknown,
    );
    await tester.tap(find.text(ScreenCopy.checkAgain));
    await tester.pumpAndSettle();
    expect(find.text('This phone is connected to a network'), findsOneWidget);
    // Airplane Mode off alone still blocks Android Home; a recheck never
    // grants the Ignore override.
    expect(rig.app.homeConnectionBlocked, isTrue);
    expect(rig.app.ignoredOfflineRisk, isFalse);
  });

  testWidgets('overridden scanner updates its banner when new causes appear', (
    tester,
  ) async {
    final service = ConnectionFake()
      ..result = const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.on,
        wifi: ConnectionSetting.on,
        bluetooth: ConnectionSetting.off,
        locationServices: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      );
    final boundary = GlobalKey();
    final viewport = captureViewports[1];
    final rig = await host(tester, service, viewport, boundary: boundary);
    rig.app.ignoreHomeConnectionWarning(
      walletEpoch: rig.app.walletPresentationEpoch,
    );
    await rig.app.openRequestReview();
    await tester.pumpAndSettle();
    expect(rig.app.requests.phase, RequestPhase.scanning);
    expect(rig.app.ignoredOfflineRisk, isTrue);
    final banner = find.byKey(const ValueKey('scan-connection-warning'));
    expect(
      find.descendant(of: banner, matching: find.text('Online · Ignored')),
      findsOneWidget,
    );
    await captureDesignSurface(
      tester,
      boundaryKey: boundary,
      scenario: 'f8-ignored-during-scan',
      viewport: viewport,
      primaryControls: ['Cancel scan'],
    );
    service.result = mixedSettings;
    await rig.app.connections!.refresh();
    await tester.pumpAndSettle();
    expect(find.text('Online · Ignored'), findsNothing);
    expect(
      find.descendant(
        of: banner,
        matching: find.text(ScreenCopy.connectedToNetwork),
      ),
      findsOneWidget,
    );
    await rig.app.closeRequestReview();
    await tester.pumpAndSettle();
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.homeConnectionBlocked, isTrue);
    expect(
      vaultControl(VaultSemanticIds.homeConnectionWarning),
      findsOneWidget,
    );
    expect(rig.request.approvals, isEmpty);
  });

  testWidgets(
    'newly active settings warn during a frozen review without retiring it',
    (tester) async {
      final service = ConnectionFake();
      final boundary = GlobalKey();
      final viewport = captureViewports[1];
      final rig = await host(tester, service, viewport, boundary: boundary);
      await rig.app.openRequestReview();
      await tester.pump();
      final id = rig.request.starts.single;
      rig.request.emitScanReady(id);
      await tester.pump();
      await rig.request.emitReview(id);
      await tester.pumpAndSettle();
      final frozen = rig.app.requests.review;
      expect(rig.app.requests.phase, RequestPhase.reviewing);
      expect(frozen, isNotNull);
      final couldApprove = rig.app.requests.canApprove;
      expect(couldApprove, isTrue);
      service.result = mixedSettings;
      await rig.app.connections!.refresh();
      await tester.pumpAndSettle();
      expect(find.text(ScreenCopy.connectedToNetwork), findsOneWidget);
      expect(
        tester.getRect(find.text(ScreenCopy.connectedToNetwork)).top,
        greaterThan(
          tester.getRect(vaultControl(VaultSemanticIds.reviewSource)).bottom,
        ),
      );
      expect(rig.app.requests.review, same(frozen));
      expect(rig.app.requests.canApprove, couldApprove);
      expect(rig.request.cancellations, isEmpty);
      expect(rig.request.approvals, isEmpty);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'f8-active-during-review',
        viewport: viewport,
        primaryControls: ['Cancel request'],
      );
    },
  );
}
