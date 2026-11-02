import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/camera_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/qr_lifetime.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/unified_scan_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/account_screen.dart';
import 'package:vault/ui/address_controller.dart';
import 'package:vault/ui/address_screen.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/app_copy.dart';
import 'package:vault/ui/copy/app_messages.dart';
import 'package:vault/ui/copy/controller_copy.dart';
import 'package:vault/ui/copy/controller_messages.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/request_controller.dart';
import 'package:vault/ui/settings_toggle.dart';
import 'package:vault/ui/shared_request_controller.dart';
import 'package:vault/ui/shared_request_screen.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'account_service_test.dart' show fixture;
import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/unified_scan_fakes.dart';

const _draftStatus = 'DRAFT - user approval pending';
const _nativeChannel = MethodChannel('com.chainapsis.seal/native');
const _exposureAction = 'Recovery words may be exposed';

typedef _Scenario = ({String id, String caption, List<String> controls});

const _scenarios = <_Scenario>[
  (
    id: 'v1-setup-interrupted',
    caption: 'DRAFT V1 setup interruption at its actual setup origin.',
    controls: ['Create wallet'],
  ),
  (
    id: 'v1-phrase-interrupted',
    caption: 'DRAFT V1 phrase-view interruption on the phrase route.',
    controls: ['Close recovery word viewing'],
  ),
  (
    id: 'v7-recording-mirroring',
    caption: 'DRAFT V7 recording or mirroring interruption.',
    controls: ['Close recovery word viewing'],
  ),
  (
    id: 'v8-screenshot-create',
    caption: 'DRAFT V8 create screenshot; unfinished words are discarded.',
    controls: ['Create wallet'],
  ),
  (
    id: 'v8-screenshot-restore',
    caption: 'DRAFT V8 restore screenshot with exposure guidance.',
    controls: ['Recovery words may be exposed'],
  ),
  (
    id: 'v8-screenshot-phrase-home',
    caption: 'DRAFT V8 phrase screenshot guidance after returning Home.',
    controls: ['Recovery words may be exposed', 'Dismiss'],
  ),
  (
    id: 'v6-account-qr-presentation-failed',
    caption: 'DRAFT V6 account QR presentation failure on Home.',
    controls: ['Dismiss'],
  ),
  (
    id: 'v11-remaining-requests-cancelled',
    caption: 'DRAFT V11 remaining requests cancelled on background.',
    controls: ['Dismiss'],
  ),
  (
    id: 'v12-authentication-failed',
    caption: 'DRAFT V12 authentication failed above the retained review.',
    controls: ['Slide to send'],
  ),
  (
    id: 'v12-authentication-locked',
    caption: 'DRAFT V12 authentication locked above the retained review.',
    controls: ['Slide to send'],
  ),
  (
    id: 'v12-authentication-timeout',
    caption: 'DRAFT V12 authentication timeout above the retained review.',
    controls: ['Slide to send'],
  ),
  (
    id: 'v12-authentication-unavailable',
    caption: 'DRAFT V12 authentication unavailable above the retained review.',
    controls: ['Slide to send'],
  ),
  (
    id: 'v10-camera-permission-denied',
    caption: 'DRAFT V10 unified camera permission denied.',
    controls: ['Open settings', 'Try again', 'Close'],
  ),
  (
    id: 'v10-app-settings-launch-failed',
    caption: 'DRAFT V10 app Settings launch failure.',
    controls: ['Try again', 'Close'],
  ),
  (
    id: 'address-authentication-denied',
    caption: 'DRAFT address-check authentication denial.',
    controls: ['Close'],
  ),
  (
    id: 'signed-response-expired-actions',
    caption: 'DRAFT signed-response expiry and its available action.',
    controls: ['Close request'],
  ),
  (
    id: 'qr-auto-close-unknown',
    caption: 'DRAFT unknown QR auto-close state with a disabled toggle.',
    controls: ['Check again'],
  ),
];

final class _DeniedCamera implements CameraService {
  @override
  Future<bool> requestPermission() async => false;
}

final class _UnavailableQrAutoClose implements QrAutoCloseService {
  @override
  Future<QrAutoClosePreference> read() async =>
      throw const NativeFailure('qr_preference_unavailable');
  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) async => throw const NativeFailure('qr_preference_unavailable');
  @override
  Future<void> cancel(String id) async {}
}

final class _Presentation implements QrPresentationService {
  _Presentation({this.failure});
  final Object? failure;
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {
    if (failure case final value?) throw value;
  }

  @override
  Future<void> end(String id) async {}
}

Future<void> _pump(WidgetTester tester, [int count = 8]) async {
  for (var index = 0; index < count; index++) {
    await tester.pump();
  }
}

Widget _frame(CaptureViewport viewport, GlobalKey boundary, Widget child) =>
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(viewport.brightness),
        home: child,
      ),
    );

ScrollableState? _longestScroll() {
  ScrollableState? selected;
  var maximum = 0.0;
  for (final element in find.byType(Scrollable).evaluate()) {
    final state = (element as StatefulElement).state as ScrollableState;
    if (state.position.hasContentDimensions &&
        state.position.axis == Axis.vertical &&
        state.position.maxScrollExtent > maximum) {
      selected = state;
      maximum = state.position.maxScrollExtent;
    }
  }
  return selected;
}

Future<void> _captureFullRange(
  WidgetTester tester, {
  required GlobalKey boundary,
  required _Scenario scenario,
  required CaptureViewport viewport,
  required String renderPath,
}) async {
  final scroll = _longestScroll();
  final maximum = scroll?.position.maxScrollExtent ?? 0;
  final span = scroll?.position.viewportDimension ?? viewport.size.height;
  final count = maximum <= .5 ? 1 : (maximum / (span * .72)).ceil() + 1;
  expect(
    count,
    lessThanOrEqualTo(12),
    reason: 'Capture scroll set must stay finite and non-repeating.',
  );
  final offsets = [
    for (var i = 0; i < count; i++)
      count == 1 ? 0.0 : maximum * i / (count - 1),
  ];
  for (var i = 0; i < offsets.length; i++) {
    scroll?.position.jumpTo(offsets[i]);
    await tester.pump();
    final suffix = count == 1
        ? ''
        : '-part-${(i + 1).toString().padLeft(2, '0')}';
    await captureDesignSurface(
      tester,
      boundaryKey: boundary,
      scenario: '${scenario.id}$suffix',
      viewport: viewport,
      primaryControls: scenario.controls,
      devicePixelRatio: 3,
      evidence: {
        'logicalScene': scenario.id,
        'caption': scenario.caption,
        'copyStatus': _draftStatus,
        'renderPath': renderPath,
        'fixturePolicy':
            'public synthetic fixtures and production controller events only',
        'nativeAuthenticationExecuted': false,
        'nativeRecoveryWordsDisplayed': false,
        'cameraAcquisitionExecuted': false,
        'productionStorageWritten': false,
        'networkAccessExecuted': false,
        'catalogMutation': false,
        'baselineMutation': false,
        'scroll': {
          'offset': offsets[i],
          'maximum': maximum,
          'segment': i + 1,
          'segments': count,
          'fullRangeCovered': true,
        },
      },
    );
  }
}

Future<AppController> _lockedApp(
  VaultController signer, {
  RecordingPhraseService? phrase,
  RecordingAccountService? account,
  RecordingSharedSpendService? requests,
  RecordingUnifiedScanService? unified,
  CameraService? unifiedCamera,
  QrAutoCloseService? qr,
}) async {
  final app = AppController(
    signer,
    vaultService: MemoryVaultService(
      state: VaultState.locked,
      profile: RecoveryProfile.androidStrongBox.wireId,
    ),
    passphraseService: PassphraseFake(),
    phraseService: phrase,
    accountService: account,
    sharedSpendService: requests,
    requestCameraService: RequestCamera(),
    unifiedScanService: unified,
    unifiedCameraService: unifiedCamera,
    qrAutoCloseService: qr,
    waitForHiddenFrame: Future<void>.value,
  );
  await app.refreshInventory();
  expect(app.stage, AppStage.shell);
  return app;
}

Future<void> _setupFailure(
  WidgetTester tester,
  CaptureViewport viewport,
  GlobalKey boundary,
  RecoveryMode mode,
  String code,
  AppMessage message,
) async {
  final signer = VaultController(CustodyObservationNative());
  final recovery = RecordingRecoveryService()
    ..onLaunch = () async => throw NativeFailure(code);
  final app = AppController(
    signer,
    vaultService: MemoryVaultService(),
    recoveryService: recovery,
    passphraseService: PassphraseFake(),
    waitForHiddenFrame: Future<void>.value,
  );
  addTearDown(() {
    app.dispose();
    signer.dispose();
  });
  await app.refreshInventory();
  if (mode == RecoveryMode.restore) {
    await app.beginRestore();
  } else {
    app.begin();
    app.inspectProtection();
    await app.runCapabilityProbe();
    await app.launchRecovery(mode);
  }
  expect(recovery.calls.single.$1, mode);
  expect(app.recoveryMessage, message);
  await tester.pumpWidget(
    _frame(viewport, boundary, ProductShell(controller: app)),
  );
  await _pump(tester);
}

Future<void> _phraseFailure(
  WidgetTester tester,
  CaptureViewport viewport,
  GlobalKey boundary,
  String code,
  AppMessage message, {
  bool home = false,
}) async {
  final signer = VaultController(CustodyObservationNative());
  final phrase = RecordingPhraseService()
    ..onLaunch = () async => throw NativeFailure(code);
  final app = await _lockedApp(signer, phrase: phrase);
  addTearDown(() {
    app.dispose();
    signer.dispose();
  });
  app.openPhraseView();
  app.acknowledgePhrase(true);
  await app.launchPhraseView();
  expect(app.phraseMessage, message);
  if (home) await app.closePhraseView();
  expect(app.stage, home ? AppStage.shell : AppStage.phraseView);
  await tester.pumpWidget(
    _frame(viewport, boundary, ProductShell(controller: app)),
  );
  await _pump(tester);
}

Future<SharedRequestController> _review(
  WidgetTester tester,
  RecordingSharedSpendService service, {
  Duration Function()? now,
}) async {
  service.installChannel();
  final controller = SharedRequestController(
    service,
    camera: RequestCamera(),
    now: now,
    waitForHiddenFrame: Future<void>.value,
  );
  await controller.start();
  service.emitScanReady(controller.operationId!);
  await _pump(tester);
  expect(controller.phase, RequestPhase.reviewing);
  expect(controller.review, isNotNull);
  return controller;
}

Future<void> _prepare(
  WidgetTester tester,
  _Scenario scene,
  CaptureViewport viewport,
  GlobalKey boundary,
) async {
  switch (scene.id) {
    case 'v1-setup-interrupted':
      await _setupFailure(
        tester,
        viewport,
        boundary,
        RecoveryMode.create,
        'vault_recovery_interrupted',
        AppMessage.recoveryInterrupted,
      );
      expect(
        find.text(AppCopy.message(AppMessage.recoveryInterrupted)),
        findsOneWidget,
      );
      expect(find.text(_exposureAction), findsNothing);
    case 'v1-phrase-interrupted':
      await _phraseFailure(
        tester,
        viewport,
        boundary,
        'vault_phrase_interrupted',
        AppMessage.phraseInterrupted,
      );
      expect(
        find.text(AppCopy.message(AppMessage.phraseInterrupted)),
        findsOneWidget,
      );
      expect(find.text(_exposureAction), findsNothing);
    case 'v7-recording-mirroring':
      await _phraseFailure(
        tester,
        viewport,
        boundary,
        'vault_screen_capture_active',
        AppMessage.recoveryScreenCaptureActive,
      );
      expect(
        find.text(AppCopy.message(AppMessage.recoveryScreenCaptureActive)),
        findsOneWidget,
      );
      expect(find.text(_exposureAction), findsNothing);
    case 'v8-screenshot-create':
      await _setupFailure(
        tester,
        viewport,
        boundary,
        RecoveryMode.create,
        'vault_recovery_screenshot_exposure',
        AppMessage.recoveryScreenshotDiscarded,
      );
      expect(
        find.text(
          "Setup stopped because a screenshot was taken. Nothing was saved, so those words won't be used. Delete the screenshot, then start setup again.",
        ),
        findsOneWidget,
      );
      expect(find.text(_exposureAction), findsNothing);
    case 'v8-screenshot-restore':
      await _setupFailure(
        tester,
        viewport,
        boundary,
        RecoveryMode.restore,
        'vault_recovery_screenshot_exposure',
        AppMessage.recoveryScreenshotExposure,
      );
      expect(
        find.text(AppCopy.message(AppMessage.recoveryScreenshotExposure)),
        findsOneWidget,
      );
      expect(find.text(_exposureAction), findsOneWidget);
    case 'v8-screenshot-phrase-home':
      await _phraseFailure(
        tester,
        viewport,
        boundary,
        'vault_recovery_screenshot_exposure',
        AppMessage.phraseScreenshotExposure,
        home: true,
      );
      expect(
        find.text(AppCopy.message(AppMessage.phraseScreenshotExposure)),
        findsOneWidget,
      );
      expect(find.text(_exposureAction), findsOneWidget);
      expect(find.byType(HomeScreen), findsOneWidget);
    case 'v6-account-qr-presentation-failed':
      final signer = VaultController(CustodyObservationNative());
      final account = RecordingAccountService()
        ..onReveal = () async => AccountDisplay.fromNative(
          fixture(),
          lifetime: const UntimedQrLifetime(),
        );
      final app = await _lockedApp(signer, account: account);
      addTearDown(() async {
        app.dispose();
        signer.dispose();
        await account.privacy.close();
      });
      app.openAccountReveal();
      app.acknowledgeAccount(true);
      await app.revealAccount();
      await tester.pumpWidget(
        _frame(
          viewport,
          boundary,
          ListenableBuilder(
            listenable: app,
            builder: (_, _) => app.stage == AppStage.accountReveal
                ? AccountScreen(
                    controller: app,
                    presentationService: _Presentation(
                      failure: const NativeFailure(
                        'qr_presentation_unconfirmed',
                      ),
                    ),
                  )
                : ProductShell(controller: app),
          ),
        ),
      );
      await _pump(tester, 16);
      expect(app.stage, AppStage.shell);
      expect(app.recoveryMessage, AppMessage.accountQrPresentationFailed);
      expect(
        find.text(AppCopy.message(AppMessage.accountQrPresentationFailed)),
        findsOneWidget,
      );
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.text(_exposureAction), findsNothing);
    case 'v11-remaining-requests-cancelled':
      final signer = VaultController(CustodyObservationNative());
      late final RecordingSharedSpendService service;
      service = RecordingSharedSpendService(
        canonicalRound: true,
        roundReviewBuilder: (id) => {
          ...service.defaultRoundReview(id),
          'roundCount': 2,
          'final_round': false,
        },
      )..installChannel();
      final app = await _lockedApp(signer, requests: service);
      addTearDown(() async {
        app.dispose();
        signer.dispose();
        await service.dispose();
      });
      await app.openRequestReview();
      service.emitScanReady(app.requests.operationId!);
      await _pump(tester);
      await tester.pumpWidget(
        _frame(
          viewport,
          boundary,
          ListenableBuilder(
            listenable: app,
            builder: (_, _) => app.stage == AppStage.requestReview
                ? SharedRequestScreen(
                    controller: app.requests,
                    onExit: app.closeRequestReview,
                    onResponseDone: app.completeRequestResponse,
                    presentationService: _Presentation(),
                  )
                : ProductShell(controller: app),
          ),
        ),
      );
      await _pump(tester);
      await tester.runAsync(app.requests.approve);
      await _pump(tester);
      expect(app.requests.phase, RequestPhase.responded);
      expect(app.requests.remainingRoundExitFence, isNotNull);
      await tester.runAsync(() async {
        app.onLifecycle(AppLifecycleState.paused);
        await Future<void>.delayed(Duration.zero);
        app.onLifecycle(AppLifecycleState.resumed);
        await Future<void>.delayed(Duration.zero);
      });
      await _pump(tester);
      expect(app.stage, AppStage.shell);
      expect(app.recoveryMessage, AppMessage.remainingRequestsCancelled);
      await tester.pumpWidget(
        _frame(viewport, boundary, ProductShell(controller: app)),
      );
      await _pump(tester);
      expect(
        find.text(AppCopy.message(AppMessage.remainingRequestsCancelled)),
        findsOneWidget,
      );
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.text(_exposureAction), findsNothing);
    case 'v12-authentication-failed' ||
        'v12-authentication-locked' ||
        'v12-authentication-timeout' ||
        'v12-authentication-unavailable':
      final failure = switch (scene.id) {
        'v12-authentication-failed' => 'authentication_failed',
        'v12-authentication-locked' => 'authentication_locked',
        'v12-authentication-timeout' => 'authentication_timeout',
        _ => 'authentication_unavailable',
      };
      final expected = switch (failure) {
        'authentication_failed' =>
          SharedRequestController.authenticationFailedMessage,
        'authentication_locked' =>
          SharedRequestController.authenticationLockedMessage,
        'authentication_timeout' =>
          SharedRequestController.authenticationTimeoutMessage,
        _ => SharedRequestController.authenticationUnavailableMessage,
      };
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..onFinish = (id, binding) async => throw NativeFailure(failure);
      final controller = await _review(tester, service);
      addTearDown(() async {
        if (controller.hasOwner) {
          await tester.runAsync(() => controller.close(terminal: true));
        }
        controller.dispose();
        await service.dispose();
      });
      final retained = controller.review;
      await tester.runAsync(controller.approve);
      expect(controller.phase, RequestPhase.reviewing);
      expect(controller.message, expected);
      expect(controller.review, same(retained));
      expect(controller.canApprove, isTrue);
      await tester.pumpWidget(
        _frame(
          viewport,
          boundary,
          SharedRequestScreen(
            controller: controller,
            onExit: () => controller.close(terminal: true),
            presentationService: _Presentation(),
          ),
        ),
      );
      await _pump(tester);
      expect(find.text(controllerMessageText(expected)), findsOneWidget);
      expect(find.byKey(const ValueKey('shared-bound-review')), findsOneWidget);
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.reviewApprove),
        findsOneWidget,
      );
      expect(find.text(_exposureAction), findsNothing);
    case 'v10-camera-permission-denied' || 'v10-app-settings-launch-failed':
      final signer = VaultController(CustodyObservationNative());
      final unified = RecordingUnifiedScanService();
      final app = await _lockedApp(
        signer,
        unified: unified,
        unifiedCamera: _DeniedCamera(),
      );
      addTearDown(() async {
        app.dispose();
        signer.dispose();
        await unified.dispose();
      });
      await app.openUnifiedScan(purpose: UnifiedScanPurpose.any);
      expect(app.stage, AppStage.unifiedScan);
      expect(
        app.unified.message?.code,
        ControllerMessageCode.cameraPermissionRequired,
      );
      if (scene.id == 'v10-app-settings-launch-failed') {
        await app.unified.openApplicationSettings(
          () => Future<void>.error(const NativeFailure('settings_unavailable')),
        );
        expect(
          app.unified.message?.code,
          ControllerMessageCode.applicationSettingsOpenFailed,
        );
      }
      await tester.pumpWidget(
        _frame(viewport, boundary, ProductShell(controller: app)),
      );
      await _pump(tester);
      final code = scene.id == 'v10-camera-permission-denied'
          ? ControllerMessageCode.cameraPermissionRequired
          : ControllerMessageCode.applicationSettingsOpenFailed;
      expect(
        find.text(controllerMessageText(ControllerMessage(code))),
        findsOneWidget,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.actionOpenSettings),
        scene.id == 'v10-camera-permission-denied'
            ? findsOneWidget
            : findsNothing,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.actionRetry),
        findsOneWidget,
      );
      expect(find.text(_exposureAction), findsNothing);
    case 'address-authentication-denied':
      final service = RecordingAddressService()
        ..onVerify = (id, handle) async =>
            throw const NativeFailure('vault_denied');
      final controller = AddressController(
        service,
        camera: RequestCamera(),
        waitForHiddenFrame: Future<void>.value,
      );
      addTearDown(() async {
        await controller.close();
        controller.dispose();
        await service.privacy.close();
      });
      await controller.start();
      final id = controller.operationId!;
      final handle = controller.scanHandle!;
      controller.acceptCameraResult(id, handle, {
        'ok': true,
        'handle': handle,
        'status': 'addressAccepted',
      });
      await _pump(tester);
      expect(controller.phase, AddressPhase.idle);
      expect(
        controller.message?.code,
        ControllerMessageCode.authenticationDenied,
      );
      await tester.pumpWidget(
        _frame(
          viewport,
          boundary,
          AddressScreen(
            controller: controller,
            accountName: AccountDisplayName.defaultAccount0,
            onExit: controller.close,
          ),
        ),
      );
      await _pump(tester);
      expect(
        find.text(
          controllerMessageText(
            const ControllerMessage(ControllerMessageCode.authenticationDenied),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.actionPageClose),
        findsOneWidget,
      );
      expect(find.text(_exposureAction), findsNothing);
    case 'signed-response-expired-actions':
      var now = Duration.zero;
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..lifetimeOverride = {'kind': 'timed', 'remainingMs': 1000};
      final controller = await _review(tester, service, now: () => now);
      addTearDown(() async {
        if (controller.hasOwner) {
          await tester.runAsync(() => controller.close(terminal: true));
        }
        controller.dispose();
        await service.dispose();
      });
      await tester.runAsync(controller.approve);
      expect(controller.phase, RequestPhase.responded);
      await tester.pumpWidget(
        _frame(
          viewport,
          boundary,
          SharedRequestScreen(
            controller: controller,
            onExit: () => controller.close(terminal: true),
            presentationService: _Presentation(),
          ),
        ),
      );
      await _pump(tester);
      now = const Duration(seconds: 1);
      await tester.pump(const Duration(seconds: 1));
      await _pump(tester);
      await _pump(tester);
      expect(controller.signedResponseExpired, isTrue);
      expect(find.text(ScreenCopy.signedResponseExpired), findsOneWidget);
      expect(find.text(ScreenCopy.signedResponseExpiredBody), findsOneWidget);
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.actionCloseRequest),
        findsOneWidget,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.actionRetry),
        findsNothing,
      );
      expect(find.text(_exposureAction), findsNothing);
    case 'qr-auto-close-unknown':
      final signer = VaultController(CustodyObservationNative());
      final app = await _lockedApp(signer, qr: _UnavailableQrAutoClose());
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.qrAutoClose.load();
      app.selectSection(AppSection.settings);
      await tester.pumpWidget(
        _frame(viewport, boundary, ProductShell(controller: app)),
      );
      await _pump(tester);
      final control = find.byKey(const ValueKey('qr-auto-close-switch'));
      await tester.scrollUntilVisible(control, 180);
      await tester.ensureVisible(control);
      await tester.pump();
      expect(app.qrAutoClose.available, isFalse);
      expect(app.qrAutoClose.enabled, isFalse);
      if (viewport.textScale == 1) {
        final tile = tester.widget<HazeSettingsToggleTile>(control);
        expect(tile.value, isFalse);
        expect(tile.onChanged, isNull);
      } else {
        final semantics = tester.widget<Semantics>(control);
        expect(semantics.properties.toggled, isFalse);
        expect(semantics.properties.enabled, isFalse);
        expect(semantics.properties.onTap, isNull);
      }
      expect(
        find.text(
          controllerMessageText(
            const ControllerMessage(ControllerMessageCode.qrSettingUnchecked),
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.settingsRecheck),
        findsOneWidget,
      );
      expect(find.text(_exposureAction), findsNothing);
    default:
      throw StateError('Unknown supplement scene ${scene.id}');
  }
}

String _renderPath(String id) => switch (id) {
  'v1-setup-interrupted' || 'v8-screenshot-create' =>
    'ProductShell > ProtectionScreen from RecoveryService failure',
  'v8-screenshot-restore' =>
    'ProductShell > WelcomeScreen from RecoveryService failure',
  'v1-phrase-interrupted' || 'v7-recording-mirroring' =>
    'ProductShell > PhraseScreen from PhraseService failure',
  'v8-screenshot-phrase-home' ||
  'v6-account-qr-presentation-failed' ||
  'v11-remaining-requests-cancelled' =>
    'ProductShell > HomeScreen guidance from public controller transition',
  'v12-authentication-failed' ||
  'v12-authentication-locked' ||
  'v12-authentication-timeout' ||
  'v12-authentication-unavailable' =>
    'SharedRequestScreen review after public approval failure',
  'v10-camera-permission-denied' || 'v10-app-settings-launch-failed' =>
    'ProductShell > UnifiedScanScreen from public controller methods',
  'address-authentication-denied' =>
    'AddressScreen from public scan and verification events',
  'signed-response-expired-actions' =>
    'SharedRequestScreen timed response expiry',
  'qr-auto-close-unknown' =>
    'ProductShell > SettingsScreen with unavailable preference fixture',
  _ => throw StateError('Unknown supplement scene $id'),
};

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_nativeChannel, (call) async {
          if (call.method == 'appVersion') {
            return {
              'version': 1,
              'name': 'Vault 2089 supplement fixture',
              'build': '2089',
              'supportedNetworkUpgrade': 'public upgrade',
            };
          }
          throw MissingPluginException(call.method);
        });
  });
  tearDown(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(_nativeChannel, null);
  });

  for (final scene in _scenarios) {
    for (final viewport in captureViewports) {
      testWidgets('${scene.id} ${viewport.name}', (tester) async {
        configureCaptureViewport(
          tester,
          viewport,
          safeArea: true,
          devicePixelRatio: 3,
        );
        final boundary = GlobalKey();
        await _prepare(tester, scene, viewport, boundary);
        expect(tester.takeException(), isNull);
        await _captureFullRange(
          tester,
          boundary: boundary,
          scenario: scene,
          viewport: viewport,
          renderPath: _renderPath(scene.id),
        );
      });
    }
  }
}
