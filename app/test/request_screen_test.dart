import 'support/response_schedule.dart';
import 'support/packed_qr.dart';
import 'support/credential_terminal_fixture.dart';
import 'support/account_display_native_fake.dart';

import 'package:vizor_vault/features/scanning/widgets/shared_scan_layout.dart';

import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app.dart';
import 'package:vizor_vault/core/qr/widgets/lazy_qr_frame_player.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart'
    show ResponseExitSurface;
import 'package:vizor_vault/features/scanning/widgets/qr_camera.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/approval_caption_visibility.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';
import 'support/unified_scan_fakes.dart';

const _sharedChannel = MethodChannel('com.keplr.vizor.vault/native');

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final (name, path) in [
      ('Geist', 'assets/fonts/Geist-Regular.ttf'),
      ('Geist Mono', 'assets/fonts/GeistMono-Regular.ttf'),
    ]) {
      await (FontLoader(name)..addFont(rootBundle.load(path))).load();
    }
  });
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final (size, scale, brightness, reducedMotion, :delayed) in [
    (const Size(393, 852), 1.0, Brightness.light, false, delayed: false),
    (const Size(393, 852), 1.0, Brightness.dark, false, delayed: false),
    (const Size(390, 844), 1.0, Brightness.dark, false, delayed: false),
    (const Size(320, 740), 1.6, Brightness.dark, false, delayed: false),
    (const Size(320, 740), 2.0, Brightness.dark, false, delayed: false),
    (const Size(320, 568), 2.0, Brightness.light, false, delayed: false),
    (const Size(390, 844), 1.0, Brightness.light, true, delayed: false),
    (const Size(320, 568), 2.0, Brightness.light, false, delayed: true),
  ]) {
    testWidgets(
      delayed
          ? 'product shell Done shows delayed hide and close notices until each settles'
          : 'production route auto-starts and completes shared signing at $size/$scale/$brightness reducedMotion=$reducedMotion',
      (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1;
        tester.platformDispatcher.platformBrightnessTestValue = brightness;
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            FakeAccessibilityFeatures(disableAnimations: reducedMotion);
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        addTearDown(
          tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
        );

        final channelCalls = <MethodCall>[];
        final service = RecordingSharedSpendService();
        addTearDown(service.dispose);
        final acknowledgement = Completer<Map<String, dynamic>>();
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        mockCredentialMethods(messenger, _sharedChannel, (call) async {
          final display = accountDisplayNativeReply(call);
          if (display != null) return display;
          channelCalls.add(call);
          final arguments = Map<String, dynamic>.from(call.arguments as Map);
          final id = arguments['id'] as String;
          return switch (call.method) {
            'startSigningScan' => {
              'version': 1,
              'id': id,
              'handle': sharedSpendFixtureHandle,
              'phase': 'scanning',
              'replacementCandidate': false,
              'signingRound': true,
            },
            'acknowledgeSigningScanHidden' => acknowledgement.future,
            'finishSharedSpend' => {
              'version': 1,
              'id': id,
              'phase': 'response',
              'displayId': sharedSpendFixtureDisplayId,
              ...responseSchedule(service.reviewedFrameCount(id)),
            },
            'sharedSpendResponseFrame' => {
              'version': 1,
              'id': id,
              'displayId': sharedSpendFixtureDisplayId,
              'index': arguments['index'],
              'count': service.reviewedFrameCount(id),
              'size': 21,
              'modules': packedQr('1${'0' * 440}'),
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
              'retained': false,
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

        final unified = RecordingUnifiedScanService();
        addTearDown(unified.dispose);
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        );
        final signer = VaultController(CustodyObservationNative());
        addTearDown(signer.dispose);
        CameraResult? cameraResult;
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: VaultApp(
              credentialClient: appCredentialClient(),
              passphraseService: PassphraseFake(sessions: vault.sessions),
              controller: signer,
              vaultService: vault,

              accountService: RecordingAccountService(),
              sharedSpendService: service,
              requestCameraService: RequestCamera(),
              unifiedScanService: unified,
              unifiedCameraService: RequestCamera(),
              cameraBuilder: (handle, result) {
                if (handle == sharedSpendFixtureHandle) {
                  cameraResult = result;
                  return const ColoredBox(
                    key: ValueKey('request-camera'),
                    color: Colors.black,
                  );
                }
                expect(handle, unified.session.handle);
                return const ColoredBox(
                  key: ValueKey('unified-camera'),
                  color: Colors.black,
                );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(vault.inspections, 1);
        await tester.ensureVisible(
          vaultControl(VaultSemanticIds.actionScanRequest),
        );
        await _pumpSharedRoute(tester);
        final homeAnchor = find.byKey(const ValueKey('home-lock-artwork'));
        final homeLeft = tester.getTopLeft(homeAnchor);
        await tester.tap(
          vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
        );
        await _pumpSharedRoute(tester);
        expect(find.byKey(const ValueKey('unified-camera')), findsOneWidget);
        unified.emitCandidate();
        await _pumpSharedRoute(tester);

        expect(service.starts, isEmpty);
        expect(unified.starts, hasLength(1));
        final firstId = unified.starts.single;
        expect(_scanRequestAppBarTitle, findsOneWidget);
        expect(
          find.byKey(const ValueKey('request-camera'), skipOffstage: false),
          findsOneWidget,
        );
        expect(
          vaultControl(VaultSemanticIds.requestCancel).hitTestable(),
          findsOneWidget,
        );
        final requestCameraElement = tester.element(
          find.byKey(const ValueKey('request-camera'), skipOffstage: false),
        );

        cameraResult!({'ok': true, 'review': 'untrusted preview result'});
        await _pumpSharedRoute(tester);
        expect(_scanRequestAppBarTitle, findsOneWidget);
        expect(service.approvals, isEmpty);

        // Adoption seeds one of nine fragments; the total must stay unchanged.
        service.emitProgress(firstId, uniqueFragments: 9, expectedFragments: 9);
        await _pumpSharedRoute(tester);
        expect(
          find.text(ScreenCopy.receivingRequest(100), skipOffstage: false),
          findsOneWidget,
        );
        expect(
          tester
              .widget<SharedScanViewport>(find.byType(SharedScanViewport))
              .displayPercent,
          100,
        );

        service.emitScanReady(firstId);
        await _pumpSharedRoute(tester);
        // SM25 keeps the selected surface mounted while native checking runs.
        expect(
          tester.element(
            find.byKey(const ValueKey('request-camera'), skipOffstage: false),
          ),
          same(requestCameraElement),
        );
        expect(find.text('Checking request…'), findsOneWidget);
        expect(find.text('Review payment'), findsNothing);
        expect(service.approvals, isEmpty);
        expect(service.roundScanAcknowledgements, [firstId]);
        acknowledgement.complete(service.adoptedReviewReply(firstId));
        await _pumpSharedRoute(tester);

        expect(
          find.byKey(const ValueKey('request-camera'), skipOffstage: false),
          findsNothing,
        );
        expect(find.text('Review payment'), findsOneWidget);
        final approvalIntent = 'Slide to send 0.002 ${ScreenCopy.amountUnit}';
        final approvalLabel = find.byKey(
          const ValueKey('slide-to-approve-label'),
        );
        final approvalText = tester.widget<Text>(approvalLabel);
        final visibleApproval = visibleApprovalCaption(approvalText);
        expect(visibleApproval, ScreenCopy.slideToSign);
        expect(
          tester
              .widget<Semantics>(vaultControl(VaultSemanticIds.reviewApprove))
              .properties
              .label,
          approvalIntent,
        );
        final approvalTrack = tester.getRect(
          find.byKey(const ValueKey('slide-to-approve-control')),
        );
        final approvalBounds = tester.getRect(approvalLabel);
        expect(approvalTrack.contains(approvalBounds.topLeft), isTrue);
        expect(approvalTrack.contains(approvalBounds.bottomRight), isTrue);
        final frozenBinding = service.approvalBindings.length;
        final semantics = tester.ensureSemantics();
        tester.semantics.tap(
          vaultSemanticsControl(VaultSemanticIds.reviewApprove),
        );
        semantics.dispose();
        await _pumpSharedRoute(tester);

        expect(service.approvals, [firstId]);
        expect(service.approvalBindings, hasLength(frozenBinding + 1));
        expect(find.text('Done'), findsOneWidget);
        final player = find.byType(LazyQrFramePlayer);
        expect(player, findsOneWidget);
        expect(
          tester.widget<LazyQrFramePlayer>(player).source.frameCount,
          service.reviewedFrameCount(firstId),
        );
        expect(
          channelCalls.where((call) => call.method == 'beginQrPresentation'),
          hasLength(1),
        );

        final verifyMotion = size.width == 393;
        Future<void> captureExit(String frame, int? milliseconds) async {
          if (!const bool.fromEnvironment('VAULT_CAPTURE_RESPONSE_EXIT')) {
            return;
          }
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'done-$frame',
            viewport: (
              name: '393-${brightness.name}',
              size: size,
              textScale: scale,
              brightness: brightness,
            ),
            primaryControls: [if (milliseconds == null) ScreenCopy.done],
            evidence: {
              'millisecondsAfterDone': milliseconds,
              'responsePlayerPresent': find
                  .byType(LazyQrFramePlayer)
                  .evaluate()
                  .isNotEmpty,
              'homeAnchor': [homeLeft.dx, homeLeft.dy],
            },
          );
        }

        final plate = find.byKey(const ValueKey('qr-plate-square'));
        if (verifyMotion) {
          final state = tester.state(player);
          await tester.tap(plate);
          await _pumpSharedRoute(tester);
          final closeQr = vaultControl(VaultSemanticIds.qrCloseFullscreen);
          expect(closeQr.hitTestable(), findsOneWidget);
          final matrix = find.byWidgetPredicate(
            (w) => w is CustomPaint && w.painter is QrMatrixPainter,
          );
          final expanded = tester.getRect(matrix);
          expect(expanded.width, size.width - 24);
          expect(
            find.text(ScreenCopy.signedResponseQr).hitTestable(),
            findsNothing,
          );
          expect(await binding.handlePopRoute(), isTrue);
          await tester.pump();
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 100));
          expect(tester.getRect(matrix).width, lessThan(expanded.width));
          expect(closeQr, findsOneWidget);
          await tester.pump(const Duration(milliseconds: 120));
          expect(closeQr, findsNothing);
          expect(tester.state(player), same(state));
          expect(
            channelCalls.where((call) => call.method == 'endQrPresentation'),
            isEmpty,
          );
        }
        final responseBounds = tester.getRect(plate);
        if (verifyMotion) await captureExit('before', null);
        final hide = Completer<void>();
        final close = Completer<void>();
        if (delayed) {
          service.onConceal = (_) => hide.future;
          service.onTerminate = (_) => close.future;
        }
        await tester.tap(vaultControl(VaultSemanticIds.responseDone));
        if (delayed) {
          final exit = find.byType(ResponseExitSurface);
          final notice = find.text(ScreenCopy.closingTakingLonger);
          void expectConcealed() {
            expect(exit, findsOneWidget);
            expect(
              find.byType(LazyQrFramePlayer, skipOffstage: false),
              findsNothing,
            );
            expect(service.redisplays, isEmpty);
          }

          for (final wait in [hide, close]) {
            await _pumpSharedRoute(tester);
            expectConcealed();
            expect(notice, findsNothing);
            expect(service.terminated, wait == hide ? isEmpty : [firstId]);
            service.emitCleanupDelayed(firstId);
            await tester.pump();
            expectConcealed();
            expect(
              find.descendant(of: exit, matching: notice).hitTestable(),
              findsOneWidget,
            );
            wait.complete();
            // Let the native reply settle, then render before the exit fades.
            await tester.pump();
            await tester.pump();
            expectConcealed();
            expect(notice, findsNothing);
          }
        }
        if (verifyMotion) {
          await tester.pump();
          expect(find.byType(ResponseExitSurface), findsOneWidget);
          expect(find.byType(LazyQrFramePlayer), findsNothing);
          final emptyBounds = tester.getRect(plate);
          expect(emptyBounds.left, closeTo(responseBounds.left, .01));
          expect(emptyBounds.top, closeTo(responseBounds.top, .01));
          expect(emptyBounds.size, responseBounds.size);
          expect(tester.getTopLeft(homeAnchor), homeLeft);
          await captureExit('000', 0);
          var elapsed = 0;
          for (final time in [16, 64, 128, 240]) {
            await tester.pump(Duration(milliseconds: time - elapsed));
            elapsed = time;
            expect(find.byType(LazyQrFramePlayer), findsNothing);
            expect(tester.getTopLeft(homeAnchor), homeLeft);
            await captureExit(time.toString().padLeft(3, '0'), time);
          }
        }
        await _pumpSharedRoute(tester);
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        expect(app.recoveryMessage, isNull);
        await tester.pumpAndSettle();
        expect(find.byType(ResponseExitSurface), findsNothing);
        expect(find.text(ScreenCopy.closingTakingLonger), findsNothing);
        expect(find.byType(LazyQrFramePlayer), findsNothing);
        expect(vaultControl(VaultSemanticIds.homeWalletName), findsOneWidget);
        // Done settles its owner and returns directly to a usable Home.
        expect(
          find.text(
            'The response QR was closed. Check Vizor Wallet before signing this request again.',
          ),
          findsNothing,
        );
        expect(find.byType(BottomSheet), findsNothing);
        final scanAgain = vaultControl(VaultSemanticIds.actionScanRequest);
        if (size.height < 600) {
          await Scrollable.ensureVisible(tester.element(scanAgain));
          await tester.pumpAndSettle();
        }
        expect(scanAgain.hitTestable(), findsOneWidget);
        expect(app.pendingHomeAttention, isNull);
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
          channelCalls.where((call) => call.method == 'endQrPresentation'),
          hasLength(1),
        );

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
        expect(_scanRequestAppBarTitle, findsOneWidget);
        await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
        await _pumpSharedRoute(tester);
        expect(vaultControl(VaultSemanticIds.homeWalletName), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
}

Finder get _scanRequestAppBarTitle => find.descendant(
  of: find.byType(SharedScanViewport),
  matching: find.text(ScreenCopy.scanARequest),
);

Future<void> _pumpSharedRoute(WidgetTester tester) async {
  await tester.pump();
  // Camera admission waits for the real 450 ms visible card entry. Looking
  // brackets continue breathing, so this route deliberately uses bounded ticks.
  await tester.pump(const Duration(milliseconds: 450));
  for (var frame = 0; frame < 4; frame++) {
    await tester.pump(const Duration(milliseconds: 1));
  }
}
