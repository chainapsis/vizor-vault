import 'support/wallet_context_fixture.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/controller_copy.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';

Future<void> _flush() async {
  for (var i = 0; i < 8; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

Future<void> _sign(
  SharedRequestController controller,
  RecordingSharedSpendService service,
) async {
  await controller.start();
  service.emitScanReady(controller.operationId!);
  await _flush();
  expect(controller.phase, RequestPhase.reviewing);
  await controller.approve();
  expect(controller.phase, RequestPhase.responded);
}

final class _ApplicationSettingsRecorder implements ApplicationSettingsClient {
  _ApplicationSettingsRecorder({this.failure});

  final Object? failure;
  var calls = 0;

  @override
  Future<void> open() async {
    calls++;
    if (failure case final failure?) throw failure;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  for (final autoClose in [true, false]) {
    test(
      'in-flow concealment keeps the ${autoClose ? "timed" : "untimed"} round',
      () async {
        final service = RecordingSharedSpendService(
          canonicalRound: true,
          autoClose: autoClose,
        )..installChannel();
        var now = Duration.zero;
        final controller = SharedRequestController(
          service,
          waitForHiddenFrame: () async {},
          camera: RequestCamera(),
          now: () => now,
        );
        addTearDown(() async {
          await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        await _sign(controller, service);
        final id = controller.operationId!;
        final response = controller.response!;
        final source = controller.responseSource!;
        final reads = controller.protectedReadSerial;
        final hiding = controller.hideResponse(completedNormally: true);
        await controller.redisplayResponse();
        await hiding;
        expect(controller.phase, RequestPhase.idle);
        expect(controller.hasOwner, isTrue);
        expect(controller.canStart, isTrue);
        expect(controller.hasUnconfirmedResponse, isFalse);
        expect(controller.canRedisplayResponse, isFalse);
        expect(controller.response, isNull);
        expect(controller.responseSource, isNull);
        expect(source.isClosed, isTrue);
        expect(service.concealedResponses, [
          (id: id, displayId: response.displayId),
        ]);
        now = const Duration(seconds: 30);
        await controller.redisplayResponse();
        expect(service.redisplays, isEmpty);
        expect(service.starts, [id]);
        expect(service.approvals, [id]);
        expect(controller.protectedReadSerial, reads);
        expect(service.terminated, isEmpty);

        await controller.start();
        expect(controller.phase, RequestPhase.scanning);
        expect(controller.operationId, id);
        await controller.close();
        expect(controller.hasOwner, isTrue);
        expect(controller.hasUnconfirmedResponse, isFalse);
        expect(controller.canRedisplayResponse, isFalse);
        await controller.redisplayResponse();
        expect(service.redisplays, isEmpty);
        expect(service.starts, [id, id]);
        expect(service.approvals, [id]);
        expect(service.terminated, isEmpty);
      },
    );
  }

  test('pre-Done redisplay keeps the owner and deadline', () async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
    var now = Duration.zero;
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: RequestCamera(),
      now: () => now,
    );
    addTearDown(() async {
      await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    await _sign(controller, service);
    final frozen = controller.review;
    final id = controller.operationId;
    final reads = controller.protectedReadSerial;
    await controller.hideResponse();
    expect(controller.hasUnconfirmedResponse, isTrue);
    expect(controller.canRedisplayResponse, isTrue);
    now = const Duration(seconds: 30);
    await controller.redisplayResponse();
    expect(controller.operationId, id);
    expect(controller.review, same(frozen));
    expect(controller.remainingMs, 90000);
    expect(service.starts, [id]);
    expect(service.approvals, [id]);
    expect(service.redisplays, [id]);
    expect(controller.protectedReadSerial, reads);
    await controller.hideResponse();
    expect(
      controller.unconfirmedResponseMessageForCurrent,
      SharedRequestController.unconfirmedResponseMessage,
    );
    now = const Duration(seconds: 121);
    expect(controller.canRedisplayResponse, isFalse);
    await controller.redisplayResponse();
    expect(service.redisplays, [id]);
    expect(service.redisplayModes, [true]);
  });

  test(
    'round response keeps round mode through conceal and redisplay',
    () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: RequestCamera(),
      );
      addTearDown(() async {
        await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      await _sign(controller, service);
      expect(controller.response?.isSigningRound, isTrue);

      await controller.hideResponse();
      await controller.redisplayResponse();

      expect(service.redisplayModes, [true]);
      expect(controller.response?.isSigningRound, isTrue);
      final frame = await controller.responseSource!.load(0);
      expect(frame.isClosed, isFalse);
      frame.close();
    },
  );

  test('remaining-round exit fence expires with its exact authority', () async {
    late RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => {
        ...service.defaultRoundReview(id),
        'roundCount': 2,
        'final_round': false,
      },
    )..installChannel();
    var now = Duration.zero;
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: RequestCamera(),
      now: () => now,
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });

    await _sign(controller, service);
    final fence = controller.remainingRoundExitFence;
    expect(fence, isNotNull);
    expect(controller.acceptsRemainingRoundExitFence(fence!), isTrue);

    now = const Duration(seconds: 120);
    expect(controller.remainingRoundExitFence, isNull);
    expect(controller.acceptsRemainingRoundExitFence(fence), isFalse);
  });

  test('remaining-round exit fence follows successor scan review and authorization', () async {
    late RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      autoClose: false,
      roundReviewBuilder: (id) => {
        ...service.defaultRoundReview(id),
        'roundCount': 2,
        'final_round': false,
      },
    )..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: RequestCamera(),
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });

    await _sign(controller, service);
    final responseFence = controller.remainingRoundExitFence!;
    await controller.hideResponse(completedNormally: true);
    await controller.start();
    expect(controller.phase, RequestPhase.scanning);
    final scanFence = controller.remainingRoundExitFence!;
    expect(controller.acceptsRemainingRoundExitFence(responseFence), isFalse);
    expect(controller.acceptsRemainingRoundExitFence(scanFence), isTrue);

    service.emitScanReady(controller.operationId!);
    await _flush();
    expect(controller.phase, RequestPhase.reviewing);
    expect(controller.remainingRoundExitFence, isNotNull);

    final finish = Completer<SharedSpendResponse>();
    service.onFinish = (_, _) => finish.future;
    final approval = controller.approve();
    await _flush();
    expect(controller.phase, RequestPhase.authorizing);
    expect(controller.remainingRoundExitFence, isNotNull);

    await controller.close(terminal: true);
    await approval;
  });

  test(
    'background terminates a pending redisplay and a late reply cannot publish',
    () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: RequestCamera(),
      );
      addTearDown(() async {
        await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      await _sign(controller, service);
      final id = controller.operationId!;
      final reply = await PlatformSigningRoundClient(
        selectedContext: fixtureWalletContext,
      ).redisplayResponse(id, signingRound: true);
      await controller.hideResponse();
      final gate = Completer<SharedSpendResponse>();
      service.onRedisplay = (_, _) => gate.future;
      final pending = controller.redisplayResponse();
      expect(controller.phase, RequestPhase.verifying);
      controller.onLifecycle(AppLifecycleState.paused);
      await _flush();
      gate.complete(reply);
      await pending;
      expect(service.terminated, [id]);
      expect(controller.hasOwner, isFalse);
      expect(controller.response, isNull);
      expect(controller.phase, isNot(RequestPhase.responded));
      expect(controller.canRedisplayResponse, isFalse);
      expect(service.approvals, [id]);
    },
  );

  test('native expiry cannot restore a retained response', () async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
    final controller = SharedRequestController(
      service,
      waitForHiddenFrame: () async {},
      camera: RequestCamera(),
    );
    addTearDown(() async {
      await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    await _sign(controller, service);
    await controller.hideResponse();
    service.onRedisplay = (_, _) async => throw const NativeFailure('expired');
    await controller.redisplayResponse();
    expect(controller.response, isNull);
    expect(controller.canRedisplayResponse, isFalse);
    expect(controller.hasOwner, isFalse);
    expect(service.approvals, hasLength(1));
  });

  testWidgets(
    'Done returns Home without a notice and rejects a stale redisplay action',
    (tester) async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      final signer = VaultController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      );
      final app = AppController(
        signer,
        vaultService: vault,
        passphraseService: PassphraseFake(),
        sharedSpendService: service,
        requestCameraService: RequestCamera(),
      );
      addTearDown(() async {
        await app.requests.close(terminal: true);
        app.dispose();
        signer.dispose();
        await service.dispose();
      });
      await app.refreshInventory();
      await app.openRequestReview();
      service.emitScanReady(app.requests.operationId!);
      await tester.runAsync(_flush);
      await app.requests.approve();
      await app.requests.hideResponse();
      expect(app.stage, AppStage.requestReview);
      await app.redisplayRequestResponse();
      expect(app.stage, AppStage.requestReview);
      expect(app.requests.phase, RequestPhase.responded);
      expect(service.redisplays, hasLength(1));
      final staleRedisplay = app.redisplayRequestResponse;
      final reads = vault.inspections;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: app),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.text('Done'));
      await tester.pump();
      final surface = find.byKey(const ValueKey('scan-card-opacity'));
      expect(surface, findsOneWidget);
      final source = find.byKey(const ValueKey('response-qr-card'));
      expect(source, findsNothing);
      expect(find.text('Preparing QR…'), findsNothing);
      expect(app.requests.response, isNull);
      var opacity = 1.0;
      for (var frame = 0; frame < 10 && opacity == 1; frame++) {
        await tester.pump(const Duration(milliseconds: 16));
        opacity = tester.widget<FadeTransition>(surface).opacity.value;
      }
      expect(opacity, inExclusiveRange(0, 1));
      expect(service.terminated, hasLength(1));
      expect(find.text('Try again'), findsNothing);
      await tester.pumpAndSettle();
      expect(app.stage, AppStage.shell);

      expect(
        find.text('Response shown. Finish in your wallet app.'),
        findsNothing,
      );
      expect(find.text('Show response again'), findsNothing);
      expect(
        find.text(
          controllerMessageText(
            SharedRequestController.unconfirmedResponseMessage,
          ),
        ),
        findsNothing,
      );
      await staleRedisplay();
      await tester.pump();
      expect(app.stage, AppStage.shell);
      expect(app.requests.phase, RequestPhase.idle);
      expect(app.requests.hasOwner, isFalse);
      expect(app.requests.hasUnconfirmedResponse, isFalse);
      expect(app.requests.canStart, isTrue);
      expect(service.approvals, hasLength(1));
      expect(service.starts, hasLength(1));
      expect(service.redisplays, hasLength(1));
      expect(vault.inspections, greaterThan(reads));
      expect(service.terminated, hasLength(1));
      await tester.pumpWidget(const SizedBox.shrink());
      await app.openRequestReview();
      expect(app.stage, AppStage.requestReview);
      expect(app.requests.phase, RequestPhase.scanning);
      expect(service.starts, hasLength(2));
      expect(service.terminated, hasLength(1));
      await app.requests.close(terminal: true);
    },
  );
  testWidgets(
    'retained successor cancellation keeps the original expiry notification',
    (tester) async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      var now = Duration.zero;
      final controller = SharedRequestController(
        service,
        waitForHiddenFrame: () async {},
        camera: RequestCamera(),
        now: () => now,
      );
      addTearDown(() async {
        controller.dispose();
        await service.dispose();
      });
      await controller.start();
      service.emitScanReady(controller.operationId!);
      await tester.runAsync(_flush);
      await controller.approve();
      await controller.hideResponse(completedNormally: true);
      await controller.start();
      await controller.close();
      expect(controller.hasOwner, isTrue);
      expect(controller.canRedisplayResponse, isFalse);
      var notifications = 0;
      controller.addListener(() => notifications++);
      now = const Duration(seconds: 121);
      await tester.pump(const Duration(seconds: 121));
      expect(controller.canRedisplayResponse, isFalse);
      expect(notifications, greaterThan(0));
      await controller.close(terminal: true);
    },
  );
  testWidgets(
    'a verified non-final round scans the next request inside the same flow',
    (tester) async {
      late RecordingSharedSpendService service;
      service = RecordingSharedSpendService(
        canonicalRound: true,
        autoClose: false,
        roundReviewBuilder: (id) => {
          ...service.defaultRoundReview(id),
          'roundCount': 2,
          'final_round': false,
        },
      )..installChannel();
      final signer = VaultController(CustodyObservationNative());
      final app = AppController(
        signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        passphraseService: PassphraseFake(),
        sharedSpendService: service,
        requestCameraService: RequestCamera(),
        waitForHiddenFrame: () async {},
      );
      addTearDown(() async {
        await app.requests.close(terminal: true);
        app.dispose();
        signer.dispose();
        await service.dispose();
      });
      await app.refreshInventory();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: ProductShell(
            controller: app,
            cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
          ),
        ),
      );
      await app.openRequestReview();
      final id = app.requests.operationId!;
      service.emitScanReady(id);
      await tester.runAsync(_flush);
      await app.requests.approve();
      await tester.pump();

      expect(find.text('Scan next request').hitTestable(), findsOneWidget);
      expect(find.text('Done').hitTestable(), findsOneWidget);
      expect(vaultControl(VaultSemanticIds.actionClose), findsOneWidget);

      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      expect(find.text('Cancel remaining requests?'), findsOneWidget);
      final cancel = find.descendant(
        of: vaultControl(VaultSemanticIds.requestCancelRemaining),
        matching: find.byType(TextButton),
      );
      expect(
        tester.widget<TextButton>(cancel).style!.foregroundColor!.resolve({}),
        const Color(0xFFC48AD4),
      );

      await tester.tap(vaultControl(VaultSemanticIds.requestKeepSigning));
      await tester.pumpAndSettle();
      expect(app.stage, AppStage.requestReview);
      expect(app.requests.operationId, id);
      expect(app.requests.phase, RequestPhase.responded);
      expect(service.terminated, isEmpty);

      await tester.tap(vaultControl(VaultSemanticIds.actionScanNextRequest));
      await tester.pump();

      expect(app.stage, AppStage.requestReview);
      expect(app.requests.phase, RequestPhase.scanning);
      expect(app.requests.operationId, id);
      expect(service.starts, [id, id]);
      expect(service.terminated, isEmpty);

      // Continuation scanning uses the retained-round close control. The
      // scanner's decorative breathing continues behind the modal sheet.
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Cancel remaining requests?'), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.requestKeepSigning));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(app.requests.phase, RequestPhase.scanning);
      expect(app.requests.operationId, id);
      expect(service.terminated, isEmpty);

      final terminate = Completer<void>();
      service.onTerminate = (_) => terminate.future;
      await tester.binding.handlePopRoute();
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Cancel remaining requests?'), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.requestCancelRemaining));
      await tester.pump();
      expect(app.stage, AppStage.requestReview);
      expect(service.terminated, [id]);

      terminate.complete();
      await tester.pumpAndSettle();
      expect(app.stage, AppStage.shell);
      expect(app.requests.hasOwner, isFalse);
      expect(service.terminated, [id]);
    },
  );

  for (final recovery in const [
    (
      code: 'one_time_address_verification_disabled',
      action: 'Open Vault settings',
      opensVaultSettings: true,
      opensApplicationSettings: false,
    ),
    (
      code: 'camera_permission',
      action: 'Open Settings',
      opensVaultSettings: false,
      opensApplicationSettings: true,
    ),
    (
      code: 'network_mismatch',
      action: ScreenCopy.close,
      opensVaultSettings: false,
      opensApplicationSettings: false,
    ),
  ]) {
    testWidgets(
      '${recovery.action} waits for retained-owner cleanup before leaving',
      (tester) async {
        late RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          canonicalRound: true,
          autoClose: false,
          roundReviewBuilder: (id) => {
            ...service.defaultRoundReview(id),
            'roundCount': 2,
            'final_round': false,
          },
        )..installChannel();
        final applicationSettings = _ApplicationSettingsRecorder();
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          passphraseService: PassphraseFake(),
          sharedSpendService: service,
          requestCameraService: RequestCamera(),
          waitForHiddenFrame: () async {},
        );
        addTearDown(() async {
          if (app.requests.hasOwner) {
            await app.requests.close(terminal: true);
          }
          app.dispose();
          signer.dispose();
          await service.dispose();
        });
        await app.refreshInventory();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(
              controller: app,
              applicationSettingsService: applicationSettings,
              cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
            ),
          ),
        );
        await app.openRequestReview();
        final id = app.requests.operationId!;
        service.emitScanReady(id);
        await tester.runAsync(_flush);
        await app.requests.approve();
        await tester.pump();
        await tester.tap(vaultControl(VaultSemanticIds.actionScanNextRequest));
        await tester.pump();
        service.emitError(id, recovery.code);
        await tester.runAsync(_flush);
        await tester.pumpAndSettle();

        expect(find.text(recovery.action), findsOneWidget);
        expect(app.requests.hasOwner, isTrue);
        final approvals = service.approvals.length;
        final reads = app.requests.protectedReadSerial;
        if (recovery.code == 'network_mismatch') {
          expect(
            app.requests.message,
            SharedRequestController.requestNetworkMismatchMessage,
          );
          expect(vaultControl(VaultSemanticIds.settingsEntry), findsNothing);
          expect(
            vaultControl(VaultSemanticIds.actionOpenSettings),
            findsNothing,
          );
          expect(vaultControl(VaultSemanticIds.actionRetry), findsNothing);
          expect(find.text(ScreenCopy.detailsForSupport), findsOneWidget);
        }
        final terminate = Completer<void>();
        addTearDown(() {
          if (!terminate.isCompleted) terminate.complete();
        });
        service.onTerminate = (_) => terminate.future;
        await tester.tap(
          vaultControl(
            recovery.opensVaultSettings
                ? VaultSemanticIds.settingsEntry
                : recovery.opensApplicationSettings
                ? VaultSemanticIds.actionOpenSettings
                : VaultSemanticIds.actionCloseRequest,
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Cancel remaining requests?'), findsOneWidget);
        expect(service.terminated, isEmpty);
        expect(app.stage, AppStage.requestReview);
        expect(app.section, AppSection.home);
        expect(applicationSettings.calls, 0);
        await tester.tap(vaultControl(VaultSemanticIds.requestCancelRemaining));
        await tester.pump();

        expect(app.stage, AppStage.requestReview);
        expect(app.section, AppSection.home);
        expect(applicationSettings.calls, 0);
        expect(service.terminated, [id]);

        terminate.complete();
        await tester.pumpAndSettle();
        expect(app.stage, AppStage.shell);
        expect(
          app.section,
          recovery.opensVaultSettings ? AppSection.settings : AppSection.home,
        );
        expect(
          applicationSettings.calls,
          recovery.opensApplicationSettings ? 1 : 0,
        );
        expect(app.requests.hasOwner, isFalse);
        expect(service.approvals, hasLength(approvals));
        expect(app.requests.protectedReadSerial, reads);
      },
    );
  }

  testWidgets(
    'failed app-settings launch returns Home with bounded recovery copy',
    (tester) async {
      final service = RecordingSharedSpendService();
      service.onStart = (_) async =>
          throw const NativeFailure('camera_permission');
      service.installChannel();
      final applicationSettings = _ApplicationSettingsRecorder(
        failure: const NativeFailure('application_settings_unavailable'),
      );
      final signer = VaultController(CustodyObservationNative());
      final app = AppController(
        signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        passphraseService: PassphraseFake(),
        sharedSpendService: service,
        requestCameraService: RequestCamera(),
      );
      addTearDown(() async {
        app.dispose();
        signer.dispose();
        await service.dispose();
      });
      await app.refreshInventory();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(
            controller: app,
            applicationSettingsService: applicationSettings,
            cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
          ),
        ),
      );
      await app.openRequestReview();
      await tester.pumpAndSettle();
      await tester.tap(vaultControl(VaultSemanticIds.actionOpenSettings));
      await tester.pumpAndSettle();

      expect(applicationSettings.calls, 1);
      expect(app.stage, AppStage.shell);
      expect(app.section, AppSection.home);
      expect(
        find.text(
          AppCopy.message(AppController.applicationSettingsFailureMessage),
        ),
        findsOneWidget,
      );
      expect(
        find.textContaining('application_settings_unavailable'),
        findsNothing,
      );
      expect(find.textContaining('camera_permission'), findsNothing);
    },
  );

  testWidgets('first network refusal can scan again after owner cleanup', (
    tester,
  ) async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
    final signer = VaultController(CustodyObservationNative());
    final app = AppController(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      passphraseService: PassphraseFake(),
      sharedSpendService: service,
      requestCameraService: RequestCamera(),
      waitForHiddenFrame: () async {},
    );
    addTearDown(() async {
      if (app.requests.hasOwner) await app.requests.close(terminal: true);
      app.dispose();
      signer.dispose();
      await service.dispose();
    });
    await app.refreshInventory();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(
          controller: app,
          cameraBuilder: (_, _) => const ColoredBox(color: Colors.black),
        ),
      ),
    );
    await app.openRequestReview();
    final id = app.requests.operationId!;
    service.emitError(id, 'network_mismatch');
    await tester.runAsync(_flush);
    await tester.pumpAndSettle();
    expect(find.text(ScreenCopy.wrongNetwork), findsOneWidget);
    expect(app.requests.hasOwner, isFalse);
    expect(service.cancellations, [id]);
    expect(service.terminated, isEmpty);
    expect(find.text(ScreenCopy.detailsForSupport), findsNothing);
    expect(service.approvals, isEmpty);
    expect(app.requests.protectedReadSerial, 0);
    await tester.tap(find.text('Scan again'));
    await tester.runAsync(_flush);
    await tester.pump(const Duration(milliseconds: 250));
    expect(app.requests.phase, RequestPhase.scanning);
    expect(service.starts, hasLength(2));
    expect(service.approvals, isEmpty);
    expect(app.requests.protectedReadSerial, 0);
  });

  testWidgets('first request cancel exits without a remaining-round prompt', (
    tester,
  ) async {
    final service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
    final signer = VaultController(CustodyObservationNative());
    final app = AppController(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      passphraseService: PassphraseFake(),
      sharedSpendService: service,
      requestCameraService: RequestCamera(),
    );
    addTearDown(() async {
      app.dispose();
      signer.dispose();
      await service.dispose();
    });
    await app.refreshInventory();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: app),
      ),
    );
    await app.openRequestReview();
    await tester.pump();

    await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
    await tester.pumpAndSettle();

    expect(find.text('Cancel remaining requests?'), findsNothing);
    expect(app.stage, AppStage.shell);
    expect(service.terminated, hasLength(1));
  });

  testWidgets('background wins over an open remaining-round prompt', (
    tester,
  ) async {
    late RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      autoClose: false,
      roundReviewBuilder: (id) => {
        ...service.defaultRoundReview(id),
        'roundCount': 2,
        'final_round': false,
      },
    )..installChannel();
    final signer = VaultController(CustodyObservationNative());
    final app = AppController(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      passphraseService: PassphraseFake(),
      sharedSpendService: service,
      requestCameraService: RequestCamera(),
    );
    addTearDown(() async {
      app.dispose();
      signer.dispose();
      await service.dispose();
    });
    await app.refreshInventory();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: app),
      ),
    );
    await app.openRequestReview();
    final id = app.requests.operationId!;
    service.emitScanReady(id);
    await tester.runAsync(_flush);
    await app.requests.approve();
    await tester.pump();

    await tester.tap(vaultControl(VaultSemanticIds.actionClose));
    await tester.pumpAndSettle();
    expect(find.text('Cancel remaining requests?'), findsOneWidget);

    app.onLifecycle(AppLifecycleState.hidden);
    await tester.runAsync(_flush);
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 300));

    expect(find.text('Cancel remaining requests?'), findsNothing);
    expect(app.stage, AppStage.loading);
    expect(app.requests.hasOwner, isFalse);
    expect(service.terminated, [id]);
  });
  for (final viewport in captureViewports) {
    for (final completed in [true, false]) {
      testWidgets(
        'response Home ${completed ? "done" : "hidden"} ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
          tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
          addTearDown(tester.view.resetPadding);
          addTearDown(tester.view.resetViewPadding);
          final service = RecordingSharedSpendService(canonicalRound: true)
            ..installChannel();
          final signer = VaultController(CustodyObservationNative());
          final app = AppController(
            signer,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: 'android-strongbox',
            ),
            passphraseService: PassphraseFake(),
            sharedSpendService: service,
            requestCameraService: RequestCamera(),
          );
          addTearDown(() async {
            app.dispose();
            signer.dispose();
            await service.dispose();
          });
          await app.refreshInventory();
          await app.openRequestReview();
          service.emitScanReady(app.requests.operationId!);
          await tester.runAsync(_flush);
          await app.requests.approve();
          if (completed) {
            await app.hideRequestResponse();
          } else {
            final shownResponse = app.requests.response;
            expect(shownResponse, isNotNull);
            final terminatedBeforeBack = List.of(service.terminated);
            await app.goBack();
            expect(app.stage, AppStage.requestReview);
            expect(app.requests.phase, RequestPhase.responded);
            expect(app.requests.response, same(shownResponse));
            expect(app.requests.hasOwner, isTrue);
            expect(service.terminated, terminatedBeforeBack);
            await app.hideRequestResponse(completedNormally: false);
          }
          expect(app.stage, AppStage.shell);
          expect(app.requests.hasOwner, isFalse);
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(viewport.brightness),
                home: ProductShell(controller: app),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            find.text('Response shown. Finish in your wallet app.'),
            findsNothing,
          );
          expect(
            find.text(
              controllerMessageText(
                SharedRequestController.unconfirmedResponseMessage,
              ),
            ),
            completed ? findsNothing : findsOneWidget,
          );
          expect(find.text('Show response again'), findsNothing);
          final staleRedisplay = app.redisplayRequestResponse;
          await staleRedisplay();
          expect(app.stage, AppStage.shell);
          expect(service.redisplays, isEmpty);
          final scan = vaultControl(VaultSemanticIds.actionScanRequest);
          if (!completed) {
            expect(find.byType(BottomSheet), findsOneWidget);
            expect(scan.hitTestable(), findsNothing);
          }
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: completed ? 'request-home-done' : 'request-home-hidden',
            viewport: viewport,
            primaryControls: completed
                ? const ['Scan request']
                : const ['Close'],
            evidence: const {
              'publicSyntheticOnly': true,
              'safeAreaTop': 47,
              'safeAreaBottom': 34,
              'nativeResponseRetained': false,
              'receiptOrChainConfirmationClaimed': false,
            },
          );
          if (!completed) {
            await tester.tap(find.byTooltip('Close').last);
            await tester.pumpAndSettle();
            expect(app.requests.hasUnconfirmedResponse, isTrue);
            expect(app.pendingHomeAttention, isNull);
          }
          await tester.ensureVisible(scan);
          await tester.pump();
          expect(scan.hitTestable(), findsOneWidget);
          await app.requests.close(terminal: true);
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
}
