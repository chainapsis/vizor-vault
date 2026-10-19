import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/shared_spend_service.dart';
import 'package:seal/data/vault_service.dart';
import 'package:seal/ui/app_controller.dart';
import 'package:seal/ui/request_controller.dart';
import 'package:seal/ui/seal_controller.dart';
import 'package:seal/ui/shared_request_controller.dart';
import 'package:seal/ui/shared_request_screen.dart';
import 'package:seal/ui/product_shell.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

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

final class _LifecycleRig {
  _LifecycleRig({bool canonicalRound = false})
    : request = RecordingSharedSpendService(canonicalRound: canonicalRound) {
    request.installChannel();
    app = AppController(
      signer,
      passphraseService: PassphraseFake(),
      vaultService: vault,
      accountService: account,
      phraseService: phrase,
      sharedSpendService: request,
      requestCameraService: RequestCamera(),
      addressService: address,
      addressCameraService: RequestCamera(),
    );
  }

  final signer = SealController(CustodyObservationNative());
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: 'android-strongbox',
  );
  final account = RecordingAccountService();
  final phrase = RecordingPhraseService();
  final address = RecordingAddressService();
  final RecordingSharedSpendService request;
  late final AppController app;

  Future<void> openAt(RequestPhase phase) async {
    await app.openRequestReview();
    expect(app.requests.phase, RequestPhase.scanning);
    if (phase == RequestPhase.scanning) return;

    final id = app.requests.operationId!;
    request.emitScanReady(id);
    await _settleUntil(() => app.requests.awaitingReview);
    if (phase == RequestPhase.verifying) return;
    request.emitReview(id);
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

  for (final scenario in [
    (phase: RequestPhase.scanning, state: AppLifecycleState.hidden),
    (phase: RequestPhase.verifying, state: AppLifecycleState.hidden),
    (phase: RequestPhase.reviewing, state: AppLifecycleState.inactive),
    (phase: RequestPhase.reviewing, state: AppLifecycleState.paused),
    (phase: RequestPhase.responded, state: AppLifecycleState.detached),
  ]) {
    test(
      '${scenario.phase.name} ${scenario.state.name} keeps the route owned until exact cleanup, then resumes Home',
      () async {
        final phase = scenario.phase;
        await rig.openAt(phase);
        final id = rig.app.requests.operationId!;
        final hiddenAcknowledgement = Completer<void>();
        rig.request.onAcknowledge = (_, _) => hiddenAcknowledgement.future;

        rig.app.onLifecycle(scenario.state);
        await _settle();

        expect(rig.app.stage, AppStage.requestReview);
        expect(rig.app.requests.phase, RequestPhase.closing);
        expect(rig.app.requests.hasOwner, isTrue);
        expect(rig.request.cancellations, [id]);
        if (phase == RequestPhase.verifying) {
          rig.request.emitReview(id);
          expect(rig.app.requests.review, isNull);
          expect(rig.app.requests.canApprove, isFalse);
        }
        expect(rig.request.acknowledgements, [
          (
            id: id,
            displayId: phase == RequestPhase.responded
                ? sharedSpendFixtureDisplayId
                : null,
          ),
        ]);

        rig.app.openAccountReveal();
        rig.app.openAddressCheck();
        await rig.app.openRequestReview();
        expect(rig.app.stage, AppStage.requestReview);
        expect(rig.request.starts, [id]);

        rig.app.onLifecycle(AppLifecycleState.resumed);
        await _settle();
        rig.app.openAccountReveal();
        rig.app.openAddressCheck();
        await rig.app.openRequestReview();
        expect(rig.app.stage, AppStage.requestReview);
        expect(rig.app.requests.hasOwner, isTrue);
        expect(rig.request.starts, [id]);

        hiddenAcknowledgement.complete();
        await _settleUntil(
          () => rig.app.stage == AppStage.shell && !rig.app.requests.hasOwner,
        );

        expect(rig.request.cancellations, [id]);
        expect(rig.app.section, AppSection.home);
        if (phase == RequestPhase.responded) {
          expect(rig.app.requests.hasUnconfirmedResponse, isTrue);
          expect(
            rig.app.requests.message,
            SharedRequestController.unconfirmedResponseMessage,
          );
        } else {
          expect(rig.app.requests.hasUnconfirmedResponse, isFalse);
        }
      },
    );
  }

  test('inactive review cleanup rejects a late review and returns Home after drain', () async {
    await rig.openAt(RequestPhase.verifying);
    final id = rig.app.requests.operationId!;
    final hiddenAcknowledgement = Completer<void>();
    rig.request.onAcknowledge = (_, _) => hiddenAcknowledgement.future;
    rig.app.onLifecycle(AppLifecycleState.inactive);
    await _settle();
    expect(rig.app.stage, AppStage.requestReview);
    expect(rig.app.requests.phase, RequestPhase.closing);
    rig.request.emitReview(id);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await _settle();
    expect(rig.app.stage, AppStage.requestReview);
    expect(rig.app.requests.review, isNull);
    expect(rig.app.requests.canApprove, isFalse);
    expect(rig.request.cancellations, [id]);
    expect(rig.request.acknowledgements, [(id: id, displayId: null)]);
    expect(rig.request.approvals, isEmpty);
    hiddenAcknowledgement.complete();
    await _settleUntil(
      () => rig.app.stage == AppStage.shell && !rig.app.requests.hasOwner,
    );
    expect(rig.app.stage, AppStage.shell);
    expect(rig.vault.inspections, 1);
  });

  testWidgets(
    'request close stays on its route through cleanup then shows Home without inventory',
    (tester) async {
      await rig.openAt(RequestPhase.scanning);
      final hiddenAcknowledgement = Completer<void>();
      rig.request.onAcknowledge = (_, _) => hiddenAcknowledgement.future;
      rig.vault.onInventory = () =>
          Future.error(const NativeFailure('vault_busy'));
      await tester.pumpWidget(
        MaterialApp(home: ProductShell(controller: rig.app)),
      );

      final closing = rig.app.closeRequestReview();
      await tester.pump();
      expect(rig.app.stage, AppStage.requestReview);
      expect(find.byType(SharedRequestScreen), findsOneWidget);
      expect(find.byType(StorageScreen), findsNothing);

      hiddenAcknowledgement.complete();
      await closing;
      await tester.pumpAndSettle();
      expect(rig.app.stage, AppStage.shell);
      expect(find.byType(HomeScreen), findsOneWidget);
      expect(find.byType(StorageScreen), findsNothing);
      expect(rig.vault.inspections, 1);
    },
  );

  test(
    'background cleanup failure blocks storage instead of returning Home',
    () async {
      await rig.openAt(RequestPhase.scanning);
      final id = rig.app.requests.operationId!;
      rig.request.onAcknowledge = (_, _) async {
        throw StateError('cleanup failed');
      };

      rig.app.onLifecycle(AppLifecycleState.hidden);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await _settleUntil(() => rig.app.stage == AppStage.storageBlocked);

      expect(rig.app.requests.hasOwner, isFalse);
      expect(rig.app.requests.hasCleanupFault, isTrue);
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.request.cancellations, [id]);
      expect(rig.request.acknowledgements, [(id: id, displayId: null)]);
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
    expect(rig.request.acknowledgements, isEmpty);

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

  test('another custody route terminally retires a concealed round', () async {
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
    expect(rig.app.requests.hasOwner, isTrue);
    expect(
      rig.vault.inspections,
      1,
      reason: 'protected read verification waits for the retained native owner',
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

  test('Back hides a canonical response without retiring its owner', () async {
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

    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.requests.phase, RequestPhase.idle);
    expect(rig.app.requests.hasOwner, isTrue);
    expect(rig.app.requests.hasUnconfirmedResponse, isTrue);
    expect(rig.request.concealedResponses, [
      (id: id, displayId: sharedSpendFixtureDisplayId),
    ]);
    expect(rig.request.terminated, isEmpty);
  });
}
