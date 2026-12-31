import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/features/scanning/screens/unified_scan_screen.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/widgets/vault_result.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/wallet_context.dart';
import 'package:vizor_vault/features/settings/native/auto_lock_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/app/product_shell.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';
import 'account_name_app_controller_test.dart'
    show RecordingAccountDisplayNameStore;

import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

Future<void> _settle() async {
  await Future<void>.delayed(Duration.zero);
  await Future<void>.delayed(Duration.zero);
}

Future<void> _settleUntil(bool Function() condition) async {
  for (var attempt = 0; attempt < 100 && !condition(); attempt++) {
    await _settle();
  }
  expect(condition(), isTrue);
}

VaultInventory _lockedInventory() => VaultInventory.fromNative({
  'version': 1,
  'state': VaultState.locked.name,
  'profile': 'android-strongbox',
  'recoveryEligible': true,
});

final class _LifecycleRig {
  _LifecycleRig({
    bool canonicalRound = false,
    bool remainingRounds = false,
    AccountDisplayNameClient? names,
  }) {
    late final RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: canonicalRound,
      roundReviewBuilder: remainingRounds
          ? (id) => {...service.defaultRoundReview(id)}
          : null,
    );
    request = service;
    request.installChannel();
    app = AppController(
      signer,
      accountDisplayNameStore: names,
      passphraseService: passphrase,
      vaultService: vault,

      accountService: account,
      sharedSpendService: request,
      requestCameraService: RequestCamera(),
      addressService: address,
      addressCameraService: RequestCamera(),

      waitForHiddenFrame: () => onHiddenFrame?.call() ?? Future<void>.value(),
    );
  }

  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: 'android-strongbox',
  );
  final account = RecordingAccountService();
  final address = RecordingAddressService();
  late final walletSelections = vault.sessions;
  late final passphrase = PassphraseFake(sessions: vault.sessions);
  late final RecordingSharedSpendService request;
  Future<void> Function()? onHiddenFrame;
  late final AppController app;

  Future<void> openAt(RequestPhase phase) async {
    await app.openRequestReview();
    expect(app.requests.phase, RequestPhase.scanning);
    if (phase == RequestPhase.scanning) return;

    final id = app.requests.operationId!;
    request.emitScanReady(id);
    if (phase == RequestPhase.verifying) {
      await _settleUntil(() => app.requests.awaitingReview);
      return;
    }
    if (request.canonicalRound) {
      await _settleUntil(() => app.requests.phase == RequestPhase.reviewing);
    } else {
      await _settleUntil(() => app.requests.awaitingReview);
      await request.emitReview(id);
    }
    expect(app.requests.phase, RequestPhase.reviewing);
    if (phase == RequestPhase.reviewing) return;

    await app.requests.approve();
    expect(app.requests.phase, RequestPhase.responded);
  }

  Future<void> dispose() async {
    await app.requests.close();
    await app.addresses.close();
    app.dispose();
    signer.dispose();
    await account.privacy.close();
    await address.privacy.close();
    await request.dispose();
    await walletSelections.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _LifecycleRig rig;

  setUp(() async {
    rig = _LifecycleRig();
    await rig.app.refreshInventory();
    expect(rig.app.stage, AppStage.shell);
  });

  tearDown(() => rig.dispose());

  for (final phase in [
    RequestPhase.scanning,
    RequestPhase.verifying,
    RequestPhase.reviewing,
    RequestPhase.responded,
  ]) {
    testWidgets('Android Back cancels only a simple scan at $phase', (
      tester,
    ) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(390, 844);
      addTearDown(tester.view.reset);
      await tester.runAsync(() => rig.openAt(phase));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(
            controller: rig.app,
            cameraBuilder: (_, _) => const SizedBox.expand(),
          ),
        ),
      );
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      final id = rig.app.requests.operationId;
      await tester.binding.handlePopRoute();
      if (phase == RequestPhase.scanning) {
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.shell);
        expect(rig.request.terminated, [id]);
      } else {
        await tester.pump(const Duration(milliseconds: 500));
        expect(rig.app.requests.operationId, id);
        expect(rig.app.requests.phase, phase);
        expect(rig.request.terminated, isEmpty);
      }
    });
  }

  for (final phase in [
    RequestPhase.scanning,
    RequestPhase.verifying,
    RequestPhase.reviewing,
  ]) {
    testWidgets(
      '$phase blocks system and edge back but still allows explicit exit',
      (tester) async {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(375, 812);
        addTearDown(tester.view.reset);
        await tester.runAsync(() => rig.openAt(phase));
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ProductShell(
              controller: rig.app,
              cameraBuilder: (_, _) => const SizedBox.expand(),
            ),
          ),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        final screen = phase == RequestPhase.reviewing
            ? find.byType(SharedRequestScreen)
            : find.byType(UnifiedScanScreen);
        expect(
          find.descendant(
            of: screen,
            matching: find.byWidgetPredicate((w) => w is PopScope && !w.canPop),
          ),
          findsWidgets,
        );
        final id = rig.app.requests.operationId;
        await tester.binding.handlePopRoute();
        await tester.pump();
        await tester.dragFrom(const Offset(6, 300), const Offset(240, 0));
        await tester.pump(const Duration(milliseconds: 300));
        expect(rig.app.requests.operationId, id);
        expect(rig.app.requests.phase, phase);
        expect(rig.request.terminated, isEmpty);
        if (phase == RequestPhase.reviewing) {
          final details = vaultControl(
            VaultSemanticIds.reviewTransactionDetails,
          );
          await tester.ensureVisible(details);
          await tester.pumpAndSettle();
          await tester.tap(details);
          await tester.pumpAndSettle();
          expect(find.byType(PaymentDetailsScreen), findsOneWidget);
          await tester.dragFrom(const Offset(6, 300), const Offset(240, 0));
          await tester.pumpAndSettle();
          expect(find.byType(PaymentDetailsScreen), findsNothing);
          expect(rig.app.requests.operationId, id);
        }
        await tester.tap(vaultControl(VaultSemanticIds.requestCancel));
        await tester.pumpAndSettle();
        expect(rig.app.stage, AppStage.shell);
        expect(rig.request.terminated, [id]);
      },
    );
  }

  test(
    'signing OS sheet restores the name after exact request cleanup',
    () async {
      await rig.dispose();
      final names = RecordingAccountDisplayNameStore()
        ..stored = AccountDisplayName.fromLocalInput('Custom');
      rig = _LifecycleRig(names: names);
      await rig.app.refreshInventory();
      expect(rig.app.signingAccountLabel, 'Custom');
      await rig.openAt(RequestPhase.reviewing);
      final released = Completer<void>();
      rig.request.onFinish = (id, binding) async {
        await released.future;
        return rig.request.response(id, binding);
      };
      final approval = rig.app.requests.approve();
      await _settle();
      final reads = names.loads;
      rig.app.onLifecycle(AppLifecycleState.inactive);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await _settle();
      expect(rig.app.stage, AppStage.requestReview);
      expect(
        names.loads,
        reads,
        reason: 'Do not reload through a live request',
      );
      released.complete();
      await approval;
      await rig.app.closeRequestReview();
      await _settleUntil(() => rig.app.accountNameAvailable);
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.signingAccountLabel, 'Custom');
      expect(names.loads, reads + 1);
    },
  );

  test('background during request close reloads the name at route exit, not on a later transient resume', () async {
    await rig.dispose();
    final names = RecordingAccountDisplayNameStore()
      ..stored = AccountDisplayName.fromLocalInput('Custom');
    rig = _LifecycleRig(names: names);
    await rig.app.refreshInventory();
    expect(rig.app.signingAccountLabel, 'Custom');
    await rig.openAt(RequestPhase.reviewing);
    final hiddenFrame = Completer<void>();
    rig.onHiddenFrame = () => hiddenFrame.future;
    final inspections = rig.vault.inspections;

    // An explicit exit already in flight must still complete during grace.
    unawaited(rig.app.closeRequestReview());
    rig.app.onLifecycle(AppLifecycleState.hidden);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await _settle();
    expect(rig.app.stage, AppStage.requestReview);
    expect(rig.app.accountNameAvailable, isFalse);
    expect(rig.vault.inspections, inspections);

    hiddenFrame.complete();
    await _settleUntil(
      () => rig.app.stage == AppStage.shell && !rig.app.requests.hasOwner,
    );
    await _settleUntil(() => rig.app.accountNameAvailable);
    expect(rig.app.signingAccountLabel, 'Custom');
    expect(rig.vault.inspections, inspections + 1);

    // The deferred observation is spent: a later native prompt's transient
    // resume does not replay it.
    rig.app.onLifecycle(AppLifecycleState.inactive);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await _settle();
    expect(rig.vault.inspections, inspections + 1);
  });

  for (final scenario in [
    (phase: RequestPhase.scanning, state: AppLifecycleState.hidden),
    (phase: RequestPhase.verifying, state: AppLifecycleState.hidden),
    (phase: RequestPhase.reviewing, state: AppLifecycleState.paused),
    (phase: RequestPhase.responded, state: AppLifecycleState.detached),
  ]) {
    test(
      '${scenario.phase.name} ${scenario.state.name} retires identity before exact cleanup, then opens fresh Home',
      () async {
        final phase = scenario.phase;
        await rig.openAt(phase);
        final id = rig.app.requests.operationId!;
        final hiddenFrame = Completer<void>();
        rig.onHiddenFrame = () => hiddenFrame.future;
        rig.vault.onEntry = () async => VaultEntryOpened(_lockedInventory());

        rig.walletSelections.retire(1);
        rig.app.onLifecycle(scenario.state);
        await _settle();

        expect(rig.app.stage, AppStage.loading);
        expect(rig.app.hasLockedVault, isFalse);
        expect(rig.app.homeAccountLabel, isNull);
        expect(rig.app.requests.phase, RequestPhase.closing);
        expect(rig.app.requests.hasOwner, isTrue);
        expect(rig.request.terminated, [id]);
        expect(rig.request.cancellations, isEmpty);
        if (phase == RequestPhase.verifying) {
          await rig.request.emitReview(id);
          expect(rig.app.requests.review, isNull);
          expect(rig.app.requests.canApprove, isFalse);
        }
        expect(
          rig.request.channelCalls.map((call) => call.method),
          isNot(contains('acknowledgeSharedSpendHidden')),
        );

        rig.app.openAccountReveal();
        rig.app.openAddressCheck();
        await rig.app.openRequestReview();
        expect(rig.app.stage, AppStage.loading);
        expect(rig.request.starts, [id]);
        expect(
          rig.vault.walletLocks,
          0,
          reason: 'No wallet owner may open before child cleanup drains',
        );

        rig.app.onLifecycle(AppLifecycleState.resumed);
        await _settle();
        rig.app.openAccountReveal();
        rig.app.openAddressCheck();
        await rig.app.openRequestReview();
        expect(rig.app.stage, AppStage.loading);
        expect(rig.app.requests.hasOwner, isTrue);
        expect(rig.request.starts, [id]);
        expect(rig.vault.walletLocks, 0);

        hiddenFrame.complete();
        await _settleUntil(
          () => rig.app.stage == AppStage.shell && !rig.app.requests.hasOwner,
        );

        expect(rig.request.terminated, [id]);
        expect(rig.app.section, AppSection.home);
        expect(rig.vault.walletLocks, 0);
        expect(rig.vault.authenticatedInspections, 2);
        expect(
          rig.app.requests.hasUnconfirmedResponse,
          isFalse,
          reason: 'The newly opened wallet cannot inherit old round notices',
        );
        expect(rig.app.requests.message, isNull);
      },
    );
  }

  for (final phase in [RequestPhase.reviewing, RequestPhase.responded]) {
    final display = phase == RequestPhase.reviewing
        ? 'review'
        : 'signed response';
    test(
      'passphrase-account wallet closes its $display on background during grace and resumes at the base vault',
      () async {
        final app = rig.app;
        app.autoLock.delay = AutoLockDelay.thirtySeconds;
        await app.openPassphraseWallet();
        await rig.openAt(phase);
        final requests = app.requests;
        final id = requests.operationId!;
        final source = requests.responseSource;
        expect(app.hasPassphraseWallet, isTrue);
        app.onLifecycle(AppLifecycleState.inactive);
        expect(requests.phase, phase);
        expect(requests.canRetainDisplay, isTrue);
        if (phase == RequestPhase.responded) {
          expect(requests.response, isNotNull);
          expect(source?.isClosed, isFalse);
        }

        app.onLifecycle(AppLifecycleState.hidden);
        // The display must close before native publishes the base selection.
        expect(requests.review, isNull);
        expect(requests.response, isNull);
        expect(requests.responseSource, isNull);
        if (source != null) expect(source.isClosed, isTrue);
        app.onLifecycle(AppLifecycleState.paused);
        await _settleUntil(() => !requests.hasOwner);
        expect(rig.request.terminated, [id]);

        rig.walletSelections.openBase();
        app.onLifecycle(AppLifecycleState.resumed);
        await _settleUntil(
          () => app.stage == AppStage.shell && app.hasViewingContext,
        );
        expect(app.section, AppSection.home);
        expect(app.sessionProjection.context.kind, WalletContextKind.base);
        expect(app.hasPassphraseWallet, isFalse);
        expect(requests.hasOwner, isFalse);
        expect(requests.canRedisplayResponse, isFalse);
      },
    );

    test(
      'grace-period background preserves the same ${phase.name} until native lock',
      () async {
        await rig.openAt(phase);
        final requests = rig.app.requests;
        final id = requests.operationId!;
        final review = requests.review;
        final response = requests.response;
        final approvals = rig.request.approvals.length;
        rig.app.onLifecycle(AppLifecycleState.hidden);
        rig.app.onLifecycle(AppLifecycleState.paused);
        await _settle();
        expect(requests.covered, isTrue);
        expect(requests.canApprove, isFalse);
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await _settle();
        expect(rig.app.stage, AppStage.requestReview);
        expect(requests.operationId, id);
        expect(requests.review, same(review));
        expect(requests.response, same(response));
        expect(requests.canApprove, phase == RequestPhase.reviewing);
        expect(rig.request.approvals, hasLength(approvals));
        expect(rig.request.terminated, isEmpty);

        rig.app.onLifecycle(AppLifecycleState.paused);
        rig.walletSelections.retire(1);
        await _settleUntil(() => !requests.hasOwner);
        expect(requests.review, isNull);
        expect(requests.response, isNull);
        expect(rig.request.terminated, [id]);
      },
    );
  }

  test('only the pending approval can adopt a signing receipt', () async {
    await rig.openAt(RequestPhase.reviewing);
    final app = rig.app;
    const receipt = CredentialResult(
      CredentialOutcome.completed,
      null,
      false,
      null,
    );
    final before = app.credentialContext(CredentialFlow.signing);
    rig.request.onFinish = (_, _) async =>
        throw const NativeFailure('cancelled');
    final first = app.requests.approve();
    final cancelled = app.credentialContext(CredentialFlow.signing);
    await first;
    expect(app.requests.canApprove, isTrue);

    final retry = app.requests.approve();
    final current = app.credentialContext(CredentialFlow.signing);
    expect(cancelled.accept!(receipt), isFalse);
    expect(before.accept!(receipt), isFalse);
    expect(
      app.credentialContext(CredentialFlow.account).accept!(receipt),
      isFalse,
    );
    expect(current.accept!(receipt), isTrue);
    final closing = app.closeRequestReview();
    expect(current.accept!(receipt), isFalse);
    await retry;
    await closing;
    expect(app.requests.response, isNull);
  });

  test(
    'a late review cannot replace the next scan on the same route',
    () async {
      await rig.openAt(RequestPhase.verifying);
      final app = rig.app;
      final first = app.requests.operationId!;
      await _settleUntil(
        () => rig.request.roundScanAcknowledgements.contains(first),
      );
      rig.request.emitError(first, 'invalid_input');
      await _settleUntil(() => app.requests.canStart);
      await app.retryRequestScan();
      final second = app.requests.operationId!;
      expect(second, isNot(first));
      await rig.request.emitReview(first);
      await _settle();
      expect(app.requests.operationId, second);
      expect(app.requests.phase, RequestPhase.scanning);
      expect(app.requests.review, isNull);
      expect(app.requests.canApprove, isFalse);
      await app.closeRequestReview();
      expect(app.canManageWallet, isTrue);
    },
  );

  test(
    'inactive verifying retains the route and accepts its exact late review',
    () async {
      await rig.openAt(RequestPhase.verifying);
      final id = rig.app.requests.operationId!;
      rig.app.onLifecycle(AppLifecycleState.inactive);
      await _settle();
      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.app.requests.phase, RequestPhase.verifying);
      expect(rig.app.requests.covered, isTrue);
      await rig.request.emitReview(id);
      await _settle();
      expect(rig.app.requests.phase, RequestPhase.verifying);
      expect(rig.app.requests.review, isNull);
      expect(rig.app.requests.canApprove, isFalse);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await _settle();
      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.app.requests.review, isNotNull);
      expect(rig.app.requests.canApprove, isTrue);
      expect(rig.request.terminated, isEmpty);
      expect(rig.request.cancellations, isEmpty);
      expect(
        rig.request.channelCalls.map((call) => call.method),
        isNot(contains('acknowledgeSharedSpendHidden')),
      );
      expect(rig.request.approvals, isEmpty);
      expect(rig.vault.inspections, 1);
    },
  );

  for (final (code, variant, retryId) in [
    ('native', VaultResultVariant.retry, VaultSemanticIds.actionRetry),
    (
      'expired',
      VaultResultVariant.retry,
      VaultSemanticIds.actionScanNewRequest,
    ),
    ('signing_failed', VaultResultVariant.closeOnly, null),
  ]) {
    testWidgets('request error keeps $code actions in one pane', (
      tester,
    ) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(864, 800)
        ..displayFeatures = const [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 24, 800),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
      addTearDown(tester.view.reset);
      final service = rig.request;
      service.onStart = (_) async => throw NativeFailure(code);
      await rig.app.openRequestReview();
      expect(rig.app.stage, AppStage.requestReview);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      final result = tester.widget<VaultResult>(find.byType(VaultResult));
      expect(result.variant, variant);
      expect(result.handlesSystemBack, isFalse);
      final close = vaultControl(VaultSemanticIds.actionCloseRequest);
      for (final target in [
        find.text(result.title),
        if (result.detail.isNotEmpty) find.text(result.detail),
        close,
        if (retryId != null) vaultControl(retryId),
      ]) {
        final rect = tester.getRect(target);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(420));
      }
      for (final id in [
        VaultSemanticIds.actionRetry,
        VaultSemanticIds.actionScanNewRequest,
      ]) {
        expect(vaultControl(id), id == retryId ? findsOneWidget : findsNothing);
      }
      if (code == 'native') {
        final support = vaultControl(VaultSemanticIds.reviewSupportDetails);
        expect(tester.getRect(support).right, lessThanOrEqualTo(420));
        await tester.tap(support);
        await tester.pumpAndSettle();
        expect(find.textContaining('Network: '), findsOneWidget);
        await tester.tap(support);
        await tester.pumpAndSettle();
        expect(close.hitTestable(), findsOneWidget);
      }
      if (retryId != null) {
        await tester.tap(vaultControl(retryId));
        await tester.pumpAndSettle();
      }
      expect(service.starts, hasLength(retryId == null ? 1 : 2));
      if (code == 'native') {
        await tester.binding.handlePopRoute();
      } else {
        await tester.tap(close);
      }
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.shell);
      expect(service.approvals, isEmpty);
    });
  }

  testWidgets(
    'request close stays on its route through cleanup then shows Home without inventory',
    (tester) async {
      await rig.openAt(RequestPhase.scanning);
      final hiddenFrame = Completer<void>();
      rig.onHiddenFrame = () => hiddenFrame.future;
      rig.vault.onInventory = () =>
          Future.error(const NativeFailure('vault_busy'));
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );

      final closing = rig.app.closeRequestReview();
      await tester.pump();
      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.request.terminated, hasLength(1));
      expect(find.byType(SharedRequestScreen), findsOneWidget);
      expect(find.byType(StorageScreen), findsNothing);

      hiddenFrame.complete();
      await closing;
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.shell);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(StorageScreen), findsNothing);
      expect(rig.vault.inspections, 1);
    },
  );

  test(
    'Back terminally retires a request while camera startup is pending',
    () async {
      final openingReply = Completer<SharedSpendScanSession>();
      rig.request.onStart = (_) => openingReply.future;
      final opening = rig.app.openRequestReview();
      await _settle();
      final id = rig.request.starts.single;
      final hiddenFrame = Completer<void>();
      rig.onHiddenFrame = () => hiddenFrame.future;

      final closing = rig.app.closeRequestReview();
      await _settle();
      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.request.terminated, [id]);
      expect(rig.request.cancellations, isEmpty);
      expect(
        rig.request.channelCalls.map((call) => call.method),
        isNot(contains('acknowledgeSharedSpendHidden')),
      );

      hiddenFrame.complete();
      await closing;
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.requests.hasOwner, isFalse);

      openingReply.complete(await rig.request.session(id));
      await opening;
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.requests.hasOwner, isFalse);
    },
  );

  testWidgets(
    'blocked storage keeps cleanup guidance and recovery in one pane',
    (tester) async {
      tester.view
        ..devicePixelRatio = 1
        ..physicalSize = const Size(864, 800)
        ..displayFeatures = const [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 24, 800),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
      addTearDown(tester.view.reset);
      rig.request.onCancel = (_) async => throw const NativeFailure('storage');
      await rig.openAt(RequestPhase.scanning);
      await rig.app.requests.close();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.requests.hasCleanupFault, isTrue);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: rig.app),
        ),
      );
      await tester.pumpAndSettle();
      final problem = rig.app.storageProblem;
      final recovery = find.text('Review recovery steps');
      for (final target in [
        find.text(problem.title),
        find.text(problem.description),
        find.byKey(const ValueKey('storage-primary-action-dock')),
      ]) {
        final rect = tester.getRect(target);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(420));
      }
      expect(find.text('Check again'), findsNothing);
      expect(find.text('Details for support'), findsNothing);
      await tester.tap(recovery);
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.recoveryGuide);
      expect(rig.app.guideFromStorage, isTrue);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(recovery.hitTestable(), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.request.starts, hasLength(1));
    },
  );

  test(
    'background cleanup failure blocks storage instead of returning Home',
    () async {
      await rig.openAt(RequestPhase.scanning);
      final id = rig.app.requests.operationId!;
      rig.onHiddenFrame = () async {
        throw StateError('cleanup failed');
      };

      rig.walletSelections.retire(1);
      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await _settleUntil(() => rig.app.stage == AppStage.storageBlocked);

      expect(rig.app.requests.hasOwner, isFalse);
      expect(rig.app.requests.hasCleanupFault, isTrue);
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.request.terminated, [id]);
      expect(rig.request.cancellations, isEmpty);
      expect(
        rig.request.channelCalls.map((call) => call.method),
        isNot(contains('acknowledgeSharedSpendHidden')),
      );
    },
  );

  test('inactive camera startup retains its owner and route', () async {
    final openingReply = Completer<SharedSpendScanSession>();
    rig.request.onStart = (_) => openingReply.future;
    final opening = rig.app.openRequestReview();
    await _settle();
    final id = rig.request.starts.single;

    expect(rig.app.requests.phase, RequestPhase.authenticating);
    rig.app.onLifecycle(AppLifecycleState.inactive);
    await _settle();

    expect(rig.app.stage, AppStage.requestReview);
    expect(rig.app.requests.hasOwner, isTrue);
    expect(rig.app.requests.covered, isTrue);
    expect(rig.request.cancellations, isEmpty);
    expect(
      rig.request.channelCalls.map((call) => call.method),
      isNot(contains('acknowledgeSharedSpendHidden')),
    );

    final session = await rig.request.session(id);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    openingReply.complete(session);
    await opening;

    expect(rig.app.stage, AppStage.requestReview);
    expect(rig.app.requests.phase, RequestPhase.scanning);
    expect(rig.app.requests.operationId, id);
    expect(rig.request.starts, [id]);
    expect(rig.request.cancellations, isEmpty);
    expect(rig.vault.inspections, 1);
  });

  test(
    'confirmed Return survives focus loss while a signing owner retires',
    () async {
      final app = rig.app;
      await app.openPassphraseWallet();
      await app.requests.start();
      final id = app.requests.operationId;
      expect(app.stage, AppStage.shell);
      expect(app.requests.hasOwner, isTrue);
      expect(app.canManagePassphraseWallet, isTrue);

      final retired = Completer<void>();
      rig.request.onTerminate = (_) => retired.future;
      // Native admits a close only in the foreground.
      rig.passphrase.onClose = () async {
        if (!app.isActive) throw const NativeFailure('vault_inactive');
      };
      final returning = app.closePassphraseWallet();
      await _settle();
      expect(rig.request.terminated, [id]);
      expect(rig.passphrase.closures, isEmpty);

      // Dismissing the confirmation can briefly take focus from the app.
      app.onLifecycle(AppLifecycleState.inactive);
      retired.complete();
      await _settleUntil(() => !app.requests.hasOwner);
      await _settle();
      expect(rig.passphrase.closures, isEmpty);
      expect(app.hasPassphraseWallet, isTrue);
      app.onLifecycle(AppLifecycleState.resumed);
      await returning;

      expect(rig.passphrase.closures, hasLength(1));
      expect(app.hasPassphraseWallet, isFalse);
      expect(app.sessionProjection.context.kind, WalletContextKind.base);
      expect(app.requests.hasOwner, isFalse);
      expect(app.passphraseMessage, isNull);
      expect(app.stage, AppStage.shell);
      expect(app.busy, isFalse);
    },
  );

  test('opening a passphrase account still needs focus after a signing owner retires', () async {
    final app = rig.app;
    await app.requests.start();
    final retired = Completer<void>();
    rig.request.onTerminate = (_) => retired.future;
    final opening = app.openPassphraseWallet();
    await _settle();
    expect(rig.request.terminated, hasLength(1));

    app.onLifecycle(AppLifecycleState.inactive);
    retired.complete();
    await _settle();
    app.onLifecycle(AppLifecycleState.resumed);
    await opening;

    expect(rig.passphrase.launches, isEmpty);
    expect(app.hasPassphraseWallet, isFalse);
    expect(app.passphraseMessage, isNull);
    expect(app.requests.hasOwner, isFalse);
    expect(app.busy, isFalse);
    expect(app.canManagePassphraseWallet, isTrue);
  });

  test('Done retires the round before another custody route opens', () async {
    await rig.dispose();
    rig = _LifecycleRig(canonicalRound: true);
    await rig.app.refreshInventory();

    await rig.app.openRequestReview();
    final id = rig.app.requests.operationId!;
    rig.request.emitScanReady(id);
    await _settleUntil(() => rig.app.requests.phase == RequestPhase.reviewing);
    await rig.app.requests.approve();
    await rig.app.hideRequestResponse();

    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.requests.hasOwner, isFalse);
    expect(
      rig.vault.inspections,
      2,
      reason: 'terminal exit drains the protected-read observation',
    );
    rig.app.openAccountReveal();
    await _settleUntil(() => rig.app.stage == AppStage.accountReveal);

    expect(rig.request.terminated, [id]);
    expect(rig.app.requests.hasOwner, isFalse);
    expect(
      rig.vault.inspections,
      2,
      reason: 'the exact retirement drains one coalesced protected-read observation',
    );
  });

  test(
    'Done waits for exact termination and the hidden-frame barrier',
    () async {
      await rig.dispose();
      rig = _LifecycleRig(canonicalRound: true);
      await rig.app.refreshInventory();
      await rig.app.openRequestReview();
      final id = rig.app.requests.operationId!;
      rig.request.emitScanReady(id);
      await _settleUntil(
        () => rig.app.requests.phase == RequestPhase.reviewing,
      );
      await rig.app.requests.approve();

      final terminateBarrier = Completer<void>();
      final hiddenEntered = Completer<void>();
      final hiddenBarrier = Completer<void>();
      rig.request.onTerminate = (_) => terminateBarrier.future;
      rig.onHiddenFrame = () async {
        hiddenEntered.complete();
        await hiddenBarrier.future;
      };

      final exiting = rig.app.hideRequestResponse();
      await _settle();
      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.request.terminated, [id]);
      expect(rig.request.concealedResponses, [
        (id: id, displayId: sharedSpendFixtureDisplayId),
      ]);

      terminateBarrier.complete();
      await hiddenEntered.future;
      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.app.requests.hasOwner, isTrue);

      hiddenBarrier.complete();
      await exiting;
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.requests.hasOwner, isFalse);
      expect(rig.app.hasLockedVault, isTrue);
      expect(rig.app.hasViewingContext, isTrue);
      expect(rig.app.canSwitchNetwork, isTrue);
    },
  );

  test('actual native retirement clears old remaining-round notice after fresh Lock', () async {
    await rig.dispose();
    rig = _LifecycleRig(canonicalRound: true, remainingRounds: true);
    await rig.app.refreshInventory();
    await rig.openAt(RequestPhase.responded);
    rig.vault.onEntry = () async => VaultEntryOpened(_lockedInventory());
    expect(rig.app.requests.response, isNotNull);

    rig.app.onLifecycle(AppLifecycleState.resumed);
    rig.app.onLifecycle(AppLifecycleState.inactive);
    expect(rig.app.requests.hasOwner, isTrue);
    expect(rig.app.recoveryMessage, isNull);

    rig.walletSelections.retire(1);
    rig.app.onLifecycle(AppLifecycleState.hidden);
    rig.app.onLifecycle(AppLifecycleState.paused);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await _settleUntil(() => rig.app.stage == AppStage.shell);

    expect(rig.app.recoveryMessage, isNull);
    expect(rig.app.requests.hasOwner, isFalse);
    expect(rig.vault.walletLocks, 0);
    expect(rig.vault.authenticatedInspections, 2);
  });

  test(
    'credential-style inactive-resumed transition keeps remaining rounds',
    () async {
      await rig.dispose();
      rig = _LifecycleRig(canonicalRound: true, remainingRounds: true);
      await rig.app.refreshInventory();
      await rig.openAt(RequestPhase.responded);

      rig.app.onLifecycle(AppLifecycleState.inactive);
      expect(rig.app.requests.hasOwner, isTrue);
      expect(rig.app.recoveryMessage, isNull);

      rig.app.onLifecycle(AppLifecycleState.resumed);
      await _settle();

      expect(rig.app.stage, AppStage.requestReview);
      expect(rig.app.requests.hasOwner, isTrue);
      expect(rig.app.requests.response, isNotNull);
      expect(rig.app.recoveryMessage, isNull);
    },
  );

  for (final interruption in ['active', 'inactive', 'background']) {
    test(
      'Done drains concealment and closes without scanning through $interruption',
      () async {
        await rig.dispose();
        rig = _LifecycleRig(canonicalRound: true, remainingRounds: true);
        await rig.app.refreshInventory();
        await rig.openAt(RequestPhase.responded);
        final id = rig.app.requests.operationId!;
        expect(rig.app.requests.response, isNotNull);
        final approvals = rig.request.approvals.length;
        final reads = rig.app.requests.protectedReadSerial;

        final concealEntered = Completer<void>();
        final frameDrained = Completer<void>();
        rig.request.transformReply = (method, reply) {
          if (method != 'concealSharedSpendResponse') return reply;
          concealEntered.complete();
          return frameDrained.future.then((_) => reply);
        };
        if (interruption == 'background') {
          // Actual native termination must join the same in-flight frame.
          rig.request.onTerminate = (_) => frameDrained.future;
          rig.vault.onEntry = () async => VaultEntryOpened(_lockedInventory());
        }

        final continuing = rig.app.completeRequestResponse();
        await concealEntered.future;
        expect(rig.request.starts, [id]);
        expect(rig.request.concealedResponses, [
          (id: id, displayId: sharedSpendFixtureDisplayId),
        ]);
        if (interruption == 'inactive') {
          rig.app.onLifecycle(AppLifecycleState.inactive);
        } else if (interruption == 'background') {
          rig.walletSelections.retire(1);
          rig.app.onLifecycle(AppLifecycleState.hidden);
          rig.app.onLifecycle(AppLifecycleState.paused);
        }
        if (interruption != 'active') {
          expect(rig.app.requests.covered, isTrue);
        }
        expect(rig.app.requests.response, isNull);
        expect(rig.app.requests.responseSource, isNull);
        expect(rig.app.requests.hasOwner, isTrue);

        frameDrained.complete();
        await _settle();
        if (interruption != 'active') {
          rig.app.onLifecycle(AppLifecycleState.resumed);
        }
        await continuing;
        await _settle();

        await _settleUntil(() => rig.app.stage == AppStage.shell);
        expect(rig.request.starts, [id]);
        expect(rig.app.requests.hasOwner, isFalse);
        expect(rig.app.requests.response, isNull);
        expect(rig.app.requests.canRedisplayResponse, isFalse);
        expect(rig.request.terminated, [id]);
        expect(rig.request.approvals, hasLength(approvals));
        expect(rig.app.requests.protectedReadSerial, reads);
        final acknowledgements = List<String>.of(
          rig.request.roundScanAcknowledgements,
        );
        rig.request.emitScanReady(id);
        rig.request.emitProgress(
          id,
          uniqueFragments: 100,
          expectedFragments: 101,
        );
        await _settle();
        expect(rig.app.requests.response, isNull);
        expect(rig.app.requests.hasOwner, isFalse);
        expect(rig.request.roundScanAcknowledgements, acknowledgements);
        expect(rig.request.starts, [id]);
      },
    );
  }

  test('Back preserves a canonical response until explicit Done', () async {
    await rig.dispose();
    rig = _LifecycleRig(canonicalRound: true);
    await rig.app.refreshInventory();

    await rig.app.openRequestReview();
    final id = rig.app.requests.operationId!;
    rig.request.emitScanReady(id);
    await _settleUntil(() => rig.app.requests.phase == RequestPhase.reviewing);
    await rig.app.requests.approve();
    expect(rig.app.requests.phase, RequestPhase.responded);

    await rig.app.goBack();

    expect(rig.app.stage, AppStage.requestReview);
    expect(rig.app.requests.phase, RequestPhase.responded);
    expect(rig.app.requests.hasOwner, isTrue);
    expect(rig.app.requests.hasUnconfirmedResponse, isFalse);
    expect(rig.request.concealedResponses, isEmpty);
    expect(rig.request.terminated, isEmpty);

    await rig.app.completeRequestResponse();

    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.requests.phase, RequestPhase.idle);
    expect(rig.app.requests.hasOwner, isFalse);
    expect(rig.request.concealedResponses, [
      (id: id, displayId: sharedSpendFixtureDisplayId),
    ]);
    expect(rig.request.terminated, [id]);
    expect(rig.app.recoveryMessage, isNull);
    expect(rig.app.pendingHomeAttention, isNull);
    expect(rig.app.hasLockedVault, isTrue);
    expect(rig.app.hasViewingContext, isTrue);
    expect(rig.app.canSwitchNetwork, isTrue);
  });
}
