import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/controller_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/native/private_operation.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/scanning/state/unified_scan_controller.dart';
import 'package:vizor_vault/features/scanning/screens/unified_scan_screen.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

const _neutral =
    '2222222222222222222222222222222222222222222222222222222222222222';
const _selected =
    '3333333333333333333333333333333333333333333333333333333333333333';

UnifiedScanSession _session(String id) => UnifiedScanSession.fromReply({
  'version': 1,
  'id': id,
  'handle': _neutral,
  'generation': 7,
  'phase': 'scanning',
}, id);

UnifiedScanSelection _selection(
  UnifiedScanSession session, {
  String kind = 'request',
  String requestState = 'scanning',
}) => UnifiedScanSelection.fromReply({
  'version': 1,
  'id': session.id,
  'handle': session.handle,
  'generation': session.generation,
  'selection': kind,
  'session': {
    'version': 1,
    'id': session.id,
    'handle': _selected,
    if (kind == 'request') ...{
      'phase': 'scanning',

      'replacementCandidate': false,
      'signingRound': true,
    },
  },
  if (kind == 'request') 'requestState': requestState,
  if (kind == 'request')
    'progress': {'uniqueFragments': 1, 'expectedFragments': 9},
}, session);

UnifiedScanEvent _event(
  UnifiedScanSession session,
  String phase, {
  String? id,
  String? handle,
  int? generation,
  String errorCode = 'native',
  String guidanceCode = 'unsupported_qr',
  String? detectedNetwork,
}) => UnifiedScanEvent.fromNative({
  'version': 1,
  'id': id ?? session.id,
  'handle': handle ?? session.handle,
  'generation': generation ?? session.generation,
  'phase': phase,
  'result': phase == 'unsupported'
      ? {'code': guidanceCode, 'detectedNetwork': detectedNetwork}
      : phase == 'error'
      ? {'code': errorCode}
      : {},
});

final class _Camera implements CameraPermissionClient {
  int requests = 0;
  bool allowed = true;
  Completer<bool>? permissionReply;
  @override
  Future<bool> requestPermission() async {
    requests++;
    return permissionReply == null ? allowed : await permissionReply!.future;
  }
}

final class _Prepared implements PreparedUnifiedSelection {
  _Prepared(this.selectedHandle, this.log, this.onCleanup);
  @override
  final String selectedHandle;
  final List<String> log;
  final void Function(String handle) onCleanup;
  PrivateCloseOutcome outcome = PrivateCloseOutcome.released;
  int commits = 0;
  int cleanups = 0;
  Object? cleanupFailure;
  final cleanupArguments = <NativeFailure?>[];
  String? terminalCode;
  bool active = true;
  @override
  int selectedStateEpoch = 0;
  @override
  bool get acceptsSelectedState => active;
  @override
  void preserveSelectedTerminalCause(SelectedScanSnapshot state) {
    if (state.phase != SelectedScanPhase.error &&
        state.phase != SelectedScanPhase.revoked) {
      throw const NativeFailure('invalid_selected_scan_state');
    }
    terminalCode ??= state.code;
  }

  @override
  String? applySelectedState(SelectedScanSnapshot state) {
    log.add('apply-${state.phase.name}');
    if (state.phase == SelectedScanPhase.error ||
        state.phase == SelectedScanPhase.revoked) {
      terminalCode ??= state.code;
    }
    return terminalCode;
  }

  @override
  void commit() {
    commits++;
    log.add('commit');
  }

  @override
  Future<PrivateCloseOutcome> cleanup({NativeFailure? failure}) async {
    cleanups++;
    cleanupArguments.add(failure);
    active = false;
    log.add('selected-cleanup');
    if (cleanupFailure case final failure?) throw failure;
    if (outcome != PrivateCloseOutcome.failed) onCleanup(selectedHandle);
    return outcome;
  }
}

final class _Service implements UnifiedScanClient {
  _Service({this.requestState = 'scanning'}) : selectedPhase = requestState;
  final String requestState;
  String selectedPhase;
  int selectedRevision = 1;
  String selectedCode = 'native';
  final eventsController = StreamController<UnifiedScanEvent>.broadcast(
    sync: true,
  );
  final privacyController = StreamController<String>.broadcast(sync: true);
  final selectedHintsController =
      StreamController<SelectedScanStateHint>.broadcast(sync: true);
  final log = <String>[];
  final starts = <String>[];
  Object? startFailure;
  final purposes = <UnifiedScanPurpose>[];
  final cancels = <String>[];
  final cancelledHidden = <String>[];
  final selectionAcks = <String>[];
  final consumedRevisions = <int>[];
  final selectedConsumeResults = <SelectedScanConsumeStatus>[];
  Object? selectedConsumeFailure;
  bool revokeOnCancel = false;
  void Function(int, SelectedScanConsumeStatus)? onSelectedConsume;
  int selectedReads = 0;
  bool selectedConsumed = false;
  int selectedReadsInFlight = 0;
  int maxSelectedReadsInFlight = 0;
  Completer<void>? selectedReadGate;
  Object? selectedReadFailure;
  bool passiveOwner = false;
  bool selectionAckProcessed = false;
  Completer<void>? selectionReceipt;
  Completer<UnifiedScanSelection>? hiddenReply;
  Object? hiddenFailure;
  late UnifiedScanSession session;
  UnifiedScanSelection? selection;

  @override
  Stream<UnifiedScanEvent> get events => eventsController.stream;
  @override
  Stream<SelectedScanStateHint> get selectedStateHints =>
      selectedHintsController.stream;
  @override
  Stream<String> get privacyRevocations => privacyController.stream;
  @override
  Future<UnifiedScanSession> start(
    String id, {
    required UnifiedScanPurpose purpose,
  }) async {
    starts.add(id);
    purposes.add(purpose);
    if (startFailure case final failure?) throw failure;
    passiveOwner = true;
    selectionAckProcessed = false;
    session = _session(id);
    selection = _selection(session, requestState: requestState);
    return session;
  }

  @override
  Future<UnifiedScanSelection> adopt(UnifiedScanSession session) async {
    log.add('adopt');
    if (hiddenFailure case final failure?) throw failure;
    return hiddenReply?.future ?? selection!;
  }

  @override
  Future<void> acknowledgeSelection(
    UnifiedScanSession session,
    UnifiedScanSelection selection,
  ) async {
    selectionAcks.add(selection.selectedHandle);
    selectionAckProcessed = true;
    log.add('selection-ack');
    await selectionReceipt?.future;
  }

  @override
  Future<void> acknowledgePresentation(UnifiedScanSelection selection) async {}

  @override
  Future<SelectedScanState> readSelectedState(
    UnifiedRequestSelection selection,
  ) async {
    selectedReads++;
    selectedReadsInFlight++;
    if (selectedReadsInFlight > maxSelectedReadsInFlight) {
      maxSelectedReadsInFlight = selectedReadsInFlight;
    }
    log.add('selected-read');
    final revision = selectedRevision;
    final phase = selectedPhase;
    final consumed = selectedConsumed;
    final code = selectedCode;
    try {
      await selectedReadGate?.future;
      if (selectedReadFailure case final failure?) throw failure;
      return SelectedScanState.fromReply({
        'version': 1,
        'id': selection.session.id,
        'handle': selection.selectedHandle,
        'status': 'snapshot',
        'revision': revision,
        'phase': phase,
        'consumed': consumed,
        if (phase == 'scanning' || phase == 'scanReady') ...{
          'progress': {'uniqueFragments': 1, 'expectedFragments': 9},
        } else
          'code': code,
      }, selection);
    } finally {
      selectedReadsInFlight--;
    }
  }

  @override
  Future<SelectedScanConsumeStatus> consumeSelectedState(
    UnifiedRequestSelection selection,
    int revision,
  ) async {
    consumedRevisions.add(revision);
    log.add('selected-consume');
    if (selectedConsumeFailure case final failure?) throw failure;
    final status = selectedConsumeResults.isEmpty
        ? SelectedScanConsumeStatus.consumed
        : selectedConsumeResults.removeAt(0);
    if (status == SelectedScanConsumeStatus.consumed) {
      selectedConsumed = true;
    }
    onSelectedConsume?.call(revision, status);
    return status;
  }

  @override
  Future<void> cancel(UnifiedScanSession session) async {
    cancels.add(session.id);
    log.add('unified-cancel');
    if (revokeOnCancel) privacyController.add(session.id);
  }

  @override
  Future<void> acknowledgeCancelledHidden(UnifiedScanSession session) async {
    cancelledHidden.add(session.id);
    passiveOwner = false;
    log.add('unified-cancel-hidden-ack');
  }

  void cleanupSelected(String handle) {
    expect(handle, selection!.selectedHandle);
    passiveOwner = false;
  }

  void emitSelectedHint([int? revision]) {
    selectedHintsController.add(
      SelectedScanStateHint.fromPlatform({
        'version': 1,
        'id': session.id,
        'handle': selection!.selectedHandle,
        'revision': revision ?? selectedRevision,
      })!,
    );
  }

  Future<void> dispose() async {
    await eventsController.close();
    await selectedHintsController.close();
    await privacyController.close();
  }
}

Future<void> _flush([int count = 4]) async {
  for (var i = 0; i < count; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  setUpAll(loadCaptureFonts);
  final controllers = <UnifiedScanController>[];
  final services = <_Service>[];
  tearDown(() async {
    for (final controller in controllers.reversed) {
      if (controller.hasOwner) await controller.close();
      controller.dispose();
    }
    controllers.clear();
    await _flush();
    for (final service in services.reversed) {
      if (service.selectionReceipt case final receipt?
          when !receipt.isCompleted) {
        receipt.complete();
      }
      if (service.hiddenReply case final reply?
          when !reply.isCompleted && service.selection != null) {
        reply.complete(service.selection!);
      }
      await service.dispose();
    }
    services.clear();
  });

  ({
    _Service service,
    _Camera camera,
    UnifiedScanController controller,
    List<_Prepared> prepared,
    List<String> log,
  })
  rig({String requestState = 'scanning', Completer<void>? hiddenFrameGate}) {
    final service = _Service(requestState: requestState);
    final camera = _Camera();
    final prepared = <_Prepared>[];
    final log = service.log;
    final controller = UnifiedScanController(
      service,
      camera: camera,
      waitForHiddenFrame: () async {
        log.add('hidden-frame');
        await hiddenFrameGate?.future;
      },
      prepareSelection: (selection) {
        log.add('prepare');
        final value = _Prepared(
          selection.selectedHandle,
          log,
          service.cleanupSelected,
        );
        prepared.add(value);
        return value;
      },
    );
    services.add(service);
    controllers.add(controller);
    return (
      service: service,
      camera: camera,
      controller: controller,
      prepared: prepared,
      log: log,
    );
  }

  test(
    'native start refusal releases admission without a cleanup fault',
    () async {
      final value = rig();
      value.service.startFailure = const NativeFailure('vault_cancelled');
      await value.controller.start();
      expect(value.controller.settledOutcome, PrivateCloseOutcome.released);
      expect(value.controller.phase, UnifiedScanPhase.idle);
      expect(value.service.cancels, isEmpty);
      expect(value.service.cancelledHidden, isEmpty);
      value.service.startFailure = null;
      await value.controller.start();
      expect(value.controller.phase, UnifiedScanPhase.scanning);
    },
  );

  for (final failure in [
    const NativeFailure('storage'),
    const NativeFailure('vault_context_changed'),
    const NativeFailure('invalid_unified_scan_reply'),
    StateError('synthetic lost start receipt'),
  ]) {
    test(
      'unconfirmed start ${failure.runtimeType} stays failed closed',
      () async {
        final value = rig();
        value.service.startFailure = failure;
        await value.controller.start();
        expect(value.controller.settledOutcome, PrivateCloseOutcome.failed);
        expect(value.controller.phase, UnifiedScanPhase.blocked);
        expect(value.controller.canStart, isFalse);
      },
    );
  }

  test(
    'retry preserves address purpose until a new Home intent replaces it',
    () async {
      final value = rig();
      await value.controller.start(purpose: UnifiedScanPurpose.address);
      await value.controller.close();
      await value.controller.start();
      expect(value.service.purposes, [
        UnifiedScanPurpose.address,
        UnifiedScanPurpose.address,
      ]);
      await value.controller.close();
      await value.controller.start(purpose: UnifiedScanPurpose.any);
      expect(value.service.purposes.last, UnifiedScanPurpose.any);
      expect(value.prepared, isEmpty);
    },
  );

  test('permission denial and settings failure remain retryable', () async {
    final value = rig();
    value.camera.allowed = false;

    await value.controller.start();
    expect(
      value.controller.message?.code,
      ControllerMessageCode.cameraPermissionRequired,
    );
    expect(value.controller.canStart, isTrue);

    await value.controller.openApplicationSettings(
      () => Future<void>.error(const NativeFailure('settings_unavailable')),
    );
    expect(
      value.controller.message?.code,
      ControllerMessageCode.applicationSettingsOpenFailed,
    );
    value.camera.allowed = true;
    await value.controller.start();
    expect(value.camera.requests, 2);
    expect(value.controller.phase, UnifiedScanPhase.scanning);
  });

  for (final purpose in UnifiedScanPurpose.values) {
    testWidgets(
      '$purpose permission future shares the fullscreen denied form without starting capture',
      (tester) async {
        final value = rig();
        final permission = Completer<bool>();
        value.camera.permissionReply = permission;
        final starting = value.controller.start(purpose: purpose);
        var settings = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: UnifiedScanScreen(
              controller: value.controller,
              onExit: value.controller.close,
              onOpenApplicationSettings: () async {
                settings++;
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text(ScreenCopy.cameraAccessNeeded), findsOneWidget);
        expect(find.text(ScreenCopy.allowCameraAccess), findsOneWidget);
        expect(vaultControl(VaultSemanticIds.actionRetry), findsNothing);
        expect(vaultControl(VaultSemanticIds.actionOpenSettings), findsNothing);
        expect(value.camera.requests, 1);
        expect(value.service.starts, isEmpty);
        permission.complete(false);
        await starting;
        await tester.pumpAndSettle();
        expect(
          find.text(
            purpose == UnifiedScanPurpose.address
                ? ScreenCopy.checkReceiveAddress
                : ScreenCopy.scanRequest,
          ),
          findsOneWidget,
        );
        expect(find.text(ScreenCopy.allowCameraToScan), findsOneWidget);
        expect(find.text(ScreenCopy.cameraSettingsGuidance), findsOneWidget);
        expect(find.text(ScreenCopy.cameraAccessNeeded), findsNothing);
        await tester.tap(vaultControl(VaultSemanticIds.actionOpenSettings));
        await tester.pumpAndSettle();
        expect(settings, 1);
        expect(value.camera.requests, 1);
        expect(value.service.starts, isEmpty);
        await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
        await tester.pump();
        expect(value.controller.phase, UnifiedScanPhase.idle);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'permission denial retries once after the requested Settings return',
    (tester) async {
      final value = rig();
      value.camera.allowed = false;
      await value.controller.start();
      var settingsCalls = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: UnifiedScanScreen(
            controller: value.controller,
            onExit: () async {},
            onOpenApplicationSettings: () async => settingsCalls++,
          ),
        ),
      );

      expect(find.text('Open Settings'), findsOneWidget);
      expect(find.text(ScreenCopy.backToHomeAfterScan), findsNothing);
      expect(vaultControl(VaultSemanticIds.requestCancel), findsOneWidget);
      await tester.tap(find.text('Open Settings'));
      await tester.pump();
      expect(settingsCalls, 1);
      value.controller.onLifecycle(AppLifecycleState.resumed);
      await tester.pump();
      expect(value.camera.requests, 1);

      value.camera.allowed = true;
      value.controller.onLifecycle(AppLifecycleState.paused);
      value.controller.onLifecycle(AppLifecycleState.resumed);
      await tester.pump();
      await tester.pump();
      expect(value.camera.requests, 2);
      expect(value.controller.phase, UnifiedScanPhase.scanning);
      await value.controller.close();
      await tester.pump();
    },
  );

  for (final viewport in remainingScreenViewports) {
    testWidgets('address viewfinder keeps its purpose at ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final value = rig();
      await value.controller.start(purpose: UnifiedScanPurpose.address);
      final boundaryKey = GlobalKey();
      await tester.pumpWidget(
        MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(viewport.brightness),
          home: RepaintBoundary(
            key: boundaryKey,
            child: UnifiedScanScreen(
              controller: value.controller,
              cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
              onExit: value.controller.close,
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final close = vaultControl(VaultSemanticIds.requestCancel);
      final heading = find.text(ScreenCopy.scanReceiveAddressInVizor);
      final window = find.byKey(const ValueKey('scan-viewport-square'));
      expect(close.hitTestable(), findsOneWidget);
      expect(
        tester.getTopLeft(close).dy,
        greaterThan(tester.getBottomLeft(window).dy),
      );
      expect(
        tester.getCenter(heading).dy,
        closeTo(tester.getCenter(window).dy, .01),
      );
      expect(
        find.descendant(of: close, matching: find.text(ScreenCopy.cancel)),
        findsOneWidget,
      );
      final semantics = tester.ensureSemantics();
      try {
        await tester.pump();
        final spokenHeading = find.bySemanticsIdentifier(
          VaultSemanticIds.scanViewfinderHeading,
        );
        expect(spokenHeading, findsOneWidget);
        expect(
          tester.getSemantics(spokenHeading).label,
          ScreenCopy.scanReceiveAddressInVizor,
        );
      } finally {
        semantics.dispose();
      }
      expect(find.text(ScreenCopy.addressQrOnly), findsOneWidget);
      expect(value.controller.purpose, UnifiedScanPurpose.address);
      expect(tester.takeException(), isNull);
      if (const bool.hasEnvironment('VAULT_CAPTURE_DIRECTORY')) {
        await captureDesignSurface(
          tester,
          boundaryKey: boundaryKey,
          scenario: 'address-viewfinder',
          viewport: viewport,
          primaryControls: const [ScreenCopy.cancelScan],
        );
      }
      await tester.tap(close);
      await tester.pumpAndSettle();
      expect(value.controller.phase, UnifiedScanPhase.idle);
    });
  }

  for (final purpose in UnifiedScanPurpose.values) {
    for (final code in [
      ControllerMessageCode.cameraPermissionRequired,
      ControllerMessageCode.cameraAccessReturnAndRetry,
      ControllerMessageCode.cameraAccessRetry,
      ControllerMessageCode.applicationSettingsOpenFailed,
    ]) {
      final denied = code == ControllerMessageCode.cameraPermissionRequired;
      for (final viewport
          in denied
              ? remainingScreenViewports
              : remainingScreenViewports.take(1)) {
        testWidgets('$purpose camera card $code ${viewport.name}', (
          tester,
        ) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          final semantics = tester.ensureSemantics();
          final value = rig();
          if (denied) {
            value.camera.allowed = false;
            await value.controller.start(purpose: purpose);
          } else {
            await value.controller.start(purpose: purpose);
            await value.controller.close();
            value.controller.message = ControllerMessage(code);
          }
          final boundaryKey = GlobalKey();
          var closeCalls = 0;
          var settingsCalls = 0;
          await tester.pumpWidget(
            MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: RepaintBoundary(
                key: boundaryKey,
                child: UnifiedScanScreen(
                  controller: value.controller,
                  onExit: () async {
                    closeCalls++;
                  },
                  onOpenApplicationSettings: () async {
                    settingsCalls++;
                  },
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          final title = purpose == UnifiedScanPurpose.address
              ? ScreenCopy.checkReceiveAddress
              : ScreenCopy.scanRequest;
          expect(find.byType(SharedScanPresentation), findsOneWidget);
          expect(find.byType(SharedScanViewport), findsNothing);
          expect(
            find.text(denied ? ScreenCopy.allowCameraToScan : title),
            findsOneWidget,
          );
          expect(
            find.text(
              denied
                  ? ScreenCopy.cameraSettingsGuidance
                  : controllerMessageText(ControllerMessage(code)),
            ),
            findsOneWidget,
          );
          expect(vaultControl(VaultSemanticIds.actionClose), findsNothing);
          if (!denied) {
            expect(find.text(ScreenCopy.cameraAccessNeeded), findsOneWidget);
          }
          final settings = vaultControl(VaultSemanticIds.actionOpenSettings);
          expect(settings, denied ? findsOneWidget : findsNothing);
          expect(
            vaultControl(VaultSemanticIds.reviewSupportDetails),
            findsNothing,
          );
          final close = vaultControl(VaultSemanticIds.requestCancel);
          expect(close.hitTestable(), findsOneWidget);
          final button = find.descendant(
            of: close,
            matching: find.byType(IconButton),
          );
          expect(
            tester.getSemantics(button).getSemanticsData().label,
            ScreenCopy.close,
          );
          final retry = vaultControl(VaultSemanticIds.actionRetry);
          expect(retry, denied ? findsNothing : findsOneWidget);
          if (denied && const bool.hasEnvironment('VAULT_CAPTURE_DIRECTORY')) {
            await captureDesignSurface(
              tester,
              boundaryKey: boundaryKey,
              scenario: '${purpose.name}-camera-denied',
              viewport: viewport,
              primaryControls: ['Open Settings', ScreenCopy.close],
            );
            final scroll = tester.state<ScrollableState>(
              find.byType(Scrollable).first,
            );
            if (scroll.position.maxScrollExtent > 0) {
              scroll.position.jumpTo(scroll.position.maxScrollExtent);
              await tester.pumpAndSettle();
              await captureDesignSurface(
                tester,
                boundaryKey: boundaryKey,
                scenario: '${purpose.name}-camera-denied-bottom',
                viewport: viewport,
                primaryControls: ['Open Settings', ScreenCopy.close],
              );
            }
          }
          await tester.tap(close);
          expect(closeCalls, 1);
          final requests = value.camera.requests;
          if (denied) {
            await tester.ensureVisible(settings);
            await tester.tap(settings);
            expect(settingsCalls, 1);
            value.controller.onLifecycle(AppLifecycleState.paused);
            value.controller.onLifecycle(AppLifecycleState.resumed);
          } else {
            await tester.ensureVisible(retry);
            await tester.tap(retry);
          }
          await tester.pumpAndSettle();
          expect(value.camera.requests, requests + 1);
          await value.controller.close();
          await tester.pump();
          semantics.dispose();
        });
      }
    }
  }

  for (final detached in [false, true]) {
    test('Settings return retries once unless detached=$detached', () async {
      final value = rig();
      value.camera.allowed = false;
      await value.controller.start();
      var opens = 0;
      Future<void> open() async {
        opens++;
      }

      await value.controller.openApplicationSettings(open);
      await value.controller.openApplicationSettings(open);
      expect(opens, 1);
      value.controller.onLifecycle(AppLifecycleState.hidden);
      value.controller.onLifecycle(AppLifecycleState.paused);
      if (detached) value.controller.onLifecycle(AppLifecycleState.detached);
      value.camera.allowed = true;
      value.controller.onLifecycle(AppLifecycleState.resumed);
      await _flush();
      expect(value.camera.requests, detached ? 1 : 2);
      await value.controller.close();
    });
  }

  test('closing on Settings return cancels the queued camera retry', () async {
    final value = rig();
    value.camera.allowed = false;
    await value.controller.start();
    await value.controller.openApplicationSettings(() async {});
    value.camera.allowed = true;
    value.controller.onLifecycle(AppLifecycleState.paused);
    value.controller.onLifecycle(AppLifecycleState.resumed);
    await value.controller.close();
    await Future<void>.delayed(Duration.zero);
    expect(value.camera.requests, 1);
    expect(value.service.starts, isEmpty);
    expect(value.controller.phase, UnifiedScanPhase.idle);
  });

  test(
    'closing the Settings route fence prevents a later resume retry',
    () async {
      final value = rig();
      value.camera.allowed = false;
      await value.controller.start();
      await value.controller.openApplicationSettings(() async {});
      value.controller.onLifecycle(AppLifecycleState.paused);

      await value.controller.close();
      value.camera.allowed = true;
      value.controller.onLifecycle(AppLifecycleState.resumed);
      await _flush();

      expect(value.camera.requests, 1);
      expect(value.controller.phase, UnifiedScanPhase.idle);
    },
  );

  test(
    'requests permission once and commits only after exact receipt',
    () async {
      final value = rig();
      value.service.selectionReceipt = Completer<void>();
      await value.controller.start();
      expect(
        value.controller.phase,
        UnifiedScanPhase.scanning,
        reason: value.controller.message == null
            ? null
            : controllerMessageText(value.controller.message!),
      );
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();
      expect(value.camera.requests, 1);
      expect(value.prepared, hasLength(1));
      expect(value.prepared.single.commits, 0);
      expect(value.controller.phase, UnifiedScanPhase.adopting);
      expect(value.log, [
        'adopt',
        'prepare',
        'selected-read',
        'apply-scanning',
        'selection-ack',
      ]);
      value.service.selectionReceipt!.complete();
      await _flush();
      expect(value.prepared.single.commits, 1);
      expect(value.service.selectedReads, 3);
      expect(value.log, [
        'adopt',
        'prepare',
        'selected-read',
        'apply-scanning',
        'selection-ack',
        'commit',
        'selected-read',
        'apply-scanning',
        'selected-read',
        'apply-scanning',
      ]);
      expect(value.controller.hasOwner, isFalse);
    },
  );

  test('ready mailbox revision is consumed before selection ACK', () async {
    final value = rig(requestState: 'scanReady');
    await value.controller.start();
    value.service.eventsController.add(
      _event(value.service.session, 'candidate'),
    );
    await _flush();

    expect(value.service.consumedRevisions, [1]);
    expect(value.log, [
      'adopt',
      'prepare',
      'selected-read',
      'selected-consume',
      'apply-scanReady',
      'selection-ack',
      'commit',
      'selected-read',
      'apply-scanReady',
    ]);
    expect(value.controller.hasOwner, isFalse);
  });

  test(
    'changed ready consume rereads expiry without applying stale ready',
    () async {
      final value = rig(requestState: 'scanReady');
      value.service.selectedConsumeResults.addAll([
        SelectedScanConsumeStatus.changed,
        SelectedScanConsumeStatus.consumed,
      ]);
      value.service.onSelectedConsume = (revision, status) {
        if (revision == 1 && status == SelectedScanConsumeStatus.changed) {
          value.service
            ..selectedPhase = 'error'
            ..selectedCode = 'expired'
            ..selectedRevision = 2
            ..selectedConsumed = false;
        }
      };

      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush(8);

      expect(value.service.selectedReads, 2);
      expect(value.service.consumedRevisions, [1, 2]);
      expect(value.service.selectionAcks, isEmpty);
      expect(value.prepared, hasLength(1));
      expect(value.prepared.single.commits, 0);
      expect(value.prepared.single.terminalCode, 'expired');
      expect(value.prepared.single.cleanups, 1);
      expect(value.service.passiveOwner, isFalse);
      expect(value.controller.hasOwner, isFalse);
      expect(value.controller.terminalFailure?.supportCode, 'expired');
      expect(value.log, [
        'adopt',
        'prepare',
        'selected-read',
        'selected-consume',
        'selected-read',
        'selected-consume',
        'apply-error',
        'selected-cleanup',
      ]);

      await _flush(8);
      expect(value.service.selectedReads, 2);
      expect(value.prepared.single.cleanups, 1);
    },
  );

  test(
    'binding activation reads immediately past a hint before the timer',
    () async {
      final value = rig();
      value.service.selectionReceipt = Completer<void>();
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();
      expect(value.service.selectedReads, 1);

      value.service.selectedReadGate = Completer<void>();
      value.service.selectionReceipt!.complete();
      await _flush();
      expect(value.service.selectedReads, 2);
      expect(value.service.selectedReadsInFlight, 1);

      // The pending post-commit read already snapshotted revision 1. Its hint
      // arrives while no reconciliation binding exists yet and is ignored.
      value.service.selectedRevision = 2;
      value.service.emitSelectedHint();
      await _flush();
      expect(value.service.selectedReads, 2);

      value.service.selectedReadGate!.complete();
      await _flush(8);
      expect(value.service.selectedReads, 3);
      expect(value.log, [
        'adopt',
        'prepare',
        'selected-read',
        'apply-scanning',
        'selection-ack',
        'commit',
        'selected-read',
        'apply-scanning',
        'selected-read',
        'apply-scanning',
      ]);
    },
  );

  test('binding activation read stops once its request closes', () async {
    final value = rig();
    value.service.selectionReceipt = Completer<void>();
    await value.controller.start();
    value.service.eventsController.add(
      _event(value.service.session, 'candidate'),
    );
    await _flush();
    expect(value.service.selectedReads, 1);

    final postCommit = Completer<void>();
    value.service.selectedReadGate = postCommit;
    value.service.selectionReceipt!.complete();
    await _flush();
    expect(value.service.selectedReads, 2);
    expect(value.service.selectedReadsInFlight, 1);

    final immediate = Completer<void>();
    value.service
      ..selectedReadGate = immediate
      ..selectedRevision = 2;
    postCommit.complete();
    await _flush();
    expect(value.service.selectedReads, 3);
    expect(value.service.selectedReadsInFlight, 1);

    value.prepared.single.active = false;
    value.controller.selectedOperationSettled();
    value.service.emitSelectedHint(3);
    await _flush();
    expect(value.service.selectedReads, 3);

    immediate.complete();
    await _flush(8);
    expect(value.service.selectedReads, 3);
    expect(value.prepared.single.cleanups, 0);
    expect(value.controller.canStart, isTrue);
  });

  test(
    'binding activation read coalesces a hint once and fails once',
    () async {
      final value = rig();
      value.service.selectionReceipt = Completer<void>();
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();
      expect(value.service.selectedReads, 1);

      final postCommit = Completer<void>();
      value.service.selectedReadGate = postCommit;
      value.service.selectionReceipt!.complete();
      await _flush();
      expect(value.service.selectedReads, 2);
      expect(value.service.selectedReadsInFlight, 1);

      final immediate = Completer<void>();
      value.service
        ..selectedReadGate = immediate
        ..selectedRevision = 2
        ..selectedPhase = 'error'
        ..selectedCode = 'denied';
      postCommit.complete();
      await _flush();
      expect(value.service.selectedReads, 3);
      expect(value.service.selectedReadsInFlight, 1);

      value.service.emitSelectedHint(3);
      await _flush();
      expect(value.service.selectedReads, 3);
      immediate.complete();
      await _flush(8);
      expect(value.service.selectedReads, 3);
      expect(value.service.consumedRevisions, [2]);
      expect(value.prepared.single.terminalCode, 'denied');
      expect(value.prepared.single.cleanups, 1);
      expect(value.prepared.single.cleanupArguments.single?.code, 'denied');
    },
  );

  test('selected hints coalesce behind one mailbox read', () async {
    final value = rig();
    await value.controller.start();
    value.service.eventsController.add(
      _event(value.service.session, 'candidate'),
    );
    await _flush();
    expect(value.service.selectedReads, 3);

    value.service.selectedReadGate = Completer<void>();
    value.service.selectedRevision = 2;
    value.service.emitSelectedHint();
    value.service.emitSelectedHint();
    value.service.emitSelectedHint();
    await _flush();
    expect(value.service.selectedReads, 4);
    expect(value.service.selectedReadsInFlight, 1);
    expect(value.service.maxSelectedReadsInFlight, 1);

    value.service.selectedRevision = 3;
    value.service.emitSelectedHint();
    await _flush();
    expect(value.service.selectedReads, 4);
    value.service.selectedReadGate!.complete();
    await _flush(8);
    expect(value.service.selectedReads, 5);
    expect(value.service.maxSelectedReadsInFlight, 1);
  });

  test(
    'selected mailbox rereads on resume and cleans up on background',
    () async {
      final value = rig();
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();
      expect(value.service.selectedReads, 3);

      value.controller.onLifecycle(AppLifecycleState.inactive);
      await _flush();
      expect(value.service.selectedReads, 3);
      expect(value.prepared.single.cleanups, 0);

      value.service.selectedRevision = 2;
      value.controller.onLifecycle(AppLifecycleState.resumed);
      await _flush();
      expect(value.service.selectedReads, 4);
      expect(value.prepared.single.cleanups, 0);

      value.controller.onLifecycle(AppLifecycleState.paused);
      await _flush();
      expect(value.prepared.single.cleanups, 1);
      expect(value.prepared.single.cleanupArguments, [isNull]);
      expect(value.service.cancels, isEmpty);
    },
  );

  test(
    'selected read forwards only the exact typed failure to cleanup',
    () async {
      final value = rig();
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();
      final diagnostic = NativeSupportDiagnostic.fromNative({
        'version': 1,
        'phase': 'signing-admission',
        'reason': 'inactive',
        'nativeStatus': 5,
      });
      final failure = NativeFailure(
        'invalid_selected_scan_state',
        diagnostic: diagnostic,
      );
      value.service
        ..selectedReadFailure = failure
        ..selectedRevision = 2
        ..emitSelectedHint();
      await _flush(8);

      expect(value.prepared.single.cleanups, 1);
      expect(value.prepared.single.cleanupArguments, [same(failure)]);
    },
  );

  test('late selected read cannot clean up a settled successor', () async {
    final value = rig();
    await value.controller.start();
    value.service.eventsController.add(
      _event(value.service.session, 'candidate'),
    );
    await _flush();

    value.service.selectedReadGate = Completer<void>();
    value.service.selectedRevision = 2;
    value.service.emitSelectedHint();
    await _flush();
    expect(value.service.selectedReadsInFlight, 1);

    value.prepared.single.active = false;
    value.controller.selectedOperationSettled();
    value.service.selectedReadGate!.complete();
    await _flush(8);

    expect(value.prepared.single.cleanups, 0);
    expect(value.log.where((entry) => entry == 'apply-scanning'), hasLength(3));
    expect(value.controller.canStart, isTrue);
  });

  test(
    'settled request during post-commit read retires only the wrapper',
    () async {
      final value = rig();
      value.service.selectionReceipt = Completer<void>();
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();
      expect(value.service.selectedReads, 1);

      value.service.selectedReadGate = Completer<void>();
      value.service.selectionReceipt!.complete();
      await _flush();
      expect(value.service.selectedReads, 2);
      expect(value.service.selectedReadsInFlight, 1);

      value.prepared.single.active = false;
      value.service.selectedReadGate!.complete();
      await _flush(8);

      expect(value.prepared.single.cleanups, 0);
      expect(value.controller.hasOwner, isFalse);
      expect(value.controller.canStart, isTrue);
    },
  );

  test(
    'selected terminal preserves its first code and cleans up once',
    () async {
      final value = rig();
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();

      value.service
        ..selectedPhase = 'error'
        ..selectedCode = 'denied'
        ..selectedRevision = 2;
      value.service.emitSelectedHint();
      await _flush(8);
      expect(value.prepared.single.terminalCode, 'denied');
      expect(value.service.consumedRevisions, [2]);
      expect(value.prepared.single.cleanups, 1);

      final reads = value.service.selectedReads;
      value.service
        ..selectedPhase = 'revoked'
        ..selectedCode = 'cancelled'
        ..selectedRevision = 3;
      value.service.emitSelectedHint();
      await _flush();
      expect(value.service.selectedReads, reads);
      expect(value.prepared.single.terminalCode, 'denied');
      expect(value.prepared.single.cleanups, 1);
    },
  );

  for (final terminal in <({String name, String phase, String code})>[
    (name: 'denied', phase: 'error', code: 'denied'),
    (name: 'expired', phase: 'error', code: 'expired'),
    (name: 'revoked', phase: 'revoked', code: 'cancelled'),
  ]) {
    for (final consumeFailure in <({String name, NativeFailure failure})>[
      (
        name: 'native failure',
        failure: const NativeFailure('selected_consume_failed'),
      ),
      (
        name: 'malformed reply',
        failure: const NativeFailure('invalid_selected_scan_consume'),
      ),
    ]) {
      test(
        'current ${terminal.name} survives selected consume ${consumeFailure.name}',
        () async {
          final value = rig();
          await value.controller.start();
          value.service.eventsController.add(
            _event(value.service.session, 'candidate'),
          );
          await _flush();

          value.service
            ..selectedPhase = terminal.phase
            ..selectedCode = terminal.code
            ..selectedRevision = 2
            ..selectedConsumeFailure = consumeFailure.failure
            ..emitSelectedHint();
          await _flush(8);

          expect(value.prepared.single.terminalCode, terminal.code);
          expect(value.service.consumedRevisions, [2]);
          expect(value.prepared.single.cleanups, 1);
          expect(value.prepared.single.cleanupArguments, [
            consumeFailure.failure,
          ]);

          value.service.emitSelectedHint(3);
          await _flush();
          expect(value.prepared.single.cleanups, 1);
        },
      );
    }
  }

  test('selected consume failure keeps cleanup fault primary', () async {
    final value = rig();
    await value.controller.start();
    value.service.eventsController.add(
      _event(value.service.session, 'candidate'),
    );
    await _flush();
    value.prepared.single.cleanupFailure = StateError('cleanup failed');

    value.service
      ..selectedPhase = 'error'
      ..selectedCode = 'denied'
      ..selectedRevision = 2
      ..selectedConsumeFailure = const NativeFailure(
        'invalid_selected_scan_consume',
      )
      ..emitSelectedHint();
    await _flush(8);

    expect(value.prepared.single.terminalCode, 'denied');
    expect(value.prepared.single.cleanups, 1);
    expect(value.controller.canStart, isFalse);
    expect(value.controller.message, UnifiedScanController.cleanupMessage);
  });

  test('selected cleanup exception keeps private admission blocked', () async {
    final value = rig();
    await value.controller.start();
    value.service.eventsController.add(
      _event(value.service.session, 'candidate'),
    );
    await _flush();
    value.prepared.single.cleanupFailure = StateError('cleanup failed');

    value.service
      ..selectedPhase = 'error'
      ..selectedCode = 'denied'
      ..selectedRevision = 2;
    value.service.emitSelectedHint();
    await _flush(8);

    expect(value.prepared.single.cleanups, 1);
    expect(value.controller.canStart, isFalse);
    expect(value.controller.message, UnifiedScanController.cleanupMessage);
  });

  test(
    'unsupported feedback deduplicates and stale identity is ignored',
    () async {
      final value = rig();
      value.service.hiddenReply = Completer<UnifiedScanSelection>();
      var notifications = 0;
      value.controller.addListener(() => notifications++);
      await value.controller.start();
      final baseline = notifications;
      value.service.eventsController.add(
        _event(value.service.session, 'unsupported'),
      );
      expect(
        value.controller.message,
        UnifiedScanController.unsupportedMessage,
      );
      final once = notifications;
      value.service.eventsController.add(
        _event(value.service.session, 'unsupported'),
      );
      value.service.eventsController.add(
        _event(value.service.session, 'candidate', generation: 8),
      );
      expect(notifications, once);
      expect(once, baseline + 1);
      expect(value.prepared, isEmpty);

      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();
      expect(value.controller.phase, UnifiedScanPhase.candidate);
      expect(value.controller.message, isNull);

      value.service.hiddenReply!.complete(value.service.selection!);
      await _flush();
      expect(value.controller.phase, UnifiedScanPhase.idle);
      expect(value.controller.message, isNull);

      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'unsupported'),
      );
      expect(
        value.controller.message,
        UnifiedScanController.unsupportedMessage,
      );
      await value.controller.close();
      expect(value.controller.message, isNull);
    },
  );

  test(
    'payment-link guidance stays distinct without adopting an address',
    () async {
      final value = rig();
      await value.controller.start();

      value.service.eventsController.add(
        _event(
          value.service.session,
          'unsupported',
          guidanceCode: 'payment_link',
        ),
      );

      expect(value.controller.phase, UnifiedScanPhase.scanning);
      expect(
        value.controller.message,
        UnifiedScanController.paymentLinkMessage,
      );
      expect(
        controllerMessageText(value.controller.message!),
        "Payment links can't be checked here. Show the plain address QR in Vizor Wallet.",
      );
      expect(value.prepared, isEmpty);
      expect(value.service.selectionAcks, isEmpty);

      value.service.eventsController.add(
        _event(value.service.session, 'unsupported'),
      );
      expect(
        value.controller.message,
        UnifiedScanController.unsupportedMessage,
      );
      expect(value.controller.phase, UnifiedScanPhase.scanning);
      await value.controller.close();
    },
  );

  test(
    'inactive scanning keeps only the newest guidance before resume',
    () async {
      final value = rig();
      await value.controller.start();
      value.controller.onLifecycle(AppLifecycleState.inactive);
      value.service.eventsController.add(
        _event(value.service.session, 'unsupported'),
      );
      value.service.eventsController.add(
        _event(
          value.service.session,
          'unsupported',
          guidanceCode: 'address_malformed',
        ),
      );
      value.service.eventsController.add(
        _event(
          value.service.session,
          'unsupported',
          guidanceCode: 'address_too_long_wrong_network',
          detectedNetwork: 'mainnet',
        ),
      );

      expect(value.controller.message, isNull);
      value.controller.onLifecycle(AppLifecycleState.resumed);
      expect(
        controllerMessageText(value.controller.message!),
        'This address is for Mainnet and is too long to check. '
        'Use a shorter receiving address from Vizor Wallet on this vault’s network.',
      );
      await value.controller.close();
    },
  );

  test(
    'terminal error retains fixed message and support code after cleanup',
    () async {
      final value = rig();
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'error', errorCode: 'network_mismatch'),
      );
      await _flush();

      expect(value.controller.phase, UnifiedScanPhase.idle);
      expect(value.controller.settledOutcome, PrivateCloseOutcome.released);
      expect(
        value.controller.terminalFailure?.message,
        UnifiedScanController.networkMismatchMessage,
      );
      expect(value.controller.terminalFailure?.supportCode, 'network_mismatch');

      await value.controller.start();
      expect(value.controller.terminalFailure, isNull);
    },
  );

  test(
    'one-time refusal retains its dedicated guidance through cleanup',
    () async {
      final value = rig();
      await value.controller.start();
      value.service.eventsController.add(
        _event(
          value.service.session,
          'error',
          errorCode: 'one_time_address_verification_disabled',
        ),
      );
      await _flush();

      expect(value.controller.phase, UnifiedScanPhase.idle);
      expect(value.controller.settledOutcome, PrivateCloseOutcome.released);
      expect(
        value.controller.terminalFailure?.supportCode,
        'one_time_address_verification_disabled',
      );
      expect(
        value.controller.terminalFailure?.message,
        SharedRequestController.oneTimeAddressVerificationDisabledMessage,
      );
      expect(value.prepared, isEmpty);
      expect(value.service.selectionAcks, isEmpty);
      expect(value.service.cancels, hasLength(1));
      await value.controller.start();
      expect(value.controller.terminalFailure, isNull);
    },
  );

  test(
    'typed local refusals retain support codes and the appropriate next action',
    () async {
      for (final (code, expected) in [
        ('invalid_input', SharedRequestController.invalidInputMessage),
        (
          'external_sapling_recipient',
          SharedRequestController.externalSaplingRecipientMessage,
        ),
        ('orchard_inflow', SharedRequestController.orchardInflowMessage),
        ('sapling_new_funds', SharedRequestController.saplingNewFundsMessage),
        ('binding_mismatch', SharedRequestController.bindingMismatchMessage),
        ('mixed_purpose', SharedRequestController.mixedPurposeMessage),
        ('signing_failed', SharedRequestController.signingFailedMessage),
        ('network_mismatch', UnifiedScanController.networkMismatchMessage),
        ('resource_limit', SharedRequestController.resourceLimitMessage),
        (
          'unsupported_address',
          SharedRequestController.unsupportedAddressMessage,
        ),
        (
          'consensus_branch_expiry',
          SharedRequestController.consensusBranchExpiryMessage,
        ),
        (
          'expiry_out_of_range',
          SharedRequestController.expiryOutOfRangeMessage,
        ),
        (
          'one_time_address_verification_disabled',
          SharedRequestController.oneTimeAddressVerificationDisabledMessage,
        ),
        (
          'round_continuation_unavailable',
          const ControllerMessage(
            ControllerMessageCode.roundContinuationUnavailable,
          ),
        ),
        (
          'unsupported_request',
          const ControllerMessage(ControllerMessageCode.unsupportedRequest),
        ),
        (
          'unsupported_version',
          const ControllerMessage(
            ControllerMessageCode.unsupportedRequestVersion,
          ),
        ),
      ]) {
        final value = rig();
        await value.controller.start();
        value.service.eventsController.add(
          _event(value.service.session, 'error', errorCode: code),
        );
        await _flush();
        expect(value.controller.phase, UnifiedScanPhase.idle);
        expect(value.controller.terminalFailure?.supportCode, code);
        expect(value.controller.terminalFailure?.message, expected);
        expect(
          controllerMessageText(expected),
          code == 'unsupported_version'
              ? contains('Update Vizor Vault')
              : isNot(contains('Update')),
        );
        expect(value.prepared, isEmpty);
        expect(value.service.selectionAcks, isEmpty);
        expect(value.service.cancels, hasLength(1));
        await value.controller.start();
        expect(value.controller.phase, UnifiedScanPhase.scanning);
      }
    },
  );

  test('retired requests ask for a Wallet update for both purposes', () async {
    for (final purpose in UnifiedScanPurpose.values) {
      final value = rig();
      await value.controller.start(purpose: purpose);
      value.service.eventsController.add(
        _event(value.service.session, 'error', errorCode: 'retired_request'),
      );
      await _flush();
      expect(value.controller.phase, UnifiedScanPhase.idle);
      expect(value.controller.terminalFailure?.supportCode, 'retired_request');
      expect(
        value.controller.terminalFailure?.message,
        const ControllerMessage(ControllerMessageCode.retiredRequest),
      );
      expect(
        controllerMessageText(value.controller.terminalFailure!.message),
        ScreenCopy.retiredRequestRefusalDetail,
      );
      expect(value.prepared, isEmpty);
      expect(value.service.selectionAcks, isEmpty);
      expect(value.service.cancels, hasLength(1));
    }
  });

  test('only an unsupported request version advises a Vault update', () async {
    for (final refusal in [
      (
        code: 'unsupported_request',
        message: ControllerMessageCode.unsupportedRequest,
      ),
      (
        code: 'unsupported_version',
        message: ControllerMessageCode.unsupportedRequestVersion,
      ),
    ]) {
      final value = rig();
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'error', errorCode: refusal.code),
      );
      await _flush();

      expect(value.controller.phase, UnifiedScanPhase.idle);
      expect(value.controller.terminalFailure?.supportCode, refusal.code);
      expect(value.controller.terminalFailure?.message.code, refusal.message);
      expect(
        controllerMessageText(value.controller.terminalFailure!.message),
        refusal.code == 'unsupported_version'
            ? contains('Update Vizor Vault')
            : isNot(contains('Update')),
      );
    }
  });

  for (final directFailureFirst in [true, false]) {
    test(
      'privacy revoke then ${directFailureFirst ? 'direct failure' : 'raw event'} retains resource limit through one cleanup',
      () async {
        final hiddenFrameGate = Completer<void>();
        final value = rig(hiddenFrameGate: hiddenFrameGate);
        value.service.hiddenReply = Completer<UnifiedScanSelection>();
        await value.controller.start();
        value.service.eventsController.add(
          _event(value.service.session, 'candidate'),
        );
        await _flush();

        value.service.privacyController.add(value.service.session.id);
        await _flush();
        expect(value.log, contains('hidden-frame'));

        if (directFailureFirst) {
          value.service.hiddenReply!.completeError(
            const NativeFailure('resource_limit'),
          );
          await _flush();
          expect(
            value.controller.terminalFailure?.supportCode,
            'resource_limit',
          );
          value.service.eventsController.add(
            _event(value.service.session, 'error', errorCode: 'resource_limit'),
          );
        } else {
          value.service.eventsController.add(
            _event(value.service.session, 'error', errorCode: 'resource_limit'),
          );
          await _flush();
          expect(
            value.controller.terminalFailure?.supportCode,
            'resource_limit',
          );
          value.service.hiddenReply!.completeError(
            const NativeFailure('resource_limit'),
          );
        }
        await _flush();
        expect(value.controller.terminalFailure?.supportCode, 'resource_limit');

        hiddenFrameGate.complete();
        await _flush();

        expect(value.controller.phase, UnifiedScanPhase.idle);
        expect(value.controller.settledOutcome, PrivateCloseOutcome.released);
        expect(
          value.controller.terminalFailure?.message,
          SharedRequestController.resourceLimitMessage,
        );
        expect(value.controller.terminalFailure?.supportCode, 'resource_limit');
        expect(value.prepared, isEmpty);
        expect(value.service.cancels, hasLength(1));
        expect(value.service.cancelledHidden, hasLength(1));
        expect(value.service.passiveOwner, isFalse);
        expect(
          value.log.where(
            (entry) =>
                entry == 'unified-cancel' ||
                entry == 'hidden-frame' ||
                entry == 'unified-cancel-hidden-ack',
          ),
          ['unified-cancel', 'hidden-frame', 'unified-cancel-hidden-ack'],
        );
      },
    );
  }

  for (final lifecycleClose in [false, true]) {
    test(
      '${lifecycleClose ? 'lifecycle' : 'explicit'} cleanup ignores cancel privacy and late cancelled failures',
      () async {
        final hiddenFrameGate = Completer<void>();
        final value = rig(hiddenFrameGate: hiddenFrameGate);
        value.service
          ..hiddenReply = Completer<UnifiedScanSelection>()
          ..revokeOnCancel = true;
        await value.controller.start();
        value.service.eventsController.add(
          _event(value.service.session, 'candidate'),
        );
        await _flush();

        Future<void>? closing;
        if (lifecycleClose) {
          value.controller.onLifecycle(AppLifecycleState.inactive);
          value.controller.onLifecycle(AppLifecycleState.paused);
        } else {
          closing = value.controller.close();
        }
        await _flush();
        expect(value.log, contains('hidden-frame'));

        value.service.hiddenReply!.completeError(
          const NativeFailure('cancelled'),
        );
        value.service.eventsController.add(
          _event(value.service.session, 'error', errorCode: 'cancelled'),
        );
        await _flush();
        expect(value.controller.terminalFailure, isNull);

        hiddenFrameGate.complete();
        await closing;
        await _flush();

        expect(value.controller.phase, UnifiedScanPhase.idle);
        expect(value.controller.terminalFailure, isNull);
        expect(value.service.cancels, [value.service.session.id]);
        expect(value.service.cancelledHidden, [value.service.session.id]);
        expect(
          value.log.where(
            (entry) =>
                entry == 'unified-cancel' ||
                entry == 'hidden-frame' ||
                entry == 'unified-cancel-hidden-ack',
          ),
          ['unified-cancel', 'hidden-frame', 'unified-cancel-hidden-ack'],
        );
      },
    );
  }

  test('privacy cleanup stays notice-free through lifecycle and late cancelled failures', () async {
    final hiddenFrameGate = Completer<void>();
    final value = rig(hiddenFrameGate: hiddenFrameGate);
    value.service.hiddenReply = Completer<UnifiedScanSelection>();
    await value.controller.start();
    value.service.eventsController.add(
      _event(value.service.session, 'candidate'),
    );
    await _flush();

    value.service.privacyController.add(value.service.session.id);
    await _flush();
    expect(value.log, contains('hidden-frame'));
    value.controller.onLifecycle(AppLifecycleState.inactive);
    value.controller.onLifecycle(AppLifecycleState.paused);

    value.service.hiddenReply!.completeError(const NativeFailure('cancelled'));
    value.service.eventsController.add(
      _event(value.service.session, 'error', errorCode: 'cancelled'),
    );
    await _flush();
    expect(value.controller.terminalFailure, isNull);

    hiddenFrameGate.complete();
    await _flush();

    expect(value.controller.phase, UnifiedScanPhase.idle);
    expect(value.controller.terminalFailure, isNull);
    expect(value.service.cancels, [value.service.session.id]);
    expect(value.service.cancelledHidden, [value.service.session.id]);
  });

  test('unknown failure text is normalized instead of exposed', () async {
    final value = rig();
    value.service.hiddenFailure = const NativeFailure(
      'raw-native-secret-or-vendor-code',
    );
    await value.controller.start();
    value.service.eventsController.add(
      _event(value.service.session, 'candidate'),
    );
    await _flush();

    expect(value.controller.settledOutcome, PrivateCloseOutcome.released);
    expect(
      value.controller.terminalFailure?.message,
      UnifiedScanController.failureMessage,
    );
    expect(
      value.controller.terminalFailure?.supportCode,
      'unified_scan_unavailable',
    );
  });

  test('camera failures retain the producer finite code set', () async {
    for (final testCase
        in <({String source, String support, ControllerMessage message})>[
          (
            source: 'camera_inactive',
            support: 'camera_inactive',
            message: UnifiedScanController.invalidCameraResultMessage,
          ),
          for (final code in ['camera_timeout', 'camera_stale'])
            (
              source: code,
              support: code,
              message: UnifiedScanController.invalidCameraResultMessage,
            ),
          (
            source: 'camera_invalid_frame',
            support: 'camera_invalid_frame',
            message: UnifiedScanController.invalidCameraResultMessage,
          ),
          (
            source: 'camera_invalid_handle',
            support: 'camera_invalid_handle',
            message: UnifiedScanController.invalidCameraResultMessage,
          ),
          (
            source: 'camera_native',
            support: 'camera_native',
            message: UnifiedScanController.invalidCameraResultMessage,
          ),
          (
            source: 'camera_permission',
            support: 'camera_permission',
            message: UnifiedScanController.invalidCameraResultMessage,
          ),
          (
            source: 'camera_resource_limit',
            support: 'camera_resource_limit',
            message: UnifiedScanController.cameraResourceLimitMessage,
          ),
          (
            source: 'camera_unavailable',
            support: 'camera_unavailable',
            message: UnifiedScanController.invalidCameraResultMessage,
          ),
          (
            source: 'camera_start_failed',
            support: 'camera_unavailable',
            message: UnifiedScanController.cameraUnavailableMessage,
          ),
          (
            source: 'camera_result_invalid',
            support: 'invalid_camera_result',
            message: UnifiedScanController.cameraUnavailableMessage,
          ),
        ]) {
      final value = rig();
      await value.controller.start();
      value.controller.acceptCameraResult(
        value.service.session.id,
        value.service.session.handle,
        {'ok': false, 'error': testCase.source},
      );
      await _flush();
      expect(
        value.controller.terminalFailure?.supportCode,
        testCase.support,
        reason: testCase.source,
      );
      expect(
        value.controller.terminalFailure?.message,
        testCase.message,
        reason: testCase.source,
      );
      expect(value.controller.settledOutcome, PrivateCloseOutcome.released);
    }
  });

  test(
    'unknown camera values and payloads retain only protocol failure',
    () async {
      for (final result in <Map<String, dynamic>>[
        {'ok': false, 'error': 'vendor_camera_payload'},
        {
          'ok': false,
          'error': 'camera_unavailable',
          'payload': 'secret camera details',
        },
      ]) {
        final value = rig();
        await value.controller.start();
        value.controller.acceptCameraResult(
          value.service.session.id,
          value.service.session.handle,
          result,
        );
        await _flush();
        expect(
          value.controller.terminalFailure?.supportCode,
          'invalid_camera_result',
        );
        expect(
          value.controller.terminalFailure?.message,
          UnifiedScanController.invalidCameraResultMessage,
        );
        expect(
          value.controller.terminalFailure?.message,
          isNot(contains('secret camera details')),
        );
        expect(
          value.controller.terminalFailure?.supportCode,
          isNot(contains('vendor_camera_payload')),
        );
      }
    },
  );

  test(
    'explicit and lifecycle closes stay notice-free and ignore late error',
    () async {
      final explicit = rig();
      await explicit.controller.start();
      final oldSession = explicit.service.session;
      await explicit.controller.close();
      explicit.service.eventsController.add(
        _event(oldSession, 'error', errorCode: 'native'),
      );
      await _flush();
      expect(explicit.controller.terminalFailure, isNull);

      final privacy = rig();
      await privacy.controller.start();
      privacy.service.privacyController.add(privacy.service.session.id);
      await _flush();
      expect(privacy.controller.terminalFailure, isNull);

      final lifecycle = rig();
      await lifecycle.controller.start();
      lifecycle.controller.onLifecycle(AppLifecycleState.paused);
      await _flush();
      expect(lifecycle.controller.terminalFailure, isNull);
    },
  );

  for (final replyWhileInactive in [false, true]) {
    test('adoption reply '
        '${replyWhileInactive ? 'during inactivity' : 'after resume'} '
        'commits the current selection after resume', () async {
      final value = rig(requestState: 'scanReady');
      final reply = Completer<UnifiedScanSelection>();
      value.service.hiddenReply = reply;
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();
      expect(value.controller.phase, UnifiedScanPhase.candidate);
      expect(value.log, ['adopt']);
      expect(value.prepared, isEmpty);

      value.controller.onLifecycle(AppLifecycleState.inactive);
      expect(value.controller.covered, isTrue);
      expect(value.service.cancels, isEmpty);

      if (replyWhileInactive) {
        reply.complete(value.service.selection!);
        await _flush();
        // Inactive presentation cannot commit or acknowledge a selection.
        expect(value.prepared, isEmpty);
        expect(value.service.selectionAcks, isEmpty);
        expect(value.service.selectedReads, 0);
        expect(value.controller.hasOwner, isTrue);
        expect(value.controller.terminalFailure, isNull);
      }

      value.controller.onLifecycle(AppLifecycleState.resumed);
      if (!replyWhileInactive) reply.complete(value.service.selection!);
      await _flush(8);

      final commits = value.prepared.fold<int>(
        0,
        (total, prepared) => total + prepared.commits,
      );
      try {
        expect(value.controller.covered, isFalse);
        expect(value.controller.hasCleanupFault, isFalse);
        expect(value.controller.terminalFailure, isNull);
        expect(value.service.starts.length, 1);
        expect(
          commits,
          1,
          reason:
              'The same current adoption must settle after resume. '
              'phase=${value.controller.phase.name}, '
              'hasOwner=${value.controller.hasOwner}, '
              'canStart=${value.controller.canStart}, '
              'selectionAcks=${value.service.selectionAcks.length}, '
              'selectedReads=${value.service.selectedReads}',
        );
        expect(value.service.selectionAcks.length, 1);
        expect(value.service.consumedRevisions, [1]);
        expect(value.controller.phase, UnifiedScanPhase.idle);
        expect(value.controller.hasOwner, isFalse);
      } finally {
        if (value.controller.hasOwner) {
          // An explicit close must still release the exact pending owner.
          await value.controller.close();
          expect(value.controller.canStart, isTrue);
          expect(value.controller.settledOutcome, PrivateCloseOutcome.released);
          expect(value.service.passiveOwner, isFalse);
          expect(value.service.cancels.length, 1);
          expect(value.service.cancelledHidden.length, 1);
        }
      }
    });
  }

  for (final boundary in ['mailbox', 'selection ACK']) {
    test('$boundary reply during inactivity resumes adoption', () async {
      final value = rig(requestState: 'scanReady');
      final gate = Completer<void>();
      if (boundary == 'mailbox') {
        value.service.selectedReadGate = gate;
      } else {
        value.service.selectionReceipt = gate;
      }
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();
      expect(value.prepared.single.commits, 0);
      expect(value.service.selectedReads, 1);
      expect(value.service.selectionAcks.length, boundary == 'mailbox' ? 0 : 1);
      value.controller.onLifecycle(AppLifecycleState.inactive);
      gate.complete();
      await _flush();
      expect(value.prepared.single.commits, 0);
      expect(value.controller.hasOwner, isTrue);

      value.controller.onLifecycle(AppLifecycleState.resumed);
      await _flush(8);
      expect(value.prepared.single.commits, 1);
      expect(value.service.selectionAcks, hasLength(1));
      expect(value.service.selectedReads, 2);
      expect(value.service.consumedRevisions, [1]);
      expect(value.controller.hasOwner, isFalse);
      expect(value.controller.terminalFailure, isNull);
    });
  }

  for (final boundary in ['adoption', 'mailbox', 'selection ACK']) {
    for (final retirement in [
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.detached,
    ]) {
      test(
        '$retirement discards the inactive $boundary reply before a replacement scan',
        () async {
          final value = rig(requestState: 'scanReady');
          final reply = Completer<UnifiedScanSelection>();
          final gate = Completer<void>();
          if (boundary == 'adoption') {
            value.service.hiddenReply = reply;
          } else if (boundary == 'mailbox') {
            value.service.selectedReadGate = gate;
          } else {
            value.service.selectionReceipt = gate;
          }
          await value.controller.start();
          final previous = value.service.session;
          value.service.eventsController.add(_event(previous, 'candidate'));
          await _flush();
          value.controller.onLifecycle(AppLifecycleState.inactive);
          if (boundary == 'adoption') {
            reply.complete(value.service.selection!);
          } else {
            gate.complete();
          }
          await _flush();
          value.controller.onLifecycle(retirement);
          await _flush(8);
          expect(
            value.prepared.every((prepared) => prepared.commits == 0),
            isTrue,
          );
          expect(value.controller.hasOwner, isFalse);
          expect(value.service.passiveOwner, isFalse);
          expect(value.controller.settledOutcome, PrivateCloseOutcome.released);
          if (boundary == 'adoption') {
            expect(value.service.cancels, [previous.id]);
            expect(value.service.cancelledHidden, [previous.id]);
          } else {
            expect(value.prepared.single.cleanups, 1);
          }
          value.controller.onLifecycle(AppLifecycleState.resumed);
          await value.controller.start();
          expect(value.service.session.id, isNot(previous.id));
          // Even a late event from the retired scan cannot adopt the new owner.
          value.service.eventsController.add(_event(previous, 'candidate'));
          await _flush(8);
          expect(value.controller.phase, UnifiedScanPhase.scanning);
          expect(value.controller.operationId, value.service.session.id);
          expect(
            value.prepared.every((prepared) => prepared.commits == 0),
            isTrue,
          );
        },
      );
    }

    test(
      'retained inactive $boundary reply commits its exact owner on resume',
      () async {
        final value = rig(requestState: 'scanReady');
        final reply = Completer<UnifiedScanSelection>();
        final gate = Completer<void>();
        if (boundary == 'adoption') {
          value.service.hiddenReply = reply;
        } else if (boundary == 'mailbox') {
          value.service.selectedReadGate = gate;
        } else {
          value.service.selectionReceipt = gate;
        }
        await value.controller.start();
        value.service.eventsController.add(
          _event(value.service.session, 'candidate'),
        );
        await _flush();
        value.controller.onLifecycle(AppLifecycleState.inactive);
        if (boundary == 'adoption') {
          reply.complete(value.service.selection!);
        } else {
          gate.complete();
        }
        await _flush();

        expect(value.controller.terminalFailure, isNull);
        expect(value.controller.hasOwner, isTrue);

        value.controller.onLifecycle(AppLifecycleState.resumed);
        await _flush(8);
        expect(value.prepared.single.commits, 1);
        expect(value.controller.hasOwner, isFalse);
        expect(value.controller.terminalFailure, isNull);
        expect(value.service.selectionAcks, [_selected]);
      },
    );
  }

  testWidgets(
    'retained reply stays hidden across former display deadlines until resume',
    (tester) async {
      final value = rig();
      final reply = Completer<UnifiedScanSelection>();
      value.service.hiddenReply = reply;
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await tester.pump();
      value.controller.onLifecycle(AppLifecycleState.inactive);
      reply.complete(_selection(value.service.session));
      await tester.pump(const Duration(hours: 1));
      expect(value.prepared, isEmpty);
      expect(value.controller.hasOwner, isTrue);
      expect(value.controller.terminalFailure, isNull);
      expect(value.service.selectionAcks, isEmpty);
      value.controller.onLifecycle(AppLifecycleState.resumed);
      await tester.pump();
      expect(value.prepared.single.commits, 1);
      expect(value.service.selectionAcks, [_selected]);
      value.controller.onLifecycle(AppLifecycleState.paused);
      await tester.pump();
      expect(value.prepared.single.cleanups, 1);
    },
  );

  test('a second inactivity still retains the same adoption reply', () async {
    final value = rig(requestState: 'scanReady');
    final reply = Completer<UnifiedScanSelection>();
    value.service.hiddenReply = reply;
    await value.controller.start();
    value.service.eventsController.add(
      _event(value.service.session, 'candidate'),
    );
    await _flush();
    value.controller.onLifecycle(AppLifecycleState.inactive);
    reply.complete(value.service.selection!);
    await _flush();
    value.controller.onLifecycle(AppLifecycleState.resumed);
    // Become inactive again before the awakened continuation gets a turn.
    value.controller.onLifecycle(AppLifecycleState.inactive);
    await _flush();
    expect(value.prepared, isEmpty);
    expect(value.service.selectionAcks, isEmpty);
    value.controller.onLifecycle(AppLifecycleState.resumed);
    await _flush(8);
    expect(value.prepared.single.commits, 1);
    expect(value.service.log.where((entry) => entry == 'adopt'), hasLength(1));
    expect(value.service.selectionAcks, hasLength(1));
    expect(value.controller.hasOwner, isFalse);
  });

  test('candidate received while inactive is adopted after resume', () async {
    final value = rig();
    await value.controller.start();

    value.controller.onLifecycle(AppLifecycleState.inactive);
    value.service.eventsController.add(
      _event(value.service.session, 'candidate'),
    );
    await _flush();
    expect(value.prepared, isEmpty);
    expect(value.service.cancels, isEmpty);

    value.controller.onLifecycle(AppLifecycleState.resumed);
    await _flush();
    expect(value.prepared, hasLength(1));
    expect(value.prepared.single.commits, 1);
  });

  test(
    'malformed foreign or unscoped stream errors cannot close owner',
    () async {
      final value = rig();
      await value.controller.start();
      final malformedForeign = UnifiedScanEvent.fromPlatform({
        'version': 1,
        'id': '4' * 64,
        'handle': '5' * 64,
        'generation': 9,
        'phase': 'candidate',
        'result': {},
        'extra': true,
      });
      expect(malformedForeign, isA<UnifiedScanInvalid>());
      value.service.eventsController.add(malformedForeign!);
      value.service.eventsController.addError(const FormatException('foreign'));
      await _flush();
      expect(value.controller.phase, UnifiedScanPhase.scanning);
      expect(value.controller.hasOwner, isTrue);
      expect(value.service.cancels, isEmpty);
    },
  );

  test('background before preparation drains only the neutral owner', () async {
    final value = rig();
    value.service.hiddenReply = Completer<UnifiedScanSelection>();
    await value.controller.start();
    value.service.eventsController.add(
      _event(value.service.session, 'candidate'),
    );
    await _flush();
    expect(value.prepared, isEmpty);
    value.controller.onLifecycle(AppLifecycleState.paused);
    await _flush();
    expect(value.service.cancels, [value.service.session.id]);
    expect(value.service.cancelledHidden, [value.service.session.id]);
  });

  test(
    'ACK not reached uses one selected cleanup to retire the passive wrapper',
    () async {
      final value = rig();
      value.controller.addListener(() {
        if (value.controller.phase == UnifiedScanPhase.adopting) {
          value.controller.onLifecycle(AppLifecycleState.paused);
        }
      });
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();
      expect(value.prepared.single.cleanups, 1);
      expect(value.service.selectionAckProcessed, isFalse);
      expect(value.service.passiveOwner, isFalse);
      expect(value.service.selectionAcks, isEmpty);
      expect(value.service.cancels, isEmpty);
      value.controller.onLifecycle(AppLifecycleState.resumed);
      expect(value.controller.canStart, isTrue);
      await value.controller.start();
      expect(value.service.starts, hasLength(2));
    },
  );

  test(
    'ACK processed but reply lost uses idempotent selected cleanup only',
    () async {
      final value = rig();
      value.service.selectionReceipt = Completer<void>();
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();
      expect(value.service.selectionAcks, [_selected]);
      expect(value.service.selectionAckProcessed, isTrue);
      expect(value.service.passiveOwner, isTrue);
      await value.controller.close();
      expect(value.prepared.single.cleanups, 1);
      expect(value.service.passiveOwner, isFalse);
      expect(value.controller.canStart, isTrue);
      expect(value.service.cancels, isEmpty);
      expect(value.service.cancelledHidden, isEmpty);
      await value.controller.start();
      expect(value.service.starts, hasLength(2));
    },
  );

  test('selected cleanup failure keeps admission blocked', () async {
    final value = rig();
    value.service.selectionReceipt = Completer<void>();
    await value.controller.start();
    value.service.eventsController.add(
      _event(value.service.session, 'candidate'),
    );
    await _flush();
    value.prepared.single.outcome = PrivateCloseOutcome.failed;
    await value.controller.close();
    expect(value.prepared.single.cleanups, 1);
    expect(value.service.cancels, isEmpty);
    expect(value.service.passiveOwner, isTrue);
    expect(value.controller.hasCleanupFault, isTrue);
    expect(value.controller.canStart, isFalse);
  });

  test(
    'untimed session stays live beyond 120 seconds without a Dart timer',
    () async {
      final value = rig();
      await value.controller.start();

      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();
      expect(value.prepared.single.commits, 1);
      expect(value.controller.message, isNull);
    },
  );

  test(
    'selection receipt delay commits the exact prepared owner once',
    () async {
      final value = rig();
      value.service.selectionReceipt = Completer<void>();
      await value.controller.start();
      value.service.eventsController.add(
        _event(value.service.session, 'candidate'),
      );
      await _flush();

      value.service.selectionReceipt!.complete();
      await _flush();
    },
  );

  test('transient inactive covers and resumes without cleanup', () async {
    final value = rig();
    await value.controller.start();
    value.controller.onLifecycle(AppLifecycleState.inactive);
    expect(value.controller.covered, isTrue);
    expect(value.service.cancels, isEmpty);
    value.controller.onLifecycle(AppLifecycleState.resumed);
    expect(value.controller.covered, isFalse);
    expect(value.controller.phase, UnifiedScanPhase.scanning);
  });
}
