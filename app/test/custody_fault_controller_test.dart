import 'package:vizor_vault/core/copy/app_messages.dart';

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/address_check/native/address_check_client.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/native_support_diagnostic.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';

import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

class FaultRig {
  FaultRig() {
    request.installChannel();
    app = AppController(
      signer,
      passphraseService: PassphraseFake(sessions: vault.sessions),
      vaultService: vault,

      phraseService: phrase,
      accountService: account,
      addressService: address,
      addressCameraService: RequestCamera(),
      sharedSpendService: request,
      requestCameraService: RequestCamera(),
      waitForHiddenFrame: () => onHiddenFrame?.call() ?? Future<void>.value(),
    );
  }

  final signer = VaultController(CustodyObservationNative());
  final vault = MemoryVaultService(
    state: VaultState.locked,
    profile: 'android-strongbox',
  );
  final phrase = RecordingPhraseService();
  final account = RecordingAccountService();
  final address = RecordingAddressService();
  final request = RecordingSharedSpendService();
  late final AppController app;
  Future<void> Function()? onHiddenFrame;

  Future<void> dispose() async {
    await app.requests.close();
    await app.addresses.close();
    app.dispose();
    signer.dispose();
    await account.privacy.close();
    await address.privacy.close();
    await request.dispose();
  }

  Future<void> observeAutomaticStorageBlock() {
    final blocked = Completer<void>();
    void observe() {
      if (app.stage == AppStage.storageBlocked && !blocked.isCompleted) {
        blocked.complete();
      }
    }

    app.addListener(observe);
    observe();
    return blocked.future
        .timeout(const Duration(seconds: 1))
        .whenComplete(() => app.removeListener(observe));
  }

  Future<void> assertBlocked(CustodyFault fault) async {
    expect(
      app.stage,
      AppStage.storageBlocked,
      reason:
          'requestPhase=${app.requests.phase} owner=${app.requests.hasOwner} '
          'canStart=${app.requests.canStart} outcome=${app.requests.settledOutcome} '
          'custody=${app.requests.custodyFault?.kind}',
    );
    expect(app.custodyFault?.kind, fault.kind);
    expect(app.hasLockedVault, isFalse);
    expect(app.canAttemptRecovery, isFalse);
    expect(app.storageProblem.canInspect, isFalse);
    expect(app.storageProblem.custodyFault?.code, fault.code);
    expect(app.storageProblem.custodyFault?.diagnostic, same(fault.diagnostic));
    await app.refreshInventory();
    app.openAccountReveal();
    app.openPhraseView();
    await app.openRequestReview();
    app.openAddressCheck();
    expect(app.stage, AppStage.storageBlocked);
    expect(app.custodyFault?.kind, fault.kind);
    expect(app.canOpenRecoveryGuide, isTrue);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FaultRig rig;
  setUp(() async {
    rig = FaultRig();
    await rig.app.refreshInventory();
  });
  tearDown(() => rig.dispose());

  for (final purpose in ['account', 'phrase']) {
    for (final lockFirst in [true, false]) {
      test(
        '$purpose custody failure survives session retirement, lockFirst=$lockFirst',
        () async {
          final cleanup = Completer<void>();
          late Future<void> viewing;
          late void Function() fail;
          const fault = CustodyFault.corrupt();
          if (purpose == 'phrase') {
            final read = Completer<PhraseOutcome>();
            rig.phrase.onLaunch = () => read.future;
            rig.phrase.onCancel = () => cleanup.future;
            rig.app.selectSection(AppSection.settings);
            rig.app.openPhraseView();
            rig.app.acknowledgePhrase(true);
            viewing = rig.app.launchPhraseView();
            fail = () => read.completeError(fault);
          } else {
            final read = Completer<AccountDisplay>();
            rig.account.onReveal = () => read.future;
            rig.account.onCancel = () => cleanup.future;
            rig.app.openAccountReveal();
            rig.app.acknowledgeAccount(true);
            viewing = rig.app.revealAccount();
            fail = () => read.completeError(fault);
          }
          await settle();
          final inspections = rig.vault.authenticatedInspections;
          if (lockFirst) rig.vault.sessions.locked();
          fail();
          await settle();
          cleanup.complete();
          await viewing;
          if (!lockFirst) {
            expect(rig.app.stage, AppStage.storageBlocked);
            rig.vault.sessions.locked();
            expect(rig.app.stage, AppStage.storageBlocked);
          }
          await settle();
          await rig.assertBlocked(fault);
          expect(rig.vault.authenticatedInspections, inspections);
        },
      );
    }
  }

  for (final fault in [
    const CustodyFault.missing(),
    CustodyFault.corrupt(
      diagnostic: NativeSupportDiagnostic.fromNative({
        'version': 1,
        'phase': 'signing-custody-validate',
        'reason': 'corrupt',
        'nativeStatus': 16,
      }),
    ),
  ]) {
    for (final afterCleanup in [false, true]) {
      for (final purpose in ['request start', 'request approval', 'address']) {
        test(
          '$purpose ${fault.kind.name} survives a terminal reply after cover, afterCleanup=$afterCleanup',
          () async {
            final ack = Completer<void>();
            late void Function() fail;
            Future<void>? pending;
            late String id;
            if (purpose == 'address') {
              final read = Completer<AddressVerification>();
              rig.address.onVerify = (_, _) => read.future;
              rig.address.onAcknowledge = (_) => ack.future;
              rig.app.openAddressCheck();
              await rig.app.addresses.start();
              id = rig.app.addresses.operationId!;
              final handle = rig.app.addresses.scanHandle!;
              rig.app.addresses.acceptCameraResult(id, handle, {
                'ok': true,
                'handle': handle,
                'status': 'addressAccepted',
              });
              fail = () => read.completeError(fault);
              await settle();
              rig.address.privacy.add(id);
            } else {
              rig.request.onNativeCleanup = (_) => ack.future;
              if (purpose == 'request start') {
                final read = Completer<SharedSpendScanSession>();
                rig.request.onStart = (_) => read.future;
                pending = rig.app.openRequestReview();
                fail = () => read.completeError(fault);
                await settle();
                id = rig.request.starts.single;
              } else {
                await rig.app.openRequestReview();
                id = rig.app.requests.operationId!;
                rig.request.emitScanReady(id);
                await settle();
                await rig.request.emitReview(id);
                await settle();
                final read = Completer<SharedSpendResponse>();
                rig.request.onFinish = (_, _) => read.future;
                pending = rig.app.requests.approve();
                fail = () => read.completeError(fault);
              }
              rig.request.emitRevoked(id);
            }
            await settle();
            expect(rig.app.canOpenRecoveryGuide, isFalse);
            expect(rig.app.stage, isNot(AppStage.storageBlocked));
            if (afterCleanup) {
              ack.complete();
              await settle();
            }
            final automaticBlock = rig.observeAutomaticStorageBlock();
            fail();
            await settle();
            if (!afterCleanup) {
              expect(rig.app.stage, isNot(AppStage.storageBlocked));
              ack.complete();
            }
            await pending;
            await settle();
            await automaticBlock;
            await rig.assertBlocked(fault);
            expect(
              purpose == 'address'
                  ? rig.address.cancellations
                  : purpose == 'request approval'
                  ? rig.request.cancelledReviews.map((entry) => entry.id)
                  : rig.request.cancellations,
              [id],
            );
            if (purpose == 'address') {
              expect(rig.address.acknowledgements, [id]);
            } else {
              expect(
                rig.request.channelCalls.map((call) => call.method),
                isNot(contains('acknowledgeSharedSpendHidden')),
              );
            }
          },
        );
      }

      for (final purpose in ['account', 'phrase']) {
        test(
          '$purpose ${fault.kind.name} joins one close, afterCleanup=$afterCleanup',
          () async {
            final cleanup = Completer<void>();
            late void Function() fail;
            late Future<void> viewing;
            if (purpose == 'account') {
              final read = Completer<AccountDisplay>();
              rig.account.onReveal = () => read.future;
              rig.account.onCancel = () => cleanup.future;
              rig.app.openAccountReveal();
              rig.app.acknowledgeAccount(true);
              viewing = rig.app.revealAccount();
              fail = () => read.completeError(fault);
            } else {
              final read = Completer<PhraseOutcome>();
              rig.phrase.onLaunch = () => read.future;
              rig.phrase.onCancel = () => cleanup.future;
              rig.app.openPhraseView();
              rig.app.acknowledgePhrase(true);
              viewing = rig.app.launchPhraseView();
              fail = () => read.completeError(fault);
            }
            await settle();
            final close = purpose == 'account'
                ? rig.app.closeAccountReveal()
                : rig.app.closePhraseView();
            final duplicate = purpose == 'account'
                ? rig.app.closeAccountReveal()
                : rig.app.closePhraseView();
            expect(duplicate, same(close));
            await settle();
            expect(rig.app.canOpenRecoveryGuide, isFalse);
            if (afterCleanup) {
              cleanup.complete();
              await close;
            }
            fail();
            await settle();
            if (!afterCleanup) {
              expect(rig.app.stage, isNot(AppStage.storageBlocked));
              cleanup.complete();
            }
            await close;
            await viewing;
            await rig.assertBlocked(fault);
            expect(
              purpose == 'account'
                  ? rig.account.cancellations
                  : rig.phrase.cancellations,
              hasLength(1),
            );
          },
        );
      }
    }
  }

  for (final purpose in ['request', 'address', 'account', 'phrase']) {
    test(
      '$purpose retired reply cannot poison a different protected route',
      () async {
        late Future<void> pending;
        late void Function() fail;
        if (purpose == 'request') {
          final read = Completer<SharedSpendScanSession>();
          rig.request.onStart = (_) => read.future;
          pending = rig.app.openRequestReview();
          fail = () => read.completeError(const CustodyFault.corrupt());
          await settle();
          await rig.app.closeRequestReview();
        } else if (purpose == 'address') {
          final read = Completer<AddressVerification>();
          rig.address.onVerify = (_, _) => read.future;
          rig.app.openAddressCheck();
          await rig.app.addresses.start();
          final id = rig.app.addresses.operationId!,
              handle = rig.app.addresses.scanHandle!;
          rig.app.addresses.acceptCameraResult(id, handle, {
            'ok': true,
            'handle': handle,
            'status': 'addressAccepted',
          });
          pending = Future<void>.value();
          fail = () => read.completeError(const CustodyFault.corrupt());
          await settle();
          await rig.app.closeAddressCheck();
        } else if (purpose == 'account') {
          final read = Completer<AccountDisplay>();
          rig.account.onReveal = () => read.future;
          rig.app.openAccountReveal();
          rig.app.acknowledgeAccount(true);
          pending = rig.app.revealAccount();
          fail = () => read.completeError(const CustodyFault.corrupt());
          await settle();
          await rig.app.closeAccountReveal();
        } else {
          final read = Completer<PhraseOutcome>();
          rig.phrase.onLaunch = () => read.future;
          rig.app.openPhraseView();
          rig.app.acknowledgePhrase(true);
          pending = rig.app.launchPhraseView();
          fail = () => read.completeError(const CustodyFault.corrupt());
          await settle();
          await rig.app.closePhraseView();
        }
        if (purpose == 'phrase') {
          rig.app.openAccountReveal();
          rig.app.acknowledgeAccount(true);
        } else {
          rig.app.openPhraseView();
          rig.app.acknowledgePhrase(true);
        }
        final stage = rig.app.stage;
        fail();
        await pending;
        await settle();
        expect(rig.app.stage, stage);
        expect(rig.app.custodyFault, isNull);
        expect(rig.app.hasLockedVault, isTrue);
        expect(
          purpose == 'phrase'
              ? rig.app.accountAcknowledged
              : rig.app.phraseAcknowledged,
          isTrue,
        );
        // A fresh failure from the replacement must still block custody.
        if (purpose == 'phrase') {
          rig.account.onReveal = () =>
              Future.error(const CustodyFault.missing());
          await rig.app.revealAccount();
        } else {
          rig.phrase.onLaunch = () =>
              Future.error(const CustodyFault.missing());
          await rig.app.launchPhraseView();
        }
        await rig.assertBlocked(const CustodyFault.missing());
      },
    );
  }

  for (final purpose in ['request', 'address', 'account', 'phrase']) {
    test(
      '$purpose retains a custody fault behind higher-priority cleanup uncertainty',
      () async {
        if (purpose == 'request') {
          rig.request.onStart = (_) =>
              Future.error(const CustodyFault.corrupt());
          rig.request.onNativeCleanup = (_) =>
              Future.error(const NativeFailure('storage'));
          await rig.app.openRequestReview();
        } else if (purpose == 'address') {
          rig.address.onVerify = (_, _) =>
              Future.error(const CustodyFault.corrupt());
          rig.address.onAcknowledge = (_) =>
              Future.error(const NativeFailure('vault_storage'));
          rig.app.openAddressCheck();
          await rig.app.addresses.start();
          final id = rig.app.addresses.operationId!,
              handle = rig.app.addresses.scanHandle!;
          rig.app.addresses.acceptCameraResult(id, handle, {
            'ok': true,
            'handle': handle,
            'status': 'addressAccepted',
          });
          await settle();
        } else if (purpose == 'account') {
          rig.account.onReveal = () =>
              Future.error(const CustodyFault.corrupt());
          rig.account.onCancel = () =>
              Future.error(const NativeFailure('vault_storage'));
          rig.app.openAccountReveal();
          rig.app.acknowledgeAccount(true);
          await rig.app.revealAccount();
        } else {
          final read = Completer<PhraseOutcome>();
          rig.phrase.onLaunch = () => read.future;
          rig.phrase.onCancel = () =>
              Future.error(const NativeFailure('vault_storage'));
          rig.app.openPhraseView();
          rig.app.acknowledgePhrase(true);
          final viewing = rig.app.launchPhraseView();
          await settle();
          await rig.app.closePhraseView();
          read.completeError(const CustodyFault.corrupt());
          await viewing;
        }
        await rig.assertBlocked(const CustodyFault.corrupt());
        expect(rig.app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
      },
    );
  }

  for (final purpose in ['request', 'address']) {
    test(
      '$purpose same-purpose replacement ignores the retired typed fault',
      () async {
        late void Function() fail;
        Future<void>? pending;
        if (purpose == 'request') {
          final read = Completer<SharedSpendScanSession>();
          rig.request.onStart = (_) => read.future;
          pending = rig.app.openRequestReview();
          await settle();
          final old = rig.app.requests.operationId!;
          rig.request.emitRevoked(old);
          await rig.app.requests.close();
          rig.request.onStart = null;
          await rig.app.requests.start();
          expect(rig.app.requests.operationId, isNot(old));
          fail = () => read.completeError(const CustodyFault.corrupt());
        } else {
          final read = Completer<AddressVerification>();
          rig.address.onVerify = (_, _) => read.future;
          rig.app.openAddressCheck();
          await rig.app.addresses.start();
          final old = rig.app.addresses.operationId!,
              handle = rig.app.addresses.scanHandle!;
          rig.app.addresses.acceptCameraResult(old, handle, {
            'ok': true,
            'handle': handle,
            'status': 'addressAccepted',
          });
          await settle();
          rig.address.privacy.add(old);
          await rig.app.addresses.close();
          await rig.app.addresses.start();
          expect(rig.app.addresses.operationId, isNot(old));
          fail = () => read.completeError(const CustodyFault.corrupt());
        }
        fail();
        await pending;
        await settle();
        expect(rig.app.custodyFault, isNull);
        expect(rig.app.hasLockedVault, isTrue);
        expect(
          purpose == 'request'
              ? rig.app.requests.scanHandle
              : rig.app.addresses.scanHandle,
          isNotNull,
        );
      },
    );
  }

  test('Back during failure cleanup joins cancellation and preserves navigation intent', () async {
    final cleanup = Completer<void>();
    rig.account.onCancel = () => cleanup.future;
    rig.app.openAccountReveal();
    rig.app.acknowledgeAccount(true);
    final viewing = rig.app.revealAccount();
    await settle();
    expect(rig.account.cancellations, hasLength(1));
    final back = rig.app.closeAccountReveal();
    cleanup.complete();
    await viewing;
    await back;
    expect(rig.account.cancellations, hasLength(1));
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.custodyFault, isNull);
  });

  test(
    'Back after an account timeout close cannot discard its late custody fault',
    () async {
      var hiddenFrames = 0;
      rig.onHiddenFrame = () async {
        if (++hiddenFrames > 1) throw StateError('No private frame remains');
      };
      final read = Completer<AccountDisplay>();
      rig.account.onReveal = () => read.future;
      rig.app.openAccountReveal();
      rig.app.acknowledgeAccount(true);
      final viewing = rig.app.revealAccount();
      await settle();
      await rig.app.closeAccountReveal(
        returnHome: false,
        message: AppMessage.accountDisplayExpired,
      );
      expect(rig.app.stage, AppStage.accountReveal);
      await rig.app.closeAccountReveal();
      expect(rig.app.stage, AppStage.shell);
      expect(hiddenFrames, 1);
      expect(
        rig.app.storageProblem.kind,
        isNot(VaultProblemKind.cleanupUncertain),
      );
      read.completeError(const CustodyFault.corrupt());
      await viewing;
      await rig.assertBlocked(const CustodyFault.corrupt());
      expect(rig.account.cancellations, hasLength(1));
    },
  );

  test('observation retry recovers while guidance preserves context and origin across resume', () async {
    rig.vault.state = VaultState.inconsistent;
    rig.vault.profile = null;
    await rig.app.refreshInventory();
    expect(rig.app.storageProblem.canInspect, isTrue);
    rig.app.openRecoveryGuide();
    final context = rig.app.guideProblem;
    expect(context?.kind, VaultProblemKind.inconsistent);
    rig.vault.state = VaultState.locked;
    rig.vault.profile = 'android-strongbox';
    final inspections = rig.vault.inspections;
    rig.app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
    rig.app.setActive(false);
    rig.app.setActive(true);
    await rig.app.refreshInventory();
    expect(rig.vault.inspections, inspections);
    expect(rig.app.stage, AppStage.recoveryGuide);
    expect(rig.app.guideProblem, same(context));
    expect(rig.app.guideFromStorage, isTrue);
    await rig.app.closeRecoveryGuide();
    expect(rig.app.stage, AppStage.storageBlocked);
    expect(rig.app.guideProblem, isNull);
    await rig.app.refreshInventory();
    expect(rig.app.stage, AppStage.shell);
    rig.app.selectSection(AppSection.settings);
    rig.app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
    expect(rig.app.guideProblem, isNull);
    expect(rig.app.guideFromStorage, isFalse);
    await rig.app.closeRecoveryGuide();
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.section, AppSection.settings);
  });

  test(
    'a typed late reply cannot be dismissed by opening public guidance',
    () async {
      final read = Completer<AccountDisplay>();
      rig.account.onReveal = () => read.future;
      rig.app.openAccountReveal();
      rig.app.acknowledgeAccount(true);
      final viewing = rig.app.revealAccount();
      await settle();
      await rig.app.closeAccountReveal();
      rig.app.selectSection(AppSection.settings);
      rig.app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
      read.completeError(const CustodyFault.corrupt());
      await viewing;
      expect(rig.app.stage, AppStage.recoveryGuide);
      await rig.app.closeRecoveryGuide();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.custodyFault?.kind, CustodyFaultKind.corrupt);
    },
  );

  test(
    'a late custody fault wins over returning from removal guidance',
    () async {
      final read = Completer<AccountDisplay>();
      rig.account.onReveal = () => read.future;
      rig.app.openAccountReveal();
      rig.app.acknowledgeAccount(true);
      final viewing = rig.app.revealAccount();
      await settle();
      await rig.app.closeAccountReveal();
      rig.app.openRetirement();
      expect(rig.app.stage, AppStage.retirement);
      rig.app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
      expect(rig.app.stage, AppStage.recoveryGuide);
      read.completeError(const CustodyFault.corrupt());
      await viewing;
      expect(rig.app.custodyFault?.kind, CustodyFaultKind.corrupt);
      await rig.app.closeRecoveryGuide();
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.canLaunchRetirement, isFalse);
      await rig.app.closeRecoveryGuide();
      expect(rig.app.stage, AppStage.storageBlocked);
    },
  );
}
