import 'support/credential_terminal_fixture.dart';
import 'support/account_display_native_fake.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/qr/widgets/lazy_qr_frame_player.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart'
    show VaultQrPlate;
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/home/state/home_attention.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';
import 'support/unified_scan_fakes.dart';

const _sharedChannel = MethodChannel('com.keplr.vizor.vault/native');

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  for (final viewport in captureViewports) {
    testWidgets(
      'normal shared handoff returns directly to a clean usable Home at ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final calls = <MethodCall>[];
        final service = RecordingSharedSpendService();
        addTearDown(service.dispose);
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        mockCredentialMethods(messenger, _sharedChannel, (call) async {
          final display = accountDisplayNativeReply(call);
          if (display != null) return display;
          calls.add(call);
          final arguments = Map<String, dynamic>.from(call.arguments as Map);
          final id = arguments['id'] as String;
          return switch (call.method) {
            'startSigningScan' => {
              'version': 1,
              'id': id,
              'handle': sharedSpendFixtureHandle,
              'phase': 'scanning',
              'stagedFinalCandidate': false,
              'signingRound': true,
              'lifetime': {'kind': 'timed', 'remainingMs': 120000},
            },
            'acknowledgeSigningScanHidden' => service.adoptedReviewReply(id),
            'finishSharedSpend' => {
              'version': 1,
              'id': id,
              'phase': 'response',
              'displayId': sharedSpendFixtureDisplayId,
              'frameCount': 1,
              'coarserFrameCounts': <int>[],
              'repairFrameCount': 0,
              'lifetime': {'kind': 'timed', 'remainingMs': 120000},
            },
            'sharedSpendResponseFrame' => {
              'version': 1,
              'id': id,
              'displayId': sharedSpendFixtureDisplayId,
              'index': arguments['index'],
              'count': 1,
              'size': 21,
              'modules': Uint8List.fromList('1${'0' * 440}'.codeUnits),
            },
            'beginQrPresentation' => {
              'version': 1,
              'id': id,
              'status': 'active',
            },
            'endQrPresentation' => {'version': 1, 'id': id, 'status': 'ended'},
            'cancelSigningScan' => {
              'version': 1,
              'id': id,
              'status': 'revoked',
            },
            'concealSharedSpendResponse' => {
              'version': 1,
              'id': id,
              'status': 'hidden',
            },
            'acknowledgeSharedSpendHidden' => {
              'version': 1,
              'id': id,
              'status': 'closed',
            },
            'terminateSigningOperation' => {
              'version': 1,
              'id': id,
              'status': 'closed',
            },
            _ => throw StateError(
              'Unexpected shared route call ${call.method}',
            ),
          };
        });
        addTearDown(
          () => mockCredentialMethods(messenger, _sharedChannel, null),
        );

        final signer = VaultController(CustodyObservationNative());
        final unified = RecordingUnifiedScanService();
        addTearDown(unified.dispose);
        final app = AppController(
          signer,
          passphraseService: PassphraseFake(),
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
          accountService: RecordingAccountService(),
          sharedSpendService: service,
          requestCameraService: RequestCamera(),
          unifiedScanService: unified,
          unifiedCameraService: RequestCamera(),
        );
        addTearDown(() async {
          await app.requests.close();
          app.dispose();
          signer.dispose();
        });
        await app.refreshInventory();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(viewport.brightness),
            home: RepaintBoundary(
              key: boundary,
              child: ProductShell(
                controller: app,
                cameraBuilder: (_, _) => const ColoredBox(
                  key: ValueKey('request-camera'),
                  color: Colors.black,
                ),
              ),
            ),
          ),
        );
        await _pumpSharedRoute(tester);

        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.actionScanRequest),
        );
        await _pumpSharedRoute(tester);
        await tester.tap(
          vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
        );
        await _pumpSharedRoute(tester);
        unified.emitCandidate();
        await _pumpSharedRoute(tester);
        expect(find.byKey(const ValueKey('request-camera')), findsOneWidget);
        expect(
          vaultControl(VaultSemanticIds.requestCancel).hitTestable(),
          findsOneWidget,
        );

        final firstId = unified.starts.single;
        service.emitScanReady(firstId);
        await _pumpSharedRoute(tester);
        expect(find.text('Review payment'), findsOneWidget);

        final semantics = tester.ensureSemantics();
        tester.semantics.tap(
          vaultSemanticsControl(VaultSemanticIds.reviewApprove),
        );
        semantics.dispose();
        await _pumpSharedRoute(tester);
        expect(service.approvals, [firstId]);
        expect(
          app.requests.response,
          isNotNull,
          reason:
              'phase=${app.requests.phase} message=${app.requests.message} calls=${calls.map((call) => call.method).toList()}',
        );
        await _pumpSharedRoute(tester);
        expect(find.byType(LazyQrFramePlayer), findsOneWidget);
        expect(find.text('Done').hitTestable(), findsOneWidget);

        final plate = find.byType(VaultQrPlate);
        final plateBounds = tester.getRect(plate);
        await tester.tap(vaultControl(VaultSemanticIds.responseDone));
        await tester.pump();
        expect(find.byType(LazyQrFramePlayer), findsNothing);
        expect(find.text('Try again'), findsNothing);
        expect(find.text('Preparing QR…'), findsNothing);
        if (viewport.textScale == 1) {
          expect(tester.getRect(plate), plateBounds);
        }
        await tester.pumpAndSettle();
        expect(vaultControl(VaultSemanticIds.homeWalletName), findsOneWidget);
        expect(
          find.text(
            'The response QR was closed. Check Vizor Wallet before signing this request again.',
          ),
          findsNothing,
        );
        expect(find.byType(BottomSheet), findsNothing);
        expect(
          vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
          findsOneWidget,
        );
        expect(service.cancellations, isEmpty);
        expect(
          service.channelCalls.map((call) => call.method),
          isNot(contains('acknowledgeSharedSpendHidden')),
        );
        expect(service.terminated, [firstId]);
        expect(service.concealedResponses, [
          (id: firstId, displayId: sharedSpendFixtureDisplayId),
        ]);
        expect(
          calls.where((call) => call.method == 'endQrPresentation'),
          hasLength(1),
        );
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'completed-handoff-home',
          viewport: viewport,
          primaryControls: ['Scan request'],
          evidence: const {
            'fixture': 'public synthetic custody and shared response',
            'route': 'Home -> shared scan -> review -> Done -> Home',
            'privateResponseRetained': false,
          },
        );

        expect(find.byType(BottomSheet), findsNothing);
        expect(
          vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
          findsOneWidget,
        );
        expect(app.pendingHomeAttention, isNull);
        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.actionScanRequest),
        );
        await _pumpSharedRoute(tester);
        await tester.tap(
          vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
        );
        await _pumpSharedRoute(tester);
        unified.emitCandidate();
        await _pumpSharedRoute(tester);
        expect(unified.starts, hasLength(2));
        expect(service.starts, isEmpty);
        expect(find.byKey(const ValueKey('request-camera')), findsOneWidget);
        await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
        await _pumpSharedRoute(tester);
        expect(vaultControl(VaultSemanticIds.homeWalletName), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'real app pause closes visible shared requests and resume reopens a fresh scanner',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      final calls = <MethodCall>[];
      final service = RecordingSharedSpendService();
      addTearDown(service.dispose);
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      mockCredentialMethods(
        messenger,
        _sharedChannel,
        (call) => _sharedReply(call, calls, service),
      );
      addTearDown(() => mockCredentialMethods(messenger, _sharedChannel, null));

      final signer = VaultController(CustodyObservationNative());
      final unified = RecordingUnifiedScanService();
      addTearDown(unified.dispose);
      addTearDown(signer.dispose);
      await tester.pumpWidget(
        VaultApp(
          credentialClient: appCredentialClient(),
          passphraseService: PassphraseFake(),
          controller: signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
          accountService: RecordingAccountService(),
          sharedSpendService: service,
          requestCameraService: RequestCamera(),
          unifiedScanService: unified,
          unifiedCameraService: RequestCamera(),
          cameraBuilder: (_, _) => const ColoredBox(
            key: ValueKey('request-camera'),
            color: Colors.black,
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.actionScanRequest),
      );
      await tester.tap(
        vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
      );
      await _pumpSharedRoute(tester);
      unified.emitCandidate();
      await _pumpSharedRoute(tester);
      final scanningId = unified.starts.single;
      expect(find.byKey(const ValueKey('request-camera')), findsOneWidget);

      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      // Flutter suspends ordinary frames while paused. Force only the test
      // frame to inspect the already-concealed controller state.
      binding.scheduleForcedFrame();
      await tester.pump();
      expect(find.byKey(const ValueKey('request-camera')), findsNothing);
      // The inert route joins exact hidden-frame cleanup before returning Home on resume.
      expect(find.byType(SharedRequestScreen), findsOneWidget);
      expect(find.text('Review payment'), findsNothing);
      expect(service.terminated, [scanningId]);
      expect(service.cancellations, isEmpty);
      expect(
        service.channelCalls.map((call) => call.method),
        isNot(contains('acknowledgeSharedSpendHidden')),
      );

      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _pumpUntilRequestRouteCloses(tester);
      await _pumpSharedRoute(tester);
      expect(find.byType(SharedRequestScreen), findsNothing);
      expect(vaultControl(VaultSemanticIds.homeWalletName), findsOneWidget);
      expect(find.text('Show response again'), findsNothing);
      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.actionScanRequest),
      );
      await tester.tap(
        vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
      );
      await _pumpSharedRoute(tester);
      unified.emitCandidate();
      await _pumpSharedRoute(tester);
      final responseId = unified.starts.last;
      expect(responseId, isNot(scanningId));
      expect(find.byKey(const ValueKey('request-camera')), findsOneWidget);
      service.emitScanReady(responseId);
      await _pumpSharedRoute(tester);
      expect(find.text('Review payment'), findsOneWidget);
      final semantics = tester.ensureSemantics();
      tester.semantics.tap(
        vaultSemanticsControl(VaultSemanticIds.reviewApprove),
      );
      semantics.dispose();
      await _pumpSharedRoute(tester);
      await _pumpSharedRoute(tester);
      expect(find.byType(LazyQrFramePlayer), findsOneWidget);
      final visibleQr = find.byWidgetPredicate(
        (widget) => widget is CustomPaint && widget.painter is QrMatrixPainter,
      );
      expect(visibleQr, findsOneWidget);

      binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await _pumpSharedRoute(tester);
      expect(service.terminated, [scanningId, responseId]);

      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await _pumpUntilRequestRouteCloses(tester);
      await _pumpSharedRoute(tester);
      expect(find.byType(SharedRequestScreen), findsNothing);
      expect(visibleQr, findsNothing);
      expect(vaultControl(VaultSemanticIds.homeWalletName), findsOneWidget);
      expect(find.text('Show response again'), findsNothing);
      expect(service.cancellations, isEmpty);
      expect(
        service.channelCalls.map((call) => call.method),
        isNot(contains('acknowledgeSharedSpendHidden')),
      );
      expect(
        calls.where((call) => call.method == 'endQrPresentation'),
        hasLength(2),
      );
      final controller = tester
          .widget<ProductShell>(find.byType(ProductShell))
          .controller;
      // The native-selected session can survive Auto-lock's grace period.
      // Its interrupted response still requires a visible notice before Scan.
      expect(
        controller.pendingHomeAttention?.kind,
        HomeAttentionKind.unconfirmed,
      );
      await _pumpSharedRoute(tester);
      expect(
        find.byKey(const ValueKey('home-attention-sheet')),
        findsOneWidget,
      );
      await tester.tap(
        vaultControl(VaultSemanticIds.actionClose).hitTestable(),
      );
      await _pumpSharedRoute(tester);
      expect(controller.pendingHomeAttention, isNull);
      expect(controller.requests.hasUnconfirmedResponse, isTrue);
      await tester.ensureVisible(
        vaultControl(VaultSemanticIds.actionScanRequest),
      );
      await tester.tap(
        vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
      );
      await _pumpSharedRoute(tester);
      unified.emitCandidate();
      await _pumpSharedRoute(tester);
      expect(controller.stage, AppStage.requestReview);
      expect(unified.starts, hasLength(3));
      expect(service.starts, isEmpty);
      expect(find.byKey(const ValueKey('request-camera')), findsOneWidget);
      expect(find.text('Start scan'), findsNothing);
      await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
      await _pumpSharedRoute(tester);
      expect(vaultControl(VaultSemanticIds.homeWalletName), findsOneWidget);
      expect(find.text('Show response again'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}

Future<Object?> _sharedReply(
  MethodCall call,
  List<MethodCall> calls,
  RecordingSharedSpendService service,
) async {
  final display = accountDisplayNativeReply(call);
  if (display != null) return display;
  calls.add(call);
  final arguments = Map<String, dynamic>.from(call.arguments as Map);
  final id = arguments['id'] as String;
  return switch (call.method) {
    'startSigningScan' => {
      'version': 1,
      'id': id,
      'handle': sharedSpendFixtureHandle,
      'phase': 'scanning',
      'stagedFinalCandidate': false,
      'signingRound': true,
      'lifetime': {'kind': 'timed', 'remainingMs': 120000},
    },
    'acknowledgeSigningScanHidden' => service.adoptedReviewReply(id),
    'finishSharedSpend' => {
      'version': 1,
      'id': id,
      'phase': 'response',
      'displayId': sharedSpendFixtureDisplayId,
      'frameCount': 1,
      'coarserFrameCounts': <int>[],
      'repairFrameCount': 0,
      'lifetime': {'kind': 'timed', 'remainingMs': 120000},
    },
    'sharedSpendResponseFrame' => {
      'version': 1,
      'id': id,
      'displayId': sharedSpendFixtureDisplayId,
      'index': arguments['index'],
      'count': 1,
      'size': 21,
      'modules': Uint8List.fromList('1${'0' * 440}'.codeUnits),
    },
    'beginQrPresentation' => {'version': 1, 'id': id, 'status': 'active'},
    'endQrPresentation' => {'version': 1, 'id': id, 'status': 'ended'},
    'cancelSigningScan' => {'version': 1, 'id': id, 'status': 'revoked'},
    'acknowledgeSharedSpendHidden' => {
      'version': 1,
      'id': id,
      'status': 'closed',
    },
    'terminateSigningOperation' => {'version': 1, 'id': id, 'status': 'closed'},
    _ => throw StateError('Unexpected shared route call ${call.method}'),
  };
}

Future<void> _pumpUntilRequestRouteCloses(WidgetTester tester) async {
  for (var attempt = 0; attempt < 100; attempt++) {
    await tester.pump(const Duration(milliseconds: 1));
    if (find.byType(HomeScreen).evaluate().isNotEmpty) return;
  }
}

Future<void> _pumpSharedRoute(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 300));
  for (var frame = 0; frame < 4; frame++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
}
