import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/private_operation.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/scanning/screens/unified_scan_screen.dart';
import 'package:vizor_vault/features/scanning/state/unified_scan_controller.dart';
import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/shared_spend_fixture_service.dart';
import 'support/unified_scan_fakes.dart';

final class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

Future<void> _flush() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

final class _Rig {
  _Rig() {
    native =
        RecordingSharedSpendService(canonicalRound: true)
          ..installChannel()
          ..onTerminate = (_) => terminal.future;
    controller = SharedRequestController(
      native,
      camera: _AllowedCamera(),
      waitForHiddenFrame: () async {},
    );
  }

  late final RecordingSharedSpendService native;
  late final SharedRequestController controller;

  /// Native terminal cleanup, held until the test settles it.
  final terminal = Completer<void>();

  Future<void> respond() async {
    await controller.start();
    native.emitScanReady(controller.operationId!);
    await _flush();
    expect(controller.phase, RequestPhase.reviewing);
    await controller.approve();
    expect(controller.phase, RequestPhase.responded);
    expect(controller.response, isNotNull);
  }

  Future<void> dispose() async {
    if (!terminal.isCompleted) terminal.complete();
    await _flush();
    controller.dispose();
    await native.dispose();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('native delay notice is not a cleanup result', () {
    final event = SharedSpendEvent.fromNative({
      'version': 1,
      'kind': 'sharedSpend',
      'id': 'ab' * 32,
      'phase': 'cleanupDelayed',
      'result': <String, Object?>{},
    });
    expect(event, isA<SharedSpendCleanupDelayed>());
    expect(event.id, 'ab' * 32);
    expect(
      () => SharedSpendEvent.fromNative({
        'version': 1,
        'kind': 'sharedSpend',
        'id': 'ab' * 32,
        'phase': 'cleanupDelayed',
        'result': {'code': 'storage'},
      }),
      throwsA(
        isA<NativeFailure>().having(
          (failure) => failure.code,
          'code',
          'invalid_shared_spend_event',
        ),
      ),
    );
  });

  for (final late in [true, false]) {
    test(
      'Done waits behind delayed cleanup and '
      '${late ? 'recovers when native settles' : 'stays blocked while it never settles'}',
      () async {
        final rig = _Rig();
        addTearDown(rig.dispose);
        await rig.respond();
        final controller = rig.controller;
        final id = controller.operationId!;

        PrivateCloseOutcome? outcome;
        unawaited(
          controller
              .finishResponsePresentation(completedNormally: true)
              .then((value) => outcome = value),
        );
        await _flush();
        expect(rig.native.terminated, [id]);
        expect(controller.phase, RequestPhase.closing);
        expect(controller.cleanupDelayed, isFalse);

        rig.native.emitCleanupDelayed(id);
        expect(controller.cleanupDelayed, isTrue);
        // Joining callers repeat the notice; it stays one state.
        rig.native.emitCleanupDelayed(id);
        expect(controller.cleanupDelayed, isTrue);
        expect(controller.response, isNull);
        expect(controller.canStart, isFalse);
        expect(controller.canRedisplayResponse, isFalse);
        expect(controller.hasCleanupFault, isFalse);
        expect(outcome, isNull);

        if (!late) {
          await _flush();
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(outcome, isNull, reason: 'Never report cleanup as complete');
          expect(controller.phase, RequestPhase.closing);
          expect(controller.cleanupDelayed, isTrue);
          expect(controller.canStart, isFalse);
          expect(controller.response, isNull);
          return;
        }

        rig.terminal.complete();
        await _flush();
        expect(outcome, PrivateCloseOutcome.released);
        expect(controller.phase, RequestPhase.idle);
        expect(controller.cleanupDelayed, isFalse);
        expect(controller.hasCleanupFault, isFalse);
        expect(controller.canStart, isTrue);
      },
    );
  }

  for (final late in [true, false]) {
    test(
      'Done waits behind a delayed hide and '
      '${late ? 'continues to the terminal close' : 'keeps blocking while it never settles'}',
      () async {
        final rig = _Rig();
        addTearDown(rig.dispose);
        final conceal = Completer<void>();
        addTearDown(() {
          if (!conceal.isCompleted) conceal.complete();
        });
        rig.native.onConceal = (_) => conceal.future;
        await rig.respond();
        final controller = rig.controller;
        final id = controller.operationId!;

        PrivateCloseOutcome? outcome;
        unawaited(
          controller
              .finishResponsePresentation(completedNormally: true)
              .then((value) => outcome = value),
        );
        await _flush();
        expect(controller.response, isNull);
        expect(controller.cleanupDelayed, isFalse);
        expect(rig.native.terminated, isEmpty);

        rig.native.emitCleanupDelayed(id);
        expect(controller.cleanupDelayed, isTrue);
        expect(controller.canStart, isFalse);
        expect(controller.canRedisplayResponse, isFalse);
        expect(controller.hasCleanupFault, isFalse);

        if (!late) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          expect(outcome, isNull);
          expect(controller.cleanupDelayed, isTrue);
          expect(controller.canStart, isFalse);
          expect(rig.native.terminated, isEmpty);
          return;
        }

        conceal.complete();
        await _flush();
        expect(rig.native.terminated, [id]);
        expect(controller.phase, RequestPhase.closing);
        expect(
          controller.cleanupDelayed,
          isFalse,
          reason: 'The terminal close is a new wait with its own notice',
        );
        rig.terminal.complete();
        await _flush();
        expect(outcome, PrivateCloseOutcome.released);
        expect(controller.canStart, isTrue);
      },
    );
  }

  test('a delay notice without a waiting close is ignored', () async {
    final rig = _Rig();
    addTearDown(rig.dispose);
    await rig.respond();
    final controller = rig.controller;
    final id = controller.operationId!;
    rig.native.emitCleanupDelayed(id);
    expect(controller.phase, RequestPhase.responded);
    expect(controller.response, isNotNull);

    unawaited(controller.finishResponsePresentation(completedNormally: true));
    await _flush();
    expect(controller.phase, RequestPhase.closing);
    expect(
      controller.cleanupDelayed,
      isFalse,
      reason: 'An earlier notice cannot mark a later close as delayed',
    );
  });

  for (final size in [null, const Size(320, 568)]) {
    testWidgets('the request screen explains a delayed close until it settles '
        '${size == null ? 'at the default size' : 'at 320 points'}', (
      tester,
    ) async {
      if (size != null) {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = size;
        addTearDown(tester.view.reset);
      }
      await _delayedCloseScreen(tester);
    });
  }

  testWidgets('the selected unified scan explains a delayed close', (
    tester,
  ) async {
    await _delayedCloseScreen(tester, selected: true);
  });
}

Future<void> _delayedCloseScreen(
  WidgetTester tester, {
  bool selected = false,
}) async {
  final rig = _Rig();
  final controller = rig.controller;
  // A request adopted from Home's unified scan keeps that scan's screen while
  // it closes; it reads the same controller state as the request screen.
  final unifiedService = RecordingUnifiedScanService();
  final unified = UnifiedScanController(
    unifiedService,
    camera: _AllowedCamera(),
    waitForHiddenFrame: () async {},
    prepareSelection: (_) => throw StateError('No selection in this test'),
  );
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home:
          selected
              ? UnifiedScanScreen(
                controller: unified,
                selectedController: controller,
                onExit: () async {},
                cameraBuilder: (_, _) => const SizedBox.shrink(),
              )
              : SharedRequestScreen(
                controller: controller,
                onExit: () async {},
                cameraBuilder: (_, _) => const SizedBox.shrink(),
              ),
    ),
  );
  SharedScanPresentation scan() => tester.widget<SharedScanPresentation>(
    find.byType(SharedScanPresentation),
  );
  // Hold the native scan cancellation that this close waits on.
  rig.native.onCancel = (_) => rig.terminal.future;
  await tester.runAsync(controller.start);
  await tester.pump();
  expect(controller.phase, RequestPhase.scanning);
  final id = controller.operationId!;

  unawaited(controller.close());
  await tester.runAsync(_flush);
  await tester.pump();
  expect(controller.phase, RequestPhase.closing);
  expect(find.text(ScreenCopy.closingTakingLonger), findsNothing);

  if (selected) {
    expect(scan().message, 'Point your camera at the request');
    expect(scan().viewfinderNotice, isFalse);
    expect(scan().cancelEnabled, isFalse);
  }

  rig.native.emitCleanupDelayed(id);
  await tester.pump();
  expect(find.text(ScreenCopy.closingTakingLonger), findsOneWidget);
  if (selected) {
    expect(scan().message, ScreenCopy.closingTakingLonger);
    expect(scan().viewfinderNotice, isTrue);
    expect(scan().verifying, isFalse);
    expect(scan().cancelEnabled, isFalse);
  }

  rig.terminal.complete();
  await tester.runAsync(_flush);
  await tester.pump();
  expect(controller.phase, RequestPhase.idle);
  expect(find.text(ScreenCopy.closingTakingLonger), findsNothing);

  await tester.pumpWidget(const SizedBox.shrink());
  unified.dispose();
  await tester.runAsync(unifiedService.dispose);
  await tester.runAsync(rig.dispose);
}
