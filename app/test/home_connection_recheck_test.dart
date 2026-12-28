import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart'
    show debugDefaultTargetPlatformOverride;
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/tokens.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart'
    as foundation;
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/features/home/screens/home_status_content.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

class _RecheckService extends ConnectionFake {
  bool failed = false;
  Stream<ConnectionObservation> Function()? onWatch;

  @override
  Future<ConnectionObservation> read() async {
    if (failed) throw StateError('synthetic unavailable read');
    return super.read();
  }

  @override
  Stream<ConnectionObservation> watchPath(int generation) =>
      onWatch?.call() ??
      Stream.value(failed ? ConnectionObservation.unknown(support) : result);
}

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    if (iosCaptureFontPath.isEmpty) {
      await loadIosCaptureFonts(useSdkTestFont: true);
    }
  });
  setUp(() {
    ConnectionSignalPanel.debugDisableMotion = true;
    addTearDown(() => ConnectionSignalPanel.debugDisableMotion = false);
  });

  for (final ios in [false, true]) {
    for (final resume in [false, true]) {
      testWidgets(
        'location alone allows continuation ios=$ios resume=$resume',
        (tester) async {
          final viewport = captureViewports.firstWhere(
            (v) =>
                v.textScale == (resume ? 2 : 1) &&
                v.brightness == (ios ? Brightness.light : Brightness.dark),
          );
          configureCaptureViewport(tester, viewport, safeArea: true);
          debugDefaultTargetPlatformOverride = ios
              ? TargetPlatform.iOS
              : TargetPlatform.android;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          final haptics = <Object?>[];
          final messenger = tester.binding.defaultBinaryMessenger;
          messenger.setMockMethodCallHandler(SystemChannels.platform, (
            call,
          ) async {
            if (call.method == 'HapticFeedback.vibrate') {
              haptics.add(call.arguments);
            }
            return null;
          });
          addTearDown(
            () => messenger.setMockMethodCallHandler(
              SystemChannels.platform,
              null,
            ),
          );
          final service = _RecheckService()
            ..support = ios
                ? ConnectionSupport.iosPath
                : ConnectionSupport.observed
            ..result = ios
                ? const ConnectionObservation.networkPath(
                    NetworkConnectionStatus.detected,
                    {ConnectionInterface.wifi},
                    ConnectionSetting.on,
                  )
                : const ConnectionObservation(
                    support: ConnectionSupport.observed,
                    airplaneMode: ConnectionSetting.off,
                    wifi: ConnectionSetting.off,
                    bluetooth: ConnectionSetting.off,
                    locationServices: ConnectionSetting.on,
                    usbDebugging: UsbDebuggingSetting.unknown,
                  );
          final connections = ConnectionStateController(service)
            ..onLifecycle(AppLifecycleState.resumed);
          final rig = RetirementRig(connections: connections);
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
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
                theme: buildAppTheme(viewport.brightness),
                home: ProductShell(
                  controller: rig.app,
                  connectionState: connections,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (find.byType(BottomSheet).evaluate().isEmpty) {
            await tester.tap(
              vaultControl(VaultSemanticIds.homeConnectionWarning),
            );
            await tester.pumpAndSettle();
          }
          final check = find.text(ScreenCopy.checkAgain);
          if (ios) {
            await tester.tap(check);
            await tester.pumpAndSettle();
            final notice = find.text('Network still detected.');
            expect(
              tester
                  .getSemantics(notice)
                  .getSemanticsData()
                  .flagsCollection
                  .isLiveRegion,
              isTrue,
            );
            expect(haptics, contains('HapticFeedbackType.warningNotification'));
          }
          haptics.clear();
          service.result = ios
              ? const ConnectionObservation.networkPath(
                  NetworkConnectionStatus.notDetected,
                  {},
                  ConnectionSetting.on,
                )
              : const ConnectionObservation(
                  support: ConnectionSupport.observed,
                  airplaneMode: ConnectionSetting.on,
                  wifi: ConnectionSetting.off,
                  bluetooth: ConnectionSetting.off,
                  locationServices: ConnectionSetting.on,
                  usbDebugging: UsbDebuggingSetting.unknown,
                );
          if (resume) {
            connections.onLifecycle(AppLifecycleState.inactive);
            await tester.pumpAndSettle();
            expect(find.byType(BottomSheet), findsOneWidget);
            expect(haptics, isEmpty);
            unawaited(
              showDialog<void>(
                context: tester.element(find.byType(BottomSheet)),
                useRootNavigator: false,
                builder: (_) => const AlertDialog(title: Text('Another route')),
              ),
            );
            await tester.pumpAndSettle();
            connections.onLifecycle(AppLifecycleState.resumed);
            await tester.pumpAndSettle();
            expect(find.text('Another route'), findsOneWidget);
            expect(haptics, isEmpty);
            Navigator.of(tester.element(find.text('Another route'))).pop();
          } else {
            await tester.tap(check);
          }
          await tester.pumpAndSettle();
          expect(find.byType(BottomSheet), findsNothing);
          expect(
            find.text(
              'Ready to scan.\nConsider turning off Location Services.',
            ),
            findsOneWidget,
          );
          final toast = tester.getRect(
            find.byKey(const ValueKey('vault-toast-card')),
          );
          final settings = vaultControl(VaultSemanticIds.settingsEntry);
          final gear = tester.getRect(settings);
          expect(
            toast.contains(Offset(viewport.size.width / 2, gear.center.dy)),
            isTrue,
          );
          expect(toast.top, greaterThanOrEqualTo(47));
          expect(toast.left, 16);
          expect(toast.right, viewport.size.width - 16);
          expect(toast.contains(gear.center), isTrue);
          expect(settings.hitTestable(), findsNothing);
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'location-only',
            viewport: viewport,
            primaryControls: const ['Scan request'],
          );
          await tester.tapAt(gear.center);
          await tester.pumpAndSettle();
          expect(find.byKey(const ValueKey('vault-toast-card')), findsNothing);
          expect(settings.hitTestable(), findsOneWidget);
          expect(rig.app.homeConnectionBlocked, isFalse);
          expect(rig.app.ignoredOfflineRisk, isFalse);
          expect(
            haptics.where(
              (value) =>
                  value ==
                  (ios
                      ? 'HapticFeedbackType.successNotification'
                      : 'HapticFeedbackType.mediumImpact'),
            ),
            hasLength(1),
          );
        },
      );
    }
  }

  for (final sample in [
    (
      blocks: true,
      name: 'Android Bluetooth only',
      observation: const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.on,
        wifi: ConnectionSetting.off,
        bluetooth: ConnectionSetting.on,
        locationServices: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      ),
      detected: false,
    ),
    (
      blocks: false,
      name: 'Android Location Services only',
      observation: const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.on,
        wifi: ConnectionSetting.off,
        bluetooth: ConnectionSetting.off,
        locationServices: ConnectionSetting.on,
        usbDebugging: UsbDebuggingSetting.unknown,
      ),
      detected: false,
    ),
    (
      blocks: true,
      name: 'Android all known settings active',
      observation: const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.off,
        wifi: ConnectionSetting.on,
        bluetooth: ConnectionSetting.on,
        locationServices: ConnectionSetting.on,
        usbDebugging: UsbDebuggingSetting.unknown,
      ),
      detected: false,
    ),
    (
      blocks: false,
      name: 'iOS Location Services with no detected path',
      observation: const ConnectionObservation.networkPath(
        NetworkConnectionStatus.notDetected,
        {},
        ConnectionSetting.on,
      ),
      detected: false,
    ),
    (
      blocks: true,
      name: 'iOS detected path',
      observation: const ConnectionObservation.networkPath(
        NetworkConnectionStatus.detected,
        {ConnectionInterface.wifi},
        ConnectionSetting.off,
      ),
      detected: true,
    ),
    (
      blocks: true,
      name: 'iOS detected path and Location Services',
      observation: const ConnectionObservation.networkPath(
        NetworkConnectionStatus.detected,
        {ConnectionInterface.cellular},
        ConnectionSetting.on,
      ),
      detected: true,
    ),
  ]) {
    testWidgets('Home warning policy for ${sample.name}', (tester) async {
      configureCaptureViewport(
        tester,
        remainingScreenViewports.first,
        safeArea: true,
      );
      final service = ConnectionFake()
        ..support = sample.observation.support
        ..result = sample.observation;
      final connections = ConnectionStateController(service)
        ..onLifecycle(AppLifecycleState.resumed);
      final native = CustodyObservationNative();
      final rig = RetirementRig(native: native, connections: connections);
      addTearDown(() async {
        await rig.dispose();
        connections.dispose();
      });
      await rig.app.refreshInventory();
      await connections.refresh();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app, connectionState: connections),
        ),
      );
      await tester.pumpAndSettle();
      if (!sample.blocks) {
        expect(rig.app.homeConnectionBlocked, isFalse);
        expect(find.byType(BottomSheet), findsNothing);
        expect(find.text("This phone isn't fully offline"), findsNothing);
        return;
      }
      if (find.byType(BottomSheet).evaluate().isEmpty) {
        await tester.tap(vaultControl(VaultSemanticIds.homeConnectionWarning));
        await tester.pumpAndSettle();
      }
      final probes = native.probeCalls;
      expect(
        find.text(
          sample.detected || sample.observation.wifi == ConnectionSetting.on
              ? 'This phone is connected to a network'
              : "This phone isn't fully offline",
        ),
        findsOneWidget,
      );
      expect(find.text('Set this phone offline'), findsNothing);
      final panel = find.byType(ConnectionSignalPanel);
      expect(panel, findsOneWidget);
      expect(rig.app.homeConnectionBlocked, isTrue);
      expect(rig.app.ignoredOfflineRisk, isFalse);
      expect(
        find.text(ScreenCopy.ignoreAndProceed).hitTestable(),
        findsOneWidget,
      );
      await tester.tap(find.text(ScreenCopy.checkAgain));
      await tester.pumpAndSettle();
      expect(rig.app.homeConnectionBlocked, isTrue);
      expect(rig.app.ignoredOfflineRisk, isFalse);
      expect(
        find.text(
          sample.detected
              ? 'Network still detected.'
              : sample.observation.wifi == ConnectionSetting.on
              ? 'This phone is connected to a network'
              : "This phone isn't fully offline",
        ),
        findsOneWidget,
      );
      expect(native.probeCalls, probes);
      if (sample.name == 'Android all known settings active') {
        final bounds = tester.getRect(find.byType(VaultFloatingSheet));
        final panelBounds = tester.getRect(panel);
        service.result = const ConnectionObservation(
          support: ConnectionSupport.observed,
          airplaneMode: ConnectionSetting.on,
          wifi: ConnectionSetting.off,
          bluetooth: ConnectionSetting.on,
          locationServices: ConnectionSetting.on,
          usbDebugging: UsbDebuggingSetting.unknown,
        );
        await connections.refresh();
        await tester.pumpAndSettle();
        expect(find.text("This phone isn't fully offline"), findsOneWidget);
        expect(tester.getRect(panel), panelBounds);
        expect(tester.getRect(find.byType(VaultFloatingSheet)), bounds);
      }
      await tester.tap(
        vaultControl(VaultSemanticIds.homeIgnoreConnectionWarning),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(rig.app.ignoredOfflineRisk, isTrue);
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Android recheck keeps the sheet while Airplane Mode is off', (
    tester,
  ) async {
    final service = _RecheckService()
      ..support = ConnectionSupport.observed
      ..result = const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.off,
        wifi: ConnectionSetting.off,
        bluetooth: ConnectionSetting.off,
        locationServices: ConnectionSetting.off,
        usbDebugging: UsbDebuggingSetting.unknown,
      );
    final connections = ConnectionStateController(service)
      ..onLifecycle(AppLifecycleState.resumed);
    final rig = RetirementRig(
      native: CustodyObservationNative(),
      connections: connections,
    );
    addTearDown(() async {
      await rig.dispose();
      connections.dispose();
    });
    await rig.app.refreshInventory();
    await connections.refresh();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app, connectionState: connections),
      ),
    );
    await tester.pumpAndSettle();
    if (find.byType(BottomSheet).evaluate().isEmpty) {
      await tester.tap(vaultControl(VaultSemanticIds.homeConnectionWarning));
      await tester.pumpAndSettle();
    }
    expect(find.byType(BottomSheet), findsOneWidget);
    await tester.ensureVisible(find.text(ScreenCopy.checkAgain));
    await tester.tap(find.text(ScreenCopy.checkAgain));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsOneWidget);
    expect(rig.app.homeConnectionBlocked, isTrue);
    expect(rig.app.ignoredOfflineRisk, isFalse);

    service.result = const ConnectionObservation(
      support: ConnectionSupport.observed,
      airplaneMode: ConnectionSetting.on,
      wifi: ConnectionSetting.off,
      bluetooth: ConnectionSetting.off,
      locationServices: ConnectionSetting.off,
      usbDebugging: UsbDebuggingSetting.unknown,
    );
    await tester.ensureVisible(find.text(ScreenCopy.checkAgain));
    await tester.tap(find.text(ScreenCopy.checkAgain));
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
    expect(rig.app.homeConnectionBlocked, isFalse);
    expect(tester.takeException(), isNull);
  });

  for (final detected in [false, true]) {
    for (final viewport in captureViewports.where((v) => v.textScale == 1)) {
      testWidgets(
        'checking ${detected ? 'detected network' : 'settings-only unknown'} ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          final service = _RecheckService()
            ..support = detected
                ? ConnectionSupport.iosPath
                : ConnectionSupport.observed
            ..result = detected
                ? const ConnectionObservation.networkPath(
                    NetworkConnectionStatus.detected,
                    {ConnectionInterface.wifi},
                    ConnectionSetting.off,
                  )
                : const ConnectionObservation(
                    support: ConnectionSupport.observed,
                    airplaneMode: ConnectionSetting.on,
                    wifi: ConnectionSetting.on,
                    bluetooth: ConnectionSetting.unknown,
                    locationServices: ConnectionSetting.off,
                    usbDebugging: UsbDebuggingSetting.unknown,
                  );
          final connections = ConnectionStateController(service)
            ..onLifecycle(AppLifecycleState.resumed);
          final native = CustodyObservationNative();
          final rig = RetirementRig(native: native, connections: connections);
          final pending = Completer<ConnectionObservation>();
          addTearDown(() async {
            if (!pending.isCompleted) pending.complete(service.result);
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
                theme: buildAppTheme(viewport.brightness),
                home: ProductShell(
                  controller: rig.app,
                  connectionState: connections,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (find.byType(BottomSheet).evaluate().isEmpty) {
            await tester.tap(
              vaultControl(VaultSemanticIds.homeConnectionWarning),
            );
            await tester.pumpAndSettle();
          }
          final panel = find.byType(ConnectionSignalPanel);
          expect(panel, findsOneWidget);
          final panelElement = tester.element(panel);
          final sheetBounds = tester.getRect(find.byType(VaultFloatingSheet));
          final panelBounds = tester.getRect(panel);

          final probes = native.probeCalls;
          service.onRead = () => pending.future;
          service.onWatch = () => Stream.fromFuture(pending.future);
          await tester.tap(find.text(ScreenCopy.checkAgain));
          await tester.pumpAndSettle();
          expect(find.text(ScreenCopy.homeCheckingConnection), findsOneWidget);
          expect(panel, findsOneWidget);
          expect(tester.element(panel), same(panelElement));
          expect(tester.getRect(panel), panelBounds);
          expect(tester.getRect(find.byType(VaultFloatingSheet)), sheetBounds);
          expect(
            find.text('This phone is connected to a network'),
            findsOneWidget,
          );
          expect(find.text('Set this phone offline'), findsNothing);
          expect(
            vaultControl(VaultSemanticIds.homeIgnoreConnectionWarning)
                .hitTestable(),
            findsOneWidget,
          );
          expect(rig.app.homeConnectionBlocked, isTrue);
          expect(rig.app.ignoredOfflineRisk, isFalse);
          expect(native.probeCalls, probes);
          if (!detected) {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'home-connection-checking-settings-only',
              viewport: viewport,
              primaryControls: const [
                'Checking…',
                'Ignore until Vizor Vault closes',
              ],
              evidence: const {
                'publicFixturesOnly': true,
                'observedNetwork': false,
                'hero': false,
              },
            );
          }
          pending.complete(service.result);
          await tester.pumpAndSettle();
          expect(
            find.text(ScreenCopy.checkAgain).hitTestable(),
            findsOneWidget,
          );
          expect(rig.app.homeConnectionBlocked, isTrue);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final viewport in remainingScreenViewports.where(
    (viewport) => viewport.size.width != 375,
  )) {
    testWidgets(
      'settings-only warning keeps its panel and controls during Check ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final service = _RecheckService()
          ..result = const ConnectionObservation(
            support: ConnectionSupport.observed,
            airplaneMode: ConnectionSetting.off,
            wifi: ConnectionSetting.on,
            bluetooth: ConnectionSetting.on,
            locationServices: ConnectionSetting.on,
            usbDebugging: UsbDebuggingSetting.unknown,
          )
          ..onOpen = () async => throw StateError('synthetic settings failure');
        final connections = ConnectionStateController(service)
          ..onLifecycle(AppLifecycleState.resumed);
        final native = CustodyObservationNative();
        final rig = RetirementRig(native: native, connections: connections);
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
              theme: buildAppTheme(viewport.brightness),
              home: ProductShell(
                controller: rig.app,
                connectionState: connections,
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (find.byType(BottomSheet).evaluate().isEmpty) {
          await tester.tap(
            vaultControl(VaultSemanticIds.homeConnectionWarning),
          );
          await tester.pumpAndSettle();
        }
        final sheet = find.byType(BottomSheet);
        expect(sheet, findsOneWidget);
        expect(find.text('Set this phone offline'), findsNothing);
        expect(
          find.text('This phone is connected to a network'),
          findsOneWidget,
        );
        final orb = find.byType(ConnectionSignalPanel);
        expect(orb, findsOneWidget);
        final check = find.text('Check again');
        final ignore = find.text('Ignore until Vizor Vault closes');
        final checkBounds = tester.getRect(check);
        final ignoreBounds = tester.getRect(ignore);
        final scroll = tester.state<ScrollableState>(
          find
              .descendant(
                of: find.byType(BottomSheet),
                matching: find.byType(Scrollable),
              )
              .last,
        );
        scroll.position.jumpTo(scroll.position.maxScrollExtent);
        await tester.pumpAndSettle();
        expect(orb, findsOneWidget);
        expect(tester.getRect(check).size, checkBounds.size);
        expect(tester.getRect(ignore).size, ignoreBounds.size);
        final probes = native.probeCalls;
        await tester.tap(check);
        await tester.pumpAndSettle();
        expect(find.text('This phone is still not offline.'), findsOneWidget);
        final pending = Completer<ConnectionObservation>();
        addTearDown(() {
          if (!pending.isCompleted) pending.complete(service.result);
        });
        service.onRead = () => pending.future;
        await tester.tap(check);
        await tester.pump();
        expect(find.text('Checking…'), findsOneWidget);
        expect(find.text('This phone is still not offline.'), findsOneWidget);
        expect(
          find.byKey(const ValueKey('vault.connection.setting.wifi')),
          findsOneWidget,
        );
        expect(
          find.byKey(const ValueKey('vault.connection.setting.location')),
          findsOneWidget,
        );
        expect(ignore.hitTestable(), findsOneWidget);
        expect(orb, findsOneWidget);
        pending.complete(service.result);
        await tester.pumpAndSettle();
        service.onRead = null;
        expect(find.text('This phone is still not offline.'), findsOneWidget);
        scroll.position.jumpTo(0);
        await tester.pumpAndSettle();
        await connections.openSettings();
        await tester.pumpAndSettle();
        expect(orb, findsOneWidget);
        expect(find.text('This phone is still not offline.'), findsNothing);
        final guidance = find.text(
          controllerMessageText(connections.settingsFailure!),
        );
        expect(guidance, findsOneWidget);
        await tester.ensureVisible(ignore);
        await tester.pumpAndSettle();
        expect(check.hitTestable(), findsOneWidget);
        expect(ignore.hitTestable(), findsOneWidget);
        final frame = tester.getRect(find.byType(BottomSheet));
        final guidanceBounds = tester.getRect(guidance);
        debugPrint(
          jsonEncode({
            'connectionFailureGeometry': viewport.name,
            'frame': [frame.left, frame.top, frame.width, frame.height],
            'heroHeight': 0,
            'bodyViewport': scroll.position.viewportDimension,
            'bodyRequired':
                scroll.position.viewportDimension +
                scroll.position.maxScrollExtent,
            'scrollExtent': scroll.position.maxScrollExtent,
            'guidance': [guidanceBounds.top, guidanceBounds.bottom],
            'check': [tester.getRect(check).top, tester.getRect(check).bottom],
            'ignore': [
              tester.getRect(ignore).top,
              tester.getRect(ignore).bottom,
            ],
          }),
        );
        if (const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY')
            .isNotEmpty) {
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'home-connection-settings-failure-first-frame',
            viewport: viewport,
            primaryControls: const [
              'Check again',
              'Ignore until Vizor Vault closes',
            ],
            evidence: {
              'bodyAvailable': scroll.position.viewportDimension,
              'bodyRequired':
                  scroll.position.viewportDimension +
                  scroll.position.maxScrollExtent,
              'scrollExtent': scroll.position.maxScrollExtent,
              'firstFrameScrollOffset': scroll.position.pixels,
            },
          );
        }
        await Scrollable.ensureVisible(tester.element(guidance), alignment: .5);
        await tester.pumpAndSettle();
        expect(guidance.hitTestable(), findsOneWidget);
        expect(check.hitTestable(), findsOneWidget);
        expect(ignore.hitTestable(), findsOneWidget);
        expect(rig.app.ignoredOfflineRisk, isFalse);
        expect(native.probeCalls, probes);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final ios in [false, true]) {
    for (final partial in [false, true]) {
      for (final viewport in captureViewports) {
        final platform = ios ? 'iOS' : 'Android';
        testWidgets(
          '$platform ${partial ? 'partial' : 'failed'} recheck stays manual until observed clear ${viewport.name}',
          (tester) async {
            configureCaptureViewport(tester, viewport, safeArea: true);
            final service = _RecheckService()
              ..support = ios
                  ? ConnectionSupport.iosPath
                  : ConnectionSupport.observed
              ..result = ios
                  ? const ConnectionObservation.networkPath(
                      NetworkConnectionStatus.detected,
                      {ConnectionInterface.wifi},
                      ConnectionSetting.off,
                    )
                  : const ConnectionObservation(
                      support: ConnectionSupport.observed,
                      airplaneMode: ConnectionSetting.on,
                      wifi: ConnectionSetting.on,
                      bluetooth: ConnectionSetting.off,
                      locationServices: ConnectionSetting.off,
                      usbDebugging: UsbDebuggingSetting.unknown,
                    );
            final active = service.result;
            final connections = ConnectionStateController(service)
              ..onLifecycle(AppLifecycleState.resumed);
            final native = CustodyObservationNative();
            final rig = RetirementRig(native: native, connections: connections);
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
                  theme: buildAppTheme(viewport.brightness),
                  home: ProductShell(
                    controller: rig.app,
                    connectionState: connections,
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            if (find.byType(BottomSheet).evaluate().isEmpty) {
              await tester.tap(
                vaultControl(VaultSemanticIds.homeConnectionWarning),
              );
              await tester.pumpAndSettle();
            }
            expect(find.byType(BottomSheet), findsOneWidget);
            Future<void> expectObservedSectionGaps({
              bool rechecked = false,
            }) async {
              final scroll = tester.state<ScrollableState>(
                find
                    .descendant(
                      of: find.byType(BottomSheet),
                      matching: find.byType(Scrollable),
                    )
                    .last,
              );
              scroll.position.jumpTo(scroll.position.maxScrollExtent);
              await tester.pumpAndSettle();
              final settingsCard = find
                  .descendant(
                    of: find.byType(BottomSheet),
                    matching: find.byType(GroupCard),
                  )
                  .first;
              final checkButton = find.ancestor(
                of: find.text('Check again'),
                matching: find.byType(foundation.VaultButton),
              );
              final cardBottom = tester.getRect(settingsCard).bottom;
              final checkTop = tester.getRect(checkButton).top;
              if (rechecked) {
                final noticeRect = tester.getRect(
                  find.text('This phone is still not offline.'),
                );
                expect(
                  noticeRect.top - cardBottom,
                  closeTo(VaultSpace.sm, .01),
                );
                expect(
                  checkTop - noticeRect.bottom,
                  closeTo(VaultSpace.md, .01),
                );
              } else {
                expect(checkTop - cardBottom, closeTo(VaultSpace.md, .01));
              }
              expect(find.text('Check again').hitTestable(), findsOneWidget);
              expect(tester.takeException(), isNull);
            }

            if (!ios) await expectObservedSectionGaps();
            final probes = native.probeCalls;
            service.failed = !partial;
            if (partial) {
              service.result = ios
                  ? const ConnectionObservation.networkPath(
                      NetworkConnectionStatus.notDetected,
                      {},
                      ConnectionSetting.unknown,
                    )
                  : const ConnectionObservation(
                      support: ConnectionSupport.observed,
                      airplaneMode: ConnectionSetting.on,
                      wifi: ConnectionSetting.unknown,
                      bluetooth: ConnectionSetting.off,
                      locationServices: ConnectionSetting.off,
                      usbDebugging: UsbDebuggingSetting.unknown,
                    );
            }
            await tester.ensureVisible(find.text('Check again'));
            await tester.tap(find.text('Check again'));
            await tester.pumpAndSettle();
            if (!partial && (ios || viewport.textScale == 1)) {
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: 'home-recheck-unavailable-${platform.toLowerCase()}',
                viewport: viewport,
                primaryControls: const ['Check again', 'Close'],
                evidence: {
                  'sheetVisible': find.byType(BottomSheet).evaluate().length,
                  'blockingCauses': connections.observation.homeBlockingCauses
                      .map((cause) => cause.name)
                      .toList(),
                },
              );
            }
            expect(find.byType(BottomSheet), findsOneWidget);
            expect(find.byType(HomeContent), findsOneWidget);
            expect(find.byType(HomeStatusContent), findsNothing);
            expect(
              tester
                  .getRect(vaultControl(VaultSemanticIds.settingsEntry))
                  .center
                  .dx,
              greaterThan(viewport.size.width * .8),
            );
            if (ios && !partial) {
              expect(find.text('Check settings manually'), findsOneWidget);
              final explanation = find.text(
                "Vault couldn’t verify this phone’s network connection.",
              );
              expect(explanation, findsOneWidget);
              expect(
                tester
                    .getSemantics(explanation)
                    .getSemanticsData()
                    .flagsCollection
                    .isLiveRegion,
                isTrue,
              );
              expect(
                find.text('Some connection settings could not be checked.'),
                findsNothing,
              );
              expect(find.text('Check manually'), findsNothing);
              expect(find.text('Turn on Airplane Mode.'), findsOneWidget);
              expect(
                find.text('Turn off Wi-Fi and Bluetooth.'),
                findsOneWidget,
              );
              final advice = find.text(
                'For extra privacy, turn off Location Services in Settings › Privacy & Security.',
              );
              if (viewport.textScale == 1) {
                expect(
                  tester.getRect(advice).bottom,
                  lessThan(tester.getRect(find.text('Check again')).top),
                );
              }
              await tester.ensureVisible(advice);
              await tester.pumpAndSettle();
              expect(advice.hitTestable(), findsOneWidget);
              expect(find.text('Check again').hitTestable(), findsOneWidget);
              expect(find.byType(ConnectionSignalPanel), findsNothing);
            } else {
              expect(
                find.text('Some connection settings could not be checked.'),
                findsOneWidget,
              );
              expect(find.text('Check manually'), findsWidgets);
              expect(
                find.text('Confirm the settings this phone cannot read.'),
                findsNothing,
              );
              final incomplete = tester.getRect(
                find.text('Some connection settings could not be checked.'),
              );
              final facts = tester.getRect(
                find
                    .descendant(
                      of: find.byType(BottomSheet),
                      matching: find.byType(GroupCard),
                    )
                    .first,
              );
              expect(incomplete.bottom, lessThan(facts.top));
              expect(find.byType(ConnectionSignalPanel), findsOneWidget);
            }
            if (ios && partial) {
              expect(find.text('No network detected.'), findsOneWidget);
              expect(
                find.text('Open Control Center and turn on Airplane Mode.'),
                findsOneWidget,
              );
              expect(
                find.text(
                  'Location Services is in Settings › Privacy & Security.',
                ),
                findsOneWidget,
              );
              expect(
                find.text('Location Services: system location settings.'),
                findsNothing,
              );
              expect(
                find.text(
                  'Airplane Mode, Wi-Fi & Bluetooth: system connection settings.',
                ),
                findsNothing,
              );
            } else {
              expect(
                find.text('Open Control Center and turn on Airplane Mode.'),
                findsNothing,
              );
              expect(
                find.text(
                  'Airplane Mode, Wi-Fi & Bluetooth: system connection settings.',
                ),
                findsNothing,
              );
              expect(
                find.text('Location Services: system location settings.'),
                findsNothing,
              );
            }
            expect(find.text('Set this phone offline'), findsNothing);
            expect(connections.observation.homeBlockingCauses, isEmpty);
            expect(rig.app.homeConnectionBlocked, isFalse);
            expect(rig.app.ignoredOfflineRisk, isFalse);
            expect(find.text('Ignore and proceed'), findsNothing);
            expect(native.probeCalls, probes);

            service
              ..failed = false
              ..result = active;
            await tester.ensureVisible(find.text('Check again'));
            await tester.tap(find.text('Check again'));
            await tester.pumpAndSettle();
            expect(find.byType(BottomSheet), findsOneWidget);
            expect(rig.app.homeConnectionBlocked, isTrue);
            expect(rig.app.ignoredOfflineRisk, isFalse);
            if (!ios) {
              final notice = find.text('This phone is still not offline.');
              expect(notice, findsOneWidget);
              await expectObservedSectionGaps(rechecked: true);
              await tester.ensureVisible(notice);
              await tester.pumpAndSettle();
              expect(notice.hitTestable(), findsOneWidget);
              expect(find.text('Check again').hitTestable(), findsOneWidget);
              expect(
                find.text('Ignore until Vizor Vault closes').hitTestable(),
                findsOneWidget,
              );
              expect(tester.takeException(), isNull);
            }

            service.result = ios
                ? const ConnectionObservation.networkPath(
                    NetworkConnectionStatus.notDetected,
                    {},
                    ConnectionSetting.off,
                  )
                : quietConnections;
            await tester.ensureVisible(find.text('Check again'));
            await tester.tap(find.text('Check again'));
            await tester.pumpAndSettle();
            expect(find.byType(BottomSheet), findsNothing);
            expect(rig.app.homeConnectionBlocked, isFalse);
            expect(rig.app.ignoredOfflineRisk, isFalse);
            expect(native.probeCalls, probes);
          },
        );
      }
    }
  }
}
