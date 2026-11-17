import 'package:vault/data/vault_service.dart';
import 'package:vault/data/unified_scan_service.dart';
import 'package:vault/ui/home_attention.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/request_phase.dart';

import 'support/custody_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/unified_scan_fakes.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/connection_state_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/connection_state_controller.dart';
import 'package:vault/ui/copy/app_copy.dart';
import 'package:vault/ui/copy/app_messages.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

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
      rig.app.recoveryMessage = AppMessage.phraseInterrupted;
      final old = rig.app.pendingHomeAttention!;
      rig.app.recoveryMessage = null;
      rig.app.recoveryMessage = AppMessage.phraseInterrupted;
      final next = rig.app.pendingHomeAttention!;
      expect(next.occurrence, isNot(same(old.occurrence)));
      rig.app.acknowledgeHomeAttention(old);
      expect(rig.app.pendingHomeAttention!.occurrence, same(next.occurrence));
      rig.app.acknowledgeHomeAttention(next);
      expect(rig.app.pendingHomeAttention, isNull);
      // The cause is retained for its other existing consumers.
      expect(rig.app.recoveryMessage, AppMessage.phraseInterrupted);
    },
  );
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
      app.recoveryMessage = AppMessage.phraseScreenshotExposure;
      expect(
        app.pendingHomeAttention!.appMessage,
        AppMessage.phraseScreenshotExposure,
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
      await tester.tap(find.byTooltip('Close').last);
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Close').last);
      await tester.pumpAndSettle();
      expect(find.text('Recovery words may be exposed'), findsOneWidget);
      await tester.tap(find.byTooltip('Close').last);
      await tester.pumpAndSettle();
      expect(app.pendingHomeAttention!.kind, HomeAttentionKind.unconfirmed);
      expect(app.requests.hasUnconfirmedResponse, isTrue);
      await tester.tap(find.byTooltip('Close').last);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(app.pendingHomeAttention, isNull);
      expect(app.requests.hasUnconfirmedResponse, isTrue);
      expect(app.requests.protectedReadSerial, 1);
    },
  );
  testWidgets(
    'leaving Home retires only its sheets without acknowledging the notice',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.recoveryMessage = AppMessage.phraseInterrupted;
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
      await tester.tap(find.byTooltip('Close').last);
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
      rig.app.recoveryMessage = AppMessage.phraseInterrupted;
      await mount(tester, rig);
      rig.app.recoveryMessage = AppMessage.accountQrPresentationFailed;
      rig.app.selectSection(AppSection.home);
      await tester.pumpAndSettle();
      expect(
        find.text(AppCopy.message(AppMessage.phraseInterrupted)),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Close').last);
      await tester.pumpAndSettle();
      expect(
        find.text(AppCopy.message(AppMessage.accountQrPresentationFailed)),
        findsOneWidget,
      );
      await tester.tap(find.byTooltip('Close').last);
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
      rig.app.recoveryMessage = AppMessage.phraseInterrupted;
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
      await tester.tap(find.byTooltip('Close').last);
      await tester.pumpAndSettle();
      expect(identifiers(), contains(VaultSemanticIds.screenHome));
      expect(identifiers(), contains(VaultSemanticIds.actionScanRequest));
    } finally {
      semantics.dispose();
    }
  });
  testWidgets(
    'Home event uses a one-time sheet and survives ordinary rebuilds until closed',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      rig.app.recoveryMessage = AppMessage.phraseInterrupted;
      await mount(tester, rig);
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(
        find.text(AppCopy.message(AppMessage.phraseInterrupted)),
        findsOneWidget,
      );
      final dial = find.bySemanticsIdentifier(
        VaultSemanticIds.actionScanRequest,
      );
      expect(dial.hitTestable(), findsNothing);
      await mount(tester, rig);
      expect(find.byType(BottomSheet), findsOneWidget);
      await tester.tap(find.byTooltip('Close').last);
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsNothing);
      expect(dial.hitTestable(), findsOneWidget);
      // The same event must not reappear after a new Home widget is mounted.
      await tester.pumpWidget(const SizedBox.shrink());
      await mount(tester, rig);
      expect(find.byType(BottomSheet), findsNothing);
      rig.app.recoveryMessage = null;
      rig.app.recoveryMessage = AppMessage.phraseInterrupted;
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
    expect(find.text('Open connection settings'), findsNothing);
    expect(
      find.textContaining('Connection settings could not be opened.'),
      findsNothing,
    );
    expect(find.text('Connect wallet').hitTestable(), findsOneWidget);
    expect(find.text('Check address').hitTestable(), findsOneWidget);
  });
  testWidgets('exposure action keeps its existing recovery destination', (
    tester,
  ) async {
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    rig.app.recoveryMessage = AppMessage.phraseScreenshotExposure;
    await mount(tester, rig);
    expect(find.byType(BottomSheet), findsOneWidget);
    await tester.tap(find.text('Recovery words may be exposed'));
    await tester.pumpAndSettle();
    expect(rig.app.stage, AppStage.recoveryGuide);
    expect(find.byType(BottomSheet), findsNothing);
    await rig.app.closeRecoveryGuide();
    await tester.pumpAndSettle();
    expect(rig.app.stage, AppStage.shell);
    expect(find.byType(BottomSheet), findsNothing);
  });
}
