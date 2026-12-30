import 'dart:ui' as ui;

import 'support/vault_semantic_finders.dart';

import 'package:vizor_vault/core/design/widgets/vault_logo.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';
import 'package:vizor_vault/features/home/state/home_attention.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';

import 'support/custody_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/unified_scan_fakes.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/core/copy/app_copy.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:vizor_vault/core/design/widgets/result_badge.dart';
import 'package:vizor_vault/core/design/widgets/result_scaffold.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  Future<void> mount(
    WidgetTester tester,
    RetirementRig rig, {
    ConnectionStateController? connections,
  }) async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app, connectionState: connections),
      ),
    );
    await tester.pumpAndSettle();
  }

  test(
    'an ACK cannot consume a later occurrence of the same recovery message',
    () async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.recoveryMessage = AppMessage.recoveryInterrupted;
      final old = rig.app.pendingHomeAttention!;
      rig.app.recoveryMessage = null;
      rig.app.recoveryMessage = AppMessage.recoveryInterrupted;
      final next = rig.app.pendingHomeAttention!;
      expect(next.occurrence, isNot(same(old.occurrence)));
      rig.app.acknowledgeHomeAttention(old);
      expect(rig.app.pendingHomeAttention!.occurrence, same(next.occurrence));
      rig.app.acknowledgeHomeAttention(next);
      expect(rig.app.pendingHomeAttention, isNull);
      // The cause is retained for its other existing consumers.
      expect(rig.app.recoveryMessage, AppMessage.recoveryInterrupted);
    },
  );
  test('returning from guidance preserves a newer exposure notice', () async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    final app = rig.app;
    await app.refreshInventory();
    app.recoveryMessage = AppMessage.recoveryScreenshotExposure;
    final shown = app.pendingHomeAttention!;
    await app.reviewRecoveryWordExposure();
    expect(app.stage, AppStage.recoveryGuide);
    app.recoveryMessage = null;
    app.recoveryMessage = AppMessage.recoveryScreenshotExposure;
    await app.closeRecoveryGuide();
    expect(app.stage, AppStage.shell);
    app.acknowledgeHomeAttention(shown);
    final current = app.pendingHomeAttention!;
    expect(current.occurrence, isNot(same(shown.occurrence)));
    expect(current.appMessage, AppMessage.recoveryScreenshotExposure);
    app.acknowledgeHomeAttention(current);
    expect(app.pendingHomeAttention, isNull);
    expect(app.recoveryMessage, isNull);
  });

  testWidgets(
    'scan failure and support precede recovery; unconfirmed ACK keeps the safety flag',
    (tester) async {
      final signer = VaultController(CustodyObservationNative());
      final requests = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      final unified = RecordingUnifiedScanService();
      final app = AppController(
        signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        passphraseService: PassphraseFake(),
        networkService: RemovalNetworkService(),
        sharedSpendService: requests,
        requestCameraService: RequestCamera(),
        unifiedScanService: unified,
        unifiedCameraService: RequestCamera(),
        waitForHiddenFrame: () async {},
      );
      addTearDown(() async {
        app.dispose();
        signer.dispose();
        await requests.dispose();
        await unified.dispose();
      });
      await app.refreshInventory();
      await app.openRequestReview();
      requests.emitScanReady(app.requests.operationId!);
      for (var i = 0; i < 8; i++) {
        await tester.pump();
      }
      await tester.runAsync(() async {
        for (var i = 0; i < 8; i++) {
          await Future<void>.delayed(Duration.zero);
        }
      });
      expect(app.requests.phase, RequestPhase.reviewing);
      final approval = app.requests.approve();
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      await approval;
      expect(app.requests.phase, RequestPhase.responded);
      final hiding = app.hideRequestResponse(completedNormally: false);
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      await hiding;
      expect(app.requests.hasUnconfirmedResponse, isTrue);
      final unconfirmed = app.pendingHomeAttention!;
      expect(unconfirmed.kind, HomeAttentionKind.unconfirmed);
      app.recoveryMessage = AppMessage.recoveryScreenshotExposure;
      expect(
        app.pendingHomeAttention!.appMessage,
        AppMessage.recoveryScreenshotExposure,
      );
      await app.openUnifiedScan();
      final session = unified.session;
      unified.eventsController.add(
        UnifiedScanEvent.fromNative({
          'version': 1,
          'id': session.id,
          'handle': session.handle,
          'generation': session.generation,
          'phase': 'error',
          'result': {'code': 'unsupported_request'},
        }),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump();
      }
      expect(app.stage, AppStage.shell);
      expect(app.pendingHomeAttention!.kind, HomeAttentionKind.scanFailure);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: app),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(
        tester
            .getSize(
              find.bySemanticsIdentifier(VaultSemanticIds.reviewSupportDetails),
            )
            .height,
        greaterThanOrEqualTo(48),
      );
      await tester.tap(find.text('Details for support'));
      await tester.pumpAndSettle();
      expect(find.text('Code: unsupported_request'), findsOneWidget);
      expect(find.byType(BottomSheet), findsOneWidget);
      final scanFailure = app.pendingHomeAttention!.occurrence;
      await tester.tap(find.text('Details for support'));
      await tester.pumpAndSettle();
      expect(find.text('Code: unsupported_request'), findsNothing);
      expect(app.pendingHomeAttention!.occurrence, same(scanFailure));
      expect(app.pendingHomeAttention!.kind, HomeAttentionKind.scanFailure);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
      await tester.pumpAndSettle();
      expect(find.text('Secret passphrase may be exposed'), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
      await tester.pumpAndSettle();
      expect(app.pendingHomeAttention!.kind, HomeAttentionKind.unconfirmed);
      expect(app.requests.hasUnconfirmedResponse, isTrue);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(app.pendingHomeAttention, isNull);
      expect(app.requests.hasUnconfirmedResponse, isTrue);
      expect(app.requests.protectedReadSerial, 1);
    },
  );
  testWidgets(
    'mixed-purpose Home notice after signing keeps an existing body',
    (tester) async {
      final signer = VaultController(CustodyObservationNative());
      final requests = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      final unified = RecordingUnifiedScanService();
      final app = AppController(
        signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        ),
        passphraseService: PassphraseFake(),
        networkService: RemovalNetworkService(),
        sharedSpendService: requests,
        requestCameraService: RequestCamera(),
        unifiedScanService: unified,
        unifiedCameraService: RequestCamera(),
        waitForHiddenFrame: () async {},
      );
      addTearDown(() async {
        app.dispose();
        signer.dispose();
        await requests.dispose();
        await unified.dispose();
      });
      await app.refreshInventory();
      await app.openRequestReview();
      requests.emitScanReady(app.requests.operationId!);
      for (var i = 0; i < 8; i++) {
        await tester.pump();
      }
      final approval = app.requests.approve();
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 10));
      }
      await approval;
      expect(app.requests.phase, RequestPhase.responded);
      await app.hideRequestResponse(completedNormally: false);
      expect(app.requests.hasUnconfirmedResponse, isTrue);
      await app.openUnifiedScan();
      final session = unified.session;
      unified.eventsController.add(
        UnifiedScanEvent.fromNative({
          'version': 1,
          'id': session.id,
          'handle': session.handle,
          'generation': session.generation,
          'phase': 'error',
          'result': {'code': 'mixed_purpose'},
        }),
      );
      for (var i = 0; i < 10; i++) {
        await tester.pump();
      }
      expect(app.pendingHomeAttention!.supportCode, 'mixed_purpose');
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: app),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text(ShellCopy.notice), findsOneWidget);
      expect(find.text(ScreenCopy.requestVerificationFailed), findsOneWidget);
      expect(find.text(ScreenCopy.nothingWasSigned), findsNothing);
      expect(app.requests.hasUnconfirmedResponse, isTrue);
    },
  );
  testWidgets(
    'leaving Home retires only its sheets without acknowledging the notice',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.recoveryMessage = AppMessage.recoveryInterrupted;
      await mount(tester, rig);
      expect(find.byType(BottomSheet), findsOneWidget);
      rig.app.selectSection(AppSection.settings);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(rig.app.pendingHomeAttention, isNotNull);
      rig.app.selectSection(AppSection.home);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await mount(tester, rig);
      expect(find.byType(BottomSheet), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
      await tester.pumpAndSettle();
      expect(rig.app.pendingHomeAttention, isNull);
    },
  );
  testWidgets(
    'a new event while another sheet is open is not consumed by the old Close',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.recoveryMessage = AppMessage.recoveryInterrupted;
      await mount(tester, rig);
      rig.app.recoveryMessage = AppMessage.accountDisplayFailed;
      rig.app.selectSection(AppSection.home);
      await tester.pumpAndSettle();
      expect(
        find.text(AppCopy.message(AppMessage.recoveryInterrupted)),
        findsOneWidget,
      );
      await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
      await tester.pumpAndSettle();
      expect(
        find.text(AppCopy.message(AppMessage.accountDisplayFailed)),
        findsOneWidget,
      );
      await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
    },
  );
  testWidgets('Home is absent from modal semantics until the notice closes', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    try {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.recoveryMessage = AppMessage.recoveryInterrupted;
      await mount(tester, rig);
      Set<String> identifiers() {
        final result = <String>{};
        void visit(SemanticsNode node) {
          final id = node.getSemanticsData().identifier;
          if (id.isNotEmpty) result.add(id);
          node.visitChildren((child) {
            visit(child);
            return true;
          });
        }

        visit(
          tester
              .binding
              .renderViews
              .single
              .owner!
              .semanticsOwner!
              .rootSemanticsNode!,
        );
        return result;
      }

      expect(identifiers(), contains(VaultSemanticIds.actionClose));
      expect(identifiers(), isNot(contains(VaultSemanticIds.screenHome)));
      await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
      await tester.pumpAndSettle();
      expect(identifiers(), contains(VaultSemanticIds.screenHome));
      expect(identifiers(), contains(VaultSemanticIds.actionScanRequest));
    } finally {
      semantics.dispose();
    }
  });
  for (final viewport in captureViewports) {
    for (final (scenario, code, title, tone) in [
      (
        'other-wallet',
        'binding_mismatch',
        ScreenCopy.otherWalletRefusal,
        ResultTone.neutral,
      ),
      (
        'mixed-purpose',
        'mixed_purpose',
        ScreenCopy.requestVerificationFailed,
        ResultTone.neutral,
      ),
      (
        'wrong-network',
        'network_mismatch',
        ScreenCopy.wrongNetwork,
        ResultTone.neutral,
      ),
      (
        'unsupported-version',
        'unsupported_version',
        ScreenCopy.updateRequestRefusal,
        ResultTone.neutral,
      ),
      (
        'one-time-off',
        'one_time_address_verification_disabled',
        ScreenCopy.oneTimeOffRefusal,
        ResultTone.neutral,
      ),
      (
        'unreviewable-memo',
        'unreviewable_memo',
        ScreenCopy.unreviewableMemoRefusal,
        ResultTone.neutral,
      ),
      (
        'unreadable-qr',
        'invalid_input',
        ScreenCopy.unreadableQrRefusal,
        ResultTone.neutral,
      ),
      (
        'request-size',
        'resource_limit',
        ScreenCopy.requestSizeRefusal,
        ResultTone.neutral,
      ),
      (
        'sapling',
        'unsupported_address',
        ScreenCopy.saplingNewFundsRefusal,
        ResultTone.neutral,
      ),
      (
        'upgrade-expiry',
        'consensus_branch_expiry',
        ScreenCopy.upgradeExpiryRefusal,
        ResultTone.neutral,
      ),
      (
        'unsupported-request',
        'unsupported_request',
        ScreenCopy.unsupportedRequestRefusal,
        ResultTone.neutral,
      ),
      (
        'round-continuation',
        'round_continuation_unavailable',
        ScreenCopy.roundContinuationRefusal,
        ResultTone.neutral,
      ),
      (
        'expiry-out-of-range',
        'expiry_out_of_range',
        ScreenCopy.expiryOutOfRangeRefusal,
        ResultTone.neutral,
      ),
    ]) {
      testWidgets(
        'Home preserves the typed scan refusal $code ${viewport.name}',
        (tester) async {
          final signer = VaultController(CustodyObservationNative());
          final requests = RecordingSharedSpendService()..installChannel();
          final unified = RecordingUnifiedScanService();
          final app = AppController(
            signer,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: 'android-strongbox',
            ),
            passphraseService: PassphraseFake(),
            networkService: RemovalNetworkService(),
            sharedSpendService: requests,
            requestCameraService: RequestCamera(),
            unifiedScanService: unified,
            unifiedCameraService: RequestCamera(),
            waitForHiddenFrame: () async {},
          );
          addTearDown(() async {
            app.dispose();
            signer.dispose();
            await requests.dispose();
            await unified.dispose();
          });
          await app.refreshInventory();
          await app.openUnifiedScan();
          final session = unified.session;
          unified.eventsController.add(
            UnifiedScanEvent.fromNative({
              'version': 1,
              'id': session.id,
              'handle': session.handle,
              'generation': session.generation,
              'phase': 'error',
              'result': {'code': code},
            }),
          );
          for (var i = 0; i < 10; i++) {
            await tester.pump();
          }
          expect(app.pendingHomeAttention?.supportCode, code);
          expect(app.stage, AppStage.shell);
          configureCaptureViewport(tester, viewport, safeArea: true);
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
          final heading = find.text(title);
          expect(heading, findsOneWidget);
          expect(find.byType(ResultScaffold), findsOneWidget);
          if (code == 'mixed_purpose') {
            expect(
              tester.widget<ResultScaffold>(find.byType(ResultScaffold)).detail,
              isEmpty,
            );
            expect(
              find.text(ScreenCopy.otherWalletRefusalDetail),
              findsNothing,
            );
          }
          expect(tester.widget<Text>(heading).style!.fontFamily, 'Roboto');
          expect(find.byType(BottomSheet), findsNothing);
          final exitLabel = code == 'unsupported_version'
              ? ScreenCopy.backToHome
              : ScreenCopy.close;
          final exit = find.bySemanticsIdentifier(
            VaultSemanticIds.actionCloseRequest,
          );
          expect(exit.hitTestable(), findsOneWidget);
          expect(find.text(exitLabel).hitTestable(), findsOneWidget);
          expect(
            find
                .bySemanticsIdentifier(VaultSemanticIds.actionClose)
                .hitTestable(),
            code == 'unsupported_version' ? findsOneWidget : findsNothing,
          );
          expect(
            find.bySemanticsIdentifier(VaultSemanticIds.actionScanRequest),
            findsNothing,
          );
          if (code == 'unsupported_version') {
            expect(find.byType(VaultLogoMetal), findsOneWidget);
            expect(find.byType(ResultBadge), findsNothing);
          } else {
            expect(find.byType(VaultLogoMetal), findsNothing);
            expect(
              tester.widget<ResultBadge>(find.byType(ResultBadge)).tone,
              tone,
            );
          }
          expect(find.text(ScreenCopy.nothingWasSigned), findsOneWidget);
          expect(requests.approvals, isEmpty);
          if (code == 'one_time_address_verification_disabled') {
            expect(
              find.text(ScreenCopy.oneTimeOffRefusalDetail),
              findsOneWidget,
            );
            expect(find.text('Open settings'), findsNothing);
          }
          Future<void> capture(String suffix) => captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: '$scenario-home$suffix',
            viewport: viewport,
            primaryControls: [
              exitLabel,
              if (code == 'invalid_input' || code == 'network_mismatch')
                ScreenCopy.scanAgain,
              if (code == 'unsupported_version') ScreenCopy.howToUpdate,
            ],
            evidence: {
              'failureCode': code,
              'approvalAttempts': app.requests.approvalAttempt,
              'ownershipReleased': app.stage == AppStage.shell,
            },
          );
          await capture('');
          final support = find.bySemanticsIdentifier(
            VaultSemanticIds.reviewSupportDetails,
          );
          expect(find.text(ShellCopy.supportCode(code)), findsNothing);
          expect(support, findsNothing);
          expect(find.text(ScreenCopy.detailsForSupport), findsNothing);
          expect(find.text(ScreenCopy.lockVault), findsNothing);
          if (code == 'unsupported_version') {
            tester.view
              ..physicalSize = const Size(1114, 720)
              ..displayFeatures = const [
                ui.DisplayFeature(
                  bounds: Rect.fromLTWH(540, 0, 34, 720),
                  type: ui.DisplayFeatureType.hinge,
                  state: ui.DisplayFeatureState.postureHalfOpened,
                ),
              ];
            addTearDown(tester.view.resetDisplayFeatures);
            await tester.pumpAndSettle();
            await tester.tap(find.text(ScreenCopy.howToUpdate));
            await tester.pumpAndSettle();
            final done = vaultControl(VaultSemanticIds.offlineUpdateDone);
            expect(tester.getRect(done).right, lessThanOrEqualTo(540));
            expect(find.byType(VaultTaskFrame), findsOneWidget);
            await tester.tap(done);
            await tester.pumpAndSettle();
            expect(heading, findsOneWidget);
            expect(app.pendingHomeAttention?.supportCode, code);
          }
          final action = find.bySemanticsIdentifier(
            VaultSemanticIds.actionRetry,
          );
          if (code == 'invalid_input' || code == 'network_mismatch') {
            expect(find.text(ScreenCopy.scanAgain), findsOneWidget);
            await tester.ensureVisible(action);
            await tester.pumpAndSettle();
            await tester.tap(action);
            await tester.pumpAndSettle();
            expect(app.stage, AppStage.unifiedScan);
            expect(unified.session.id, isNot(session.id));
            expect(requests.approvals, isEmpty);
            await app.closeUnifiedScan();
            await tester.pumpAndSettle();
          } else {
            expect(find.text(ScreenCopy.scanAgain), findsNothing);
            await tester.tap(exit);
            await tester.pumpAndSettle();
          }
          expect(app.pendingHomeAttention, isNull);
          expect(find.byType(ResultBadge), findsNothing);
        },
      );
    }
  }
  testWidgets(
    'Home event uses a one-time sheet and survives ordinary rebuilds until closed',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.recoveryMessage = AppMessage.recoveryInterrupted;
      await mount(tester, rig);
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(
        find.text(AppCopy.message(AppMessage.recoveryInterrupted)),
        findsOneWidget,
      );
      final dial = find.bySemanticsIdentifier(
        VaultSemanticIds.actionScanRequest,
      );
      expect(dial.hitTestable(), findsNothing);
      await mount(tester, rig);
      expect(find.byType(BottomSheet), findsOneWidget);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose).last);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(dial.hitTestable(), findsOneWidget);
      // The same event must not reappear after a new Home widget is mounted.
      await tester.pumpWidget(const SizedBox.shrink());
      await mount(tester, rig);
      expect(find.byType(BottomSheet), findsNothing);
      rig.app.recoveryMessage = null;
      rig.app.recoveryMessage = AppMessage.recoveryInterrupted;
      rig.app.selectSection(AppSection.home);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
    },
  );
  testWidgets('connection advice and settings failures stay off Home', (
    tester,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    final service = ConnectionFake()
      ..result = const ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.off,
        wifi: ConnectionSetting.on,
        bluetooth: ConnectionSetting.on,
        usbDebugging: UsbDebuggingSetting.on,
      )
      ..onOpen = () async => throw StateError('public fixture');
    final connection = ConnectionStateController(service)
      ..onLifecycle(AppLifecycleState.resumed);
    addTearDown(connection.dispose);
    await connection.openSettings();
    await mount(tester, rig, connections: connection);
    expect(find.byType(BottomSheet), findsNothing);
    expect(find.textContaining('Airplane Mode is off.'), findsNothing);
    expect(
      find.textContaining('Connection settings could not be opened.'),
      findsNothing,
    );
    expect(find.text('Connect Vizor Wallet').hitTestable(), findsOneWidget);
    expect(find.text('My address').hitTestable(), findsOneWidget);
  });
  testWidgets('exposure action keeps its existing recovery destination', (
    tester,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    rig.app.recoveryMessage = AppMessage.recoveryScreenshotExposure;
    await mount(tester, rig);
    expect(find.byType(BottomSheet), findsOneWidget);
    await tester.tap(find.text('Secret passphrase may be exposed'));
    await tester.pumpAndSettle();
    expect(rig.app.stage, AppStage.recoveryGuide);
    expect(find.byType(BottomSheet), findsNothing);
    await rig.app.closeRecoveryGuide();
    await tester.pumpAndSettle();
    expect(rig.app.stage, AppStage.shell);
    expect(find.byType(BottomSheet), findsNothing);
  });
}
