import 'package:vizor_vault/features/settings/native/experimental_setting_client.dart';

import 'support/setup_test_steps.dart';

import 'package:vizor_vault/core/copy/vault_copy.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/address_check/native/address_check_client.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/retirement_client.dart';
import 'package:flutter/services.dart';
import 'package:vizor_vault/core/native/credential_operation_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/features/wallet/state/credential_form_state.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';

import 'support/credential_operation_actor.dart';
import 'support/credential_terminal_fixture.dart';

import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';

import 'support/account_name_fakes.dart' show EditorStore;
import 'support/account_avatar_fakes.dart';
import 'support/address_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/request_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/passphrase_fakes.dart';

Future<void> settle() => Future<void>.delayed(Duration.zero);

Future<(Future<void>, VoidCallback)> retiredChildCleanup(
  RetirementRig rig,
  String purpose,
) async {
  late Future<void> pending;
  late VoidCallback fail;
  if (purpose == 'request') {
    final read = Completer<SharedSpendScanSession>();
    rig.request.onStart = (_) => read.future;
    pending = rig.app.openRequestReview();
    fail = () => read.completeError(const NativeFailure('storage'));
    await settle();
    rig.request.emitRevoked(rig.request.starts.single);
    await settle();
    await rig.app.closeRequestReview();
  } else {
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
    fail = () => read.completeError(const NativeFailure('vault_storage'));
    await settle();
    rig.address.privacy.add(id);
    await settle();
    await rig.app.closeAddressCheck();
  }
  return (pending, fail);
}

class RetirementRig {
  RetirementRig({
    CustodyObservationNative? native,
    RecoveryClient? recoveryClient,
    ExperimentalSettingClient? oneTimeAddressVerificationService,
    ConnectionStateController? connections,
    Future<void> Function()? waitForHiddenFrame,
    Future<bool> Function()? prepareExplicitLock,
    MemoryVaultService? vaultService,
    RetirementClient? retirementService,
  }) : vault =
           vaultService ??
           MemoryVaultService(
             state: VaultState.locked,
             profile: 'android-strongbox',
           ) {
    signer = VaultController(native ?? CustodyObservationNative());
    request.installChannel();
    app = AppController(
      signer,
      connections: connections,
      passphraseService: passphrase..sessions = vault.sessions,
      accountDisplayNameStore: names,
      accountAvatarStore: avatars,
      vaultService: vault,

      waitForHiddenFrame: waitForHiddenFrame,
      prepareExplicitLock: prepareExplicitLock,
      recoveryService: recoveryClient ?? recovery,
      oneTimeAddressVerificationService: oneTimeAddressVerificationService,
      accountService: account,
      retirementService:
          retirementService ?? (retirement..sessions = vault.sessions),
      networkService: RemovalNetworkService(),

      sharedSpendService: request,
      requestCameraService: RequestCamera(),
      addressService: address,
      addressCameraService: RequestCamera(),
    );
  }
  late final VaultController signer;
  final MemoryVaultService vault;
  final retirement = RecordingRetirementService();
  late final walletSelections = vault.sessions;
  final passphrase = PassphraseFake();
  final names = EditorStore()
    ..stored = AccountDisplayName.fromLocalInput('Main');
  final avatars = MemoryAvatarStore()..stored = AccountAvatar.profile06;
  final recovery = RecordingRecoveryService();
  final account = RecordingAccountService();
  final request = RecordingSharedSpendService();
  final address = RecordingAddressService();
  late final AppController app;
  void empty() {
    vault.state = VaultState.empty;
    vault.profile = null;
  }

  Future<void> fault() async {
    account.onReveal = () => Future.error(const CustodyFault.corrupt());
    app.openAccountReveal();
    app.acknowledgeAccount(true);
    await app.revealAccount();
    expect(app.custodyFault?.kind, CustodyFaultKind.corrupt);
  }

  Future<void> prepare() async {
    await app.begin();
    await app.inspectProtection();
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

class _ThrowingCredentialRunner implements CredentialOperationRunner {
  _ThrowingCredentialRunner(this.code);
  final CredentialFailureCode code;
  @override
  Future<void> revoke(String operation) async {}
  @override
  Future<CredentialResult> run(
    String operation,
    CredentialFlow flow,
    Future<CredentialStep> Function() start,
  ) async {
    final step = await start();
    if (step is NeedCredential) step.token.dispose();
    throw CredentialFailure(code);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late RetirementRig rig;
  setUp(() async {
    rig = RetirementRig();
    await rig.app.refreshInventory();
  });
  tearDown(() => rig.dispose());

  test(
    'exact removed receipt clears selected presentation without inventory',
    () async {
      await rig.fault();
      final receipt = Completer<RetirementStatus>();
      rig.retirement.onLaunch = (_) => receipt.future;
      rig.vault.onInventory = () =>
          Future.error(const NativeFailure('inventory_must_not_be_read'));
      final reads = rig.vault.inspections;
      rig.app.openRetirement();
      final pending = rig.app.launchRetirement();
      expect(rig.app.launchRetirement(), same(pending));
      await settle();
      expect(rig.retirement.launches, hasLength(1));
      expect(rig.vault.inspections, reads);
      receipt.complete(RetirementStatus.removed);
      await pending;
      expect(rig.vault.inspections, reads);
      expect(rig.app.stage, AppStage.walletRemoved);
      expect(rig.app.custodyFault, isNull);
      expect(rig.app.inventory, isNull);
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.app.accountNameAvailable, isFalse);
      expect(rig.app.canCheckRetirement, isFalse);
    },
  );

  for (final state in [
    ...VaultState.values.where((s) => s != VaultState.empty),
    null,
  ]) {
    test(
      'removed does not inspect ${state?.name ?? 'failing'} remaining storage',
      () async {
        await rig.fault();
        rig.retirement.onLaunch = (_) async => RetirementStatus.removed;
        final reads = rig.vault.inspections;
        rig.vault.onInventory = () async {
          if (state == null) {
            throw const NativeFailure('vault_inventory_unavailable');
          }
          return VaultInventory.fromNative({
            'version': 1,
            'state': state.name,
            if (state == VaultState.locked) 'profile': 'android-strongbox',
            'recoveryEligible': state == VaultState.locked,
          });
        };
        rig.app.openRetirement();
        await rig.app.launchRetirement();
        expect(rig.vault.inspections, reads);
        expect(rig.app.stage, AppStage.walletRemoved);
        expect(rig.app.custodyFault, isNull);
        expect(rig.app.canAttemptRecovery, isFalse);
        expect(rig.app.canCheckRetirement, isFalse);
        expect(rig.retirement.launches, hasLength(1));
        expect(rig.retirement.cancellations, isEmpty);
      },
    );
  }

  test(
    'a lost launch reply joins the same native id for exact removal proof',
    () async {
      await rig.fault();
      final reads = rig.vault.inspections;
      rig.retirement.onLaunch = (_) =>
          Future.error(const NativeFailure('invalid_retirement_response'));
      rig.retirement.onCancel = (_) async => RetirementStatus.removed;
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      expect(rig.retirement.cancellations, rig.retirement.launches);
      expect(rig.vault.inspections, reads);
      expect(rig.app.stage, AppStage.walletRemoved);
      expect(rig.app.custodyFault, isNull);
    },
  );

  for (final status in [RetirementStatus.cancelled, RetirementStatus.absent]) {
    test(
      '$status is never deletion proof even when public storage is empty',
      () async {
        await rig.fault();
        rig.empty();
        final reads = rig.vault.inspections;
        rig.retirement.onLaunch = (_) =>
            Future.error(const NativeFailure('retirement_unconfirmed'));
        rig.retirement.onCancel = (_) async => status;
        rig.app.openRetirement();
        await rig.app.launchRetirement();
        expect(rig.vault.inspections, reads);
        expect(rig.app.custodyFault, isNotNull);
        expect(rig.app.canAttemptRecovery, isFalse);
        if (status == RetirementStatus.absent) {
          expect(rig.app.canCheckRetirement, isTrue);
          for (var check = 0; check < 2; check++) {
            await rig.app.checkRetirementAgain();
          }
          expect(
            rig.retirement.cancellations,
            List.filled(3, rig.retirement.launches.single),
          );
          rig.retirement.onCancel = (_) async => RetirementStatus.removed;
          await rig.app.checkRetirementAgain();
          expect(rig.app.stage, AppStage.walletRemoved);
          expect(rig.vault.inspections, reads);
          expect(rig.app.custodyFault, isNull);
          expect(
            rig.retirement.cancellations.toSet(),
            rig.retirement.launches.toSet(),
          );
        } else {
          await rig.app.closeRetirement();
          expect(rig.app.stage, AppStage.storageBlocked);
        }
      },
    );
  }

  for (final (code, blocked) in [
    for (final code in [
      'vault_busy',
      'vault_inactive',
      'retirement_refused',
      'vault_expired',
      'vault_cancelled',
    ])
      for (final blocked in [false, true]) (code, blocked),
  ]) {
    test(
      '$code removal launch with no native attempt can close blocked=$blocked',
      () async {
        if (blocked) await rig.fault();
        final origin = rig.app.stage;
        final fault = rig.app.custodyFault;
        final reads = rig.vault.inspections;
        rig.retirement.onLaunch = (_) => Future.error(NativeFailure(code));
        rig.retirement.onCancel = (_) async => RetirementStatus.absent;
        rig.app.openRetirement();
        await rig.app.launchRetirement();
        expect(rig.app.retirementBusy, isFalse);
        expect(rig.app.retirementMessage, AppMessage.removalCancelled);
        expect(rig.vault.inspections, reads);
        expect(rig.retirement.cancellations, rig.retirement.launches);

        await rig.app.closeRetirement();
        expect(rig.app.stage, origin);
        expect(rig.app.custodyFault, same(fault));
        expect(rig.app.canCheckRetirement, isFalse);
        expect(rig.app.stage, isNot(AppStage.walletRemoved));
      },
    );
  }

  test(
    'plain unavailable launch with absent query keeps removal unconfirmed',
    () async {
      rig.retirement.onLaunch = (_) =>
          Future.error(const NativeFailure('vault_unavailable'));
      rig.retirement.onCancel = (_) async => RetirementStatus.absent;
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      expect(rig.app.stage, AppStage.retirement);
      expect(rig.app.retirementMessage, AppMessage.removalUnconfirmed);
      expect(rig.app.canCheckRetirement, isTrue);
      await rig.app.closeRetirement();
      expect(rig.app.stage, AppStage.retirement);
      expect(rig.app.canCheckRetirement, isTrue);
    },
  );

  final unconfirmedCases =
      <
        (
          String,
          (CredentialOperationRunner, Future<void> Function()) Function(),
        )
      >[
        (
          'completed removal rejected by route accept() = false',
          () {
            final actor = CredentialOperationActor();
            final controller = CredentialRouteController(
              actor,
              contextFor: (flow) =>
                  CredentialContext(flow, accept: (_) => false),
            );
            return (
              controller,
              () async {
                controller.dispose();
                await actor.dispose();
              },
            );
          },
        ),
        (
          'completed removal with accept() throwing',
          () {
            final actor = CredentialOperationActor();
            final controller = CredentialRouteController(
              actor,
              contextFor: (flow) => CredentialContext(
                flow,
                accept: (_) => throw StateError('synthetic context failure'),
              ),
            );
            return (
              controller,
              () async {
                controller.dispose();
                await actor.dispose();
              },
            );
          },
        ),
        for (final code in [
          CredentialFailureCode.staleOperation,
          CredentialFailureCode.invalidRequest,
          CredentialFailureCode.transport,
        ])
          (
            'real credential runner ${code.name}',
            () => (_ThrowingCredentialRunner(code), () async {}),
          ),
      ];
  for (final (name, build) in unconfirmedCases) {
    test('$name with native absent query stays unconfirmed', () async {
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => mockCredentialMethods(messenger, channel, null));
      final (runner, cleanup) = build();
      addTearDown(cleanup);
      String? launchedId, cancelledId;
      await rig.dispose();
      rig = RetirementRig(
        retirementService: PlatformRetirementClient(
          credentialOperations: runner,
        ),
      );
      await rig.app.refreshInventory();
      mockCredentialMethods(messenger, channel, (call) async {
        final arguments = call.arguments as Map;
        final id = arguments['id'];
        if (call.method == 'launchVaultRetirement') {
          launchedId = id as String;
          return {'version': 1, 'id': id, 'status': 'removed'};
        }
        if (call.method == 'cancelVaultRetirement') {
          cancelledId = id as String;
          return {'version': 1, 'id': id, 'status': 'absent'};
        }
        throw MissingPluginException(call.method);
      });
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      expect(rig.app.stage, AppStage.retirement);
      expect(rig.app.retirementMessage, AppMessage.removalUnconfirmed);
      expect(rig.app.canCheckRetirement, isTrue);
      expect(rig.app.retirementBusy, isFalse);
      expect(launchedId, isNotNull);
      expect(cancelledId, launchedId);
      // Keep the attempted Close path unconfirmed as well.
      await rig.app.closeRetirement();
      expect(rig.app.stage, AppStage.retirement);
      expect(rig.app.canCheckRetirement, isTrue);
      expect(cancelledId, launchedId);
    });
  }

  test(
    'native refused launch status with absent query closes as cancelled',
    () async {
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      addTearDown(() => mockCredentialMethods(messenger, channel, null));
      await rig.dispose();
      rig = RetirementRig(
        retirementService: PlatformRetirementClient(
          credentialOperations: const TerminalCredentialRunner(),
        ),
      );
      await rig.app.refreshInventory();
      final origin = rig.app.stage;
      mockCredentialMethods(messenger, channel, (call) async {
        final arguments = call.arguments as Map;
        final id = arguments['id'];
        if (call.method == 'launchVaultRetirement') {
          return {'version': 1, 'id': id, 'status': 'refused'};
        }
        if (call.method == 'cancelVaultRetirement') {
          return {'version': 1, 'id': id, 'status': 'absent'};
        }
        throw MissingPluginException(call.method);
      });
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      expect(rig.app.stage, AppStage.retirement);
      expect(rig.app.retirementMessage, AppMessage.removalCancelled);
      expect(rig.app.canCheckRetirement, isFalse);
      await rig.app.closeRetirement();
      expect(rig.app.stage, origin);
    },
  );

  test(
    'Close consumes a later absent query after a refused launch query failed',
    () async {
      rig.retirement.onLaunch = (_) =>
          Future.error(const NativeFailure('vault_busy'));
      rig.retirement.onCancel = (_) =>
          Future.error(const NativeFailure('vault_busy'));
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      expect(rig.app.retirementMessage, AppMessage.removalUnconfirmed);
      rig.retirement.onCancel = (_) async => RetirementStatus.absent;
      await rig.app.closeRetirement();
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.canCheckRetirement, isFalse);
    },
  );

  test(
    'Close keeps an absent query unconfirmed after an unknown launch failure',
    () async {
      rig.retirement.onLaunch = (_) =>
          Future.error(const NativeFailure('invalid_retirement_response'));
      rig.retirement.onCancel = (_) async => RetirementStatus.absent;
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      await rig.app.closeRetirement();
      expect(rig.app.stage, AppStage.retirement);
      expect(rig.app.canCheckRetirement, isTrue);
      expect(rig.app.retirementMessage, AppMessage.removalUnconfirmed);
    },
  );

  test(
    'fullscreen native modal pause is not actual background retirement',
    () async {
      final launch = Completer<RetirementStatus>();
      rig.retirement.onLaunch = (_) => launch.future;
      final entries = rig.vault.authenticatedInspections;
      rig.app.openRetirement();
      final pending = rig.app.launchRetirement();
      for (final state in [
        AppLifecycleState.inactive,
        AppLifecycleState.hidden,
        AppLifecycleState.paused,
      ]) {
        rig.app.onLifecycle(state);
      }
      await settle();
      expect(rig.retirement.cancellations, isEmpty);
      expect(rig.app.retirementBusy, isTrue);
      expect(rig.app.stage, AppStage.retirement);
      launch.complete(RetirementStatus.cancelled);
      await pending;
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      expect(rig.retirement.cancellations, isEmpty);
      expect(rig.app.inventory?.state, VaultState.locked);
      expect(
        AppCopy.optional(rig.app.retirementMessage),
        contains('Removal cancelled.'),
      );
      final reads = rig.vault.inspections;
      expect(rig.app.hasViewingContext, isTrue);
      await rig.app.closeRetirement();
      await settle();
      expect(rig.vault.inspections, reads);
      expect(rig.vault.authenticatedInspections, entries);
      expect(rig.app.stage, AppStage.shell);
      expect(rig.app.hasViewingContext, isTrue);
      expect(rig.app.homeAccessUnavailable, isFalse);
      expect(rig.app.accountNameAvailable, isTrue);
      expect(rig.app.accountDisplayName, rig.names.stored);
      expect(rig.app.canEditAccountAvatar, isTrue);
      expect(rig.app.accountAvatar, rig.avatars.stored);
    },
  );

  test('native cancellation without background restores presentation without inspection', () async {
    final reads = rig.vault.inspections;
    rig.app.openRetirement();
    await rig.app.launchRetirement();
    await rig.app.closeRetirement();
    await settle();
    expect(rig.vault.inspections, reads);
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.hasViewingContext, isTrue);
    expect(rig.app.homeAccessUnavailable, isFalse);
    expect(rig.app.accountNameAvailable, isTrue);
    expect(rig.app.accountAvatar, rig.avatars.stored);
  });

  test(
    'foreground observation stays blocked after uncertain retirement cleanup',
    () async {
      rig.retirement.onLaunch = (_) =>
          Future.error(const NativeFailure('vault_storage'));
      final reads = rig.vault.inspections;
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      rig.walletSelections.retire(1);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await settle();

      expect(rig.vault.inspections, reads + 1);
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.accountNameAvailable, isFalse);
      expect(rig.app.canEditAccountAvatar, isFalse);
      expect(rig.app.canAttemptRecovery, isFalse);
    },
  );

  test('returning before base-wallet removal cancellation waits to refresh the context', () async {
    await rig.app.refreshInventory();
    final launch = Completer<RetirementStatus>();
    rig.retirement.onLaunch = (_) => launch.future;
    rig.retirement.onCancel = (_) => launch.future;
    expect(rig.app.canOpenRetirement, isTrue);
    rig.app.openRetirement();
    final pending = rig.app.launchRetirement();
    final reads = rig.vault.inspections;
    final entries = rig.vault.authenticatedInspections;

    final selectedEntry = Completer<VaultEntryResult>();
    rig.vault.onEntry = () => selectedEntry.future;
    rig.walletSelections.retire(1);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    expect(rig.vault.inspections, reads);
    expect(rig.app.hasViewingContext, isFalse);
    expect(rig.app.accountAvatars.allowed, isFalse);

    launch.complete(RetirementStatus.cancelled);
    await settle();
    // Keep the cancellation result visible before the approved re-entry.
    expect(rig.app.retirementMessage, AppMessage.removalCancelled);
    final leaving = rig.app.closeRetirement();
    await settle();
    expect(rig.vault.inspections, reads + 1);
    expect(rig.vault.authenticatedInspections, entries + 1);
    expect(rig.app.hasViewingContext, isFalse);
    expect(rig.app.accountNameAvailable, isFalse);
    selectedEntry.complete(
      VaultEntryOpened(
        VaultInventory.fromNative({
          'version': 1,
          'state': 'locked',
          'profile': 'android-strongbox',
          'recoveryEligible': true,
        }),
      ),
    );
    await leaving;
    await pending;
    expect(rig.vault.inspections, reads + 1);
    expect(rig.vault.authenticatedInspections, entries + 1);
    expect(rig.app.hasPassphraseWallet, isFalse);
    expect(rig.app.homeAccessUnavailable, isFalse);
    expect(rig.app.accountNameAvailable, isTrue);
    expect(rig.app.accountDisplayName, rig.names.stored);
    expect(rig.app.accountAvatar, rig.avatars.stored);
    expect(rig.retirement.cancellations, rig.retirement.launches);
  });

  for (final code in ['vault_unavailable', 'vault_storage']) {
    test(
      'cancelled removal does not hide a foreground $code failure',
      () async {
        final receipt = Completer<RetirementStatus>();
        rig.retirement.onLaunch = (_) => receipt.future;
        rig.app.openRetirement();
        final pending = rig.app.launchRetirement();
        final entries = rig.vault.authenticatedInspections;
        rig.walletSelections.retire(1);
        rig.app.onLifecycle(AppLifecycleState.resumed);
        final reads = rig.vault.inspections;
        rig.vault.onInventory = () => Future.error(NativeFailure(code));

        receipt.complete(RetirementStatus.cancelled);
        await pending;
        // Cancellation is shown before Keep performs the original inventory check.
        expect(rig.app.retirementMessage, AppMessage.removalCancelled);
        await rig.app.closeRetirement();
        expect(rig.vault.inspections, reads + 1);
        expect(rig.vault.authenticatedInspections, entries);
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.hasViewingContext, isFalse);
        expect(rig.app.accountNameAvailable, isFalse);
        expect(rig.app.canEditAccountAvatar, isFalse);
      },
    );
  }

  test(
    'cancellation cannot restore an unavailable native viewing context',
    () async {
      final receipt = Completer<RetirementStatus>();
      rig.retirement.onLaunch = (_) => receipt.future;
      rig.app.openRetirement();
      final pending = rig.app.launchRetirement();
      rig.walletSelections.retire(1);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      rig.passphrase.selected = WalletContextKind.unavailable;
      final reads = rig.vault.inspections;

      receipt.complete(RetirementStatus.cancelled);
      await pending;
      // Keep exits the cancellation result before rechecking native context.
      expect(rig.app.retirementMessage, AppMessage.removalCancelled);
      await rig.app.closeRetirement();
      expect(rig.vault.inspections, reads + 1);
      expect(rig.app.hasViewingContext, isFalse);
      expect(rig.app.homeAccessUnavailable, isTrue);
      expect(rig.app.accountNameAvailable, isFalse);
      expect(rig.app.canEditAccountAvatar, isFalse);
    },
  );

  test('credential inactivity resumes without cancelling the pending native removal', () async {
    final launch = Completer<RetirementStatus>();
    rig.retirement.onLaunch = (_) => launch.future;
    rig.app.openRetirement();
    final pending = rig.app.launchRetirement();
    final reads = rig.vault.inspections;
    rig.app.onLifecycle(AppLifecycleState.inactive);
    rig.app.onLifecycle(AppLifecycleState.resumed);
    await settle();
    expect(rig.retirement.cancellations, isEmpty);
    expect(rig.app.retirementBusy, isTrue);
    expect(rig.vault.inspections, reads);
    rig.empty();
    launch.complete(RetirementStatus.removed);
    await pending;
    expect(rig.app.stage, AppStage.walletRemoved);
    expect(rig.vault.inspections, reads);
    expect(rig.retirement.cancellations, isEmpty);
  });

  test(
    'actual background preserves native commitment and reconciles its id',
    () async {
      final launch = Completer<RetirementStatus>();
      rig.retirement.onLaunch = (_) => launch.future;
      rig.retirement.onCancel = (_) async => RetirementStatus.removed;
      rig.app.openRetirement();
      final pending = rig.app.launchRetirement();
      final reads = rig.vault.inspections;
      rig.walletSelections.retire(1);
      rig.app.onLifecycle(AppLifecycleState.paused);
      await settle();
      expect(rig.retirement.cancellations, isEmpty);
      expect(rig.vault.inspections, reads);
      expect(rig.app.retirementBusy, isTrue);
      rig.empty();
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      final reconciled = List<String>.of(rig.retirement.cancellations);
      launch.complete(RetirementStatus.removed);
      await pending;
      expect(reconciled, rig.retirement.launches);
      expect(rig.vault.inspections, reads + 1);
      expect(rig.app.stage, AppStage.welcome);
    },
  );

  test('late launch cleanup fault blocks a queried removed receipt without inventory', () async {
    rig.retirement.onLaunch = (_) =>
        Future.error(const NativeFailure('vault_storage'));
    rig.retirement.onCancel = (_) async => RetirementStatus.removed;
    final reads = rig.vault.inspections;
    rig.app.openRetirement();
    await rig.app.launchRetirement();
    expect(rig.vault.inspections, reads);
    expect(rig.app.stage, AppStage.retirement);
    expect(rig.app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
    expect(rig.app.canCheckRetirement, isFalse);
    expect(rig.app.canAttemptRecovery, isFalse);
  });

  test(
    'unverified setup requires selected-entry proof before retirement',
    () async {
      await rig.dispose();
      rig = RetirementRig();
      rig.empty();
      await rig.app.refreshInventory();
      await rig.prepare();
      rig.recovery.onLaunch = () async => RecoveryOutcome.completed;
      await launchRecoveryThroughLock(rig.app, RecoveryMode.create);
      expect(rig.app.stage, AppStage.storageBlocked);
      rig.retirement.onLaunch = (_) async => RetirementStatus.removed;
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      expect(rig.retirement.launches, isEmpty);
      expect(rig.app.stage, AppStage.storageBlocked);
      rig.vault.state = VaultState.locked;
      rig.vault.profile = 'android-strongbox';
      await rig.app.inspectStorage();
      expect(rig.app.walletEntryState, WalletEntryState.opened);
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      expect(rig.app.stage, AppStage.walletRemoved);
      rig.empty();
      rig.walletSelections.retire(1);
      rig.app.onLifecycle(AppLifecycleState.paused);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      await settle();
      expect(rig.app.stage, AppStage.welcome);
      await rig.prepare();
      expect(rig.app.canAttemptRecovery, isTrue);
    },
  );

  test(
    'contradictory background cancellation and removed receipt fail closed',
    () async {
      final receipt = Completer<RetirementStatus>();
      rig.retirement.onLaunch = (_) => receipt.future;
      rig.app.openRetirement();
      final pending = rig.app.launchRetirement();
      rig.walletSelections.retire(1);
      rig.app.onLifecycle(AppLifecycleState.paused);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      receipt.complete(RetirementStatus.removed);
      await pending;
      expect(rig.app.stage, AppStage.storageBlocked);
      expect(rig.app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
      // A later admitted snapshot may still describe a Rust context; the
      // contradictory receipt cannot reopen private UI or change that fact.
      expect(rig.app.canManageWallet, isFalse);
    },
  );

  test(
    'actual background after receipt restarts through selected-entry proof',
    () async {
      final receipt = Completer<RetirementStatus>();
      final selectedEntry = Completer<VaultEntryResult>();
      rig.retirement.onLaunch = (_) => receipt.future;
      rig.retirement.onCancel = (_) => receipt.future;
      rig.vault.onEntry = () => selectedEntry.future;
      rig.app.openRetirement();
      final pending = rig.app.launchRetirement();
      final reads = rig.vault.inspections;
      final entries = rig.vault.authenticatedInspections;
      rig.walletSelections.retire(1);
      rig.app.onLifecycle(AppLifecycleState.paused);
      rig.app.onLifecycle(AppLifecycleState.resumed);
      receipt.complete(RetirementStatus.removed);
      await settle();
      expect(rig.app.stage, AppStage.loading);
      expect(rig.app.hasLockedVault, isFalse);
      expect(rig.app.accountNameAvailable, isFalse);
      expect(rig.vault.inspections, reads + 1);
      expect(rig.vault.authenticatedInspections, entries + 1);
      selectedEntry.complete(
        VaultEntryOpened(
          VaultInventory.fromNative({
            'version': 1,
            'state': 'locked',
            'profile': 'android-strongbox',
            'recoveryEligible': true,
          }),
        ),
      );
      await pending;
      expect(
        rig.app.stage,
        AppStage.shell,
        reason:
            'problem=${rig.app.storageProblem.kind} '
            'context=${rig.app.walletEntryState} '
            'inventory=${rig.app.inventory?.state} '
            'requestCleanup=${rig.app.requests.hasCleanupFault} '
            'addressCleanup=${rig.app.addresses.hasCleanupFault} '
            'message=${rig.app.recoveryMessage}',
      );
      expect(rig.app.walletEntryState, WalletEntryState.opened);
      expect(rig.app.accountNameAvailable, isTrue);
    },
  );

  test('a late cancellation cannot settle a new removal attempt', () async {
    final first = Completer<RetirementStatus>();
    rig.retirement.onLaunch = (_) => first.future;
    rig.app.openRetirement();
    final original = rig.app.launchRetirement();
    await rig.app.closeRetirement();
    await original;
    final firstId = rig.retirement.launches.single;
    expect(rig.retirement.cancellations, [firstId]);

    final second = Completer<RetirementStatus>();
    rig.retirement.onLaunch = (_) => second.future;
    rig.app.openRetirement();
    final current = rig.app.launchRetirement();
    expect(rig.retirement.launches, hasLength(2));
    expect(rig.retirement.launches.last, isNot(firstId));

    first.complete(RetirementStatus.cancelled);
    await settle();
    expect(rig.app.stage, AppStage.retirement);
    expect(rig.app.retirementBusy, isTrue);
    expect(rig.app.retirementMessage, isNull);
    expect(rig.app.launchRetirement(), same(current));

    second.complete(RetirementStatus.cancelled);
    await current;
    expect(rig.app.retirementMessage, AppMessage.removalCancelled);
    expect(rig.app.retirementBusy, isFalse);
    expect(rig.retirement.cancellations, [firstId]);
  });

  test('duplicate close joins one exact cancel before navigation', () async {
    final launch = Completer<RetirementStatus>(),
        cancel = Completer<RetirementStatus>();
    rig.retirement.onLaunch = (_) => launch.future;
    rig.retirement.onCancel = (_) => cancel.future;
    rig.app.openRetirement();
    final pending = rig.app.launchRetirement();
    final first = rig.app.closeRetirement(), second = rig.app.closeRetirement();
    await settle();
    expect(rig.retirement.cancellations, rig.retirement.launches);
    expect(rig.app.stage, AppStage.retirement);
    cancel.complete(RetirementStatus.cancelled);
    await Future.wait([pending, first, second]);
    expect(rig.app.stage, AppStage.shell);
    expect(rig.app.hasLockedVault, isTrue);
    launch.complete(RetirementStatus.cancelled);
    await settle();
    expect(rig.app.stage, AppStage.shell);
  });

  test(
    'query cleanup failure blocks without even requesting empty inventory',
    () async {
      rig.retirement.onLaunch = (_) =>
          Future.error(const NativeFailure('retirement_unconfirmed'));
      rig.retirement.onCancel = (_) =>
          Future.error(const NativeFailure('vault_storage'));
      final reads = rig.vault.inspections;
      rig.app.openRetirement();
      await rig.app.launchRetirement();
      expect(rig.vault.inspections, reads);
      expect(rig.app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
      expect(rig.app.canCheckRetirement, isFalse);
      expect(rig.app.canAttemptRecovery, isFalse);
    },
  );

  for (final purpose in ['request', 'address']) {
    test(
      '$purpose late cleanup failure blocks a pending removed receipt',
      () async {
        final (oldRead, fail) = await retiredChildCleanup(rig, purpose);
        final receipt = Completer<RetirementStatus>();
        rig.retirement.onLaunch = (_) => receipt.future;
        final reads = rig.vault.inspections;
        rig.app.openRetirement();
        final pending = rig.app.launchRetirement();
        await settle();
        fail();
        await oldRead;
        await settle();
        expect(
          purpose == 'request'
              ? rig.app.requests.hasCleanupFault
              : rig.app.addresses.hasCleanupFault,
          isTrue,
        );
        receipt.complete(RetirementStatus.removed);
        await pending;
        expect(rig.vault.inspections, reads);
        expect(rig.app.stage, AppStage.retirement);
        expect(rig.app.canCheckRetirement, isFalse);
        expect(rig.app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
      },
    );

    test(
      '$purpose late cleanup after cancelled retirement returns from guidance to storage status',
      () async {
        final (oldRead, fail) = await retiredChildCleanup(rig, purpose);
        rig.app.openRecoveryGuide();
        rig.app.openRetirement();
        final receipt = Completer<RetirementStatus>();
        rig.retirement.onLaunch = (_) => receipt.future;
        final pending = rig.app.launchRetirement();
        fail();
        await oldRead;
        await settle();
        receipt.complete(RetirementStatus.cancelled);
        await pending;
        await rig.app.closeRetirement();
        expect(rig.app.stage, AppStage.recoveryGuide);
        final reads = rig.vault.inspections;
        await rig.app.closeRecoveryGuide();
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
        expect(rig.vault.inspections, reads);
      },
    );
  }

  for (final purpose in ['account', 'request', 'address']) {
    for (final afterProof in [false, true]) {
      test(
        '$purpose late fault survives cancellation but exact removal retires it, afterReceipt=$afterProof',
        () async {
          late void Function() fail;
          late Future<void> oldRead;
          if (purpose == 'account') {
            final read = Completer<AccountDisplay>();
            rig.account.onReveal = () => read.future;
            rig.app.openAccountReveal();
            rig.app.acknowledgeAccount(true);
            oldRead = rig.app.revealAccount();
            fail = () => read.completeError(const CustodyFault.corrupt());
            await settle();
            await rig.app.closeAccountReveal();
          } else if (purpose == 'request') {
            final read = Completer<SharedSpendScanSession>();
            rig.request.onStart = (_) => read.future;
            oldRead = rig.app.openRequestReview();
            fail = () => read.completeError(const CustodyFault.corrupt());
            await settle();
            await rig.app.closeRequestReview();
          } else {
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
            oldRead = Future<void>.value();
            fail = () => read.completeError(const CustodyFault.corrupt());
            await settle();
            await rig.app.closeAddressCheck();
          }
          rig.app.openRetirement();
          if (!afterProof) {
            fail();
            await oldRead;
            await settle();
            expect(rig.app.custodyFault, isNotNull);
            await rig.app.launchRetirement();
            await rig.app.closeRetirement();
            expect(rig.app.stage, AppStage.storageBlocked);
            expect(rig.app.custodyFault, isNotNull);
            rig.app.openRetirement();
          }
          rig.retirement.onLaunch = (_) async => RetirementStatus.removed;
          await rig.app.launchRetirement();
          expect(rig.app.stage, AppStage.walletRemoved);
          if (afterProof) {
            fail();
            await oldRead;
            await settle();
          }
          expect(rig.app.custodyFault, isNull);
          expect(rig.app.stage, AppStage.walletRemoved);
        },
      );
    }
  }

  for (final (code, expectedFault, expectedProblem) in [
    (
      CredentialFailureCode.custodyCorrupt,
      CustodyFaultKind.corrupt,
      VaultProblemKind.corrupt,
    ),
    (
      CredentialFailureCode.custodyMissing,
      CustodyFaultKind.missing,
      VaultProblemKind.missing,
    ),
  ]) {
    test(
      'removal credential ${code.name} routes to storageBlocked and preserves recovery guide across background lock',
      () async {
        const channel = MethodChannel('com.keplr.vizor.vault/native');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        addTearDown(() => mockCredentialMethods(messenger, channel, null));
        await rig.dispose();
        rig = RetirementRig(
          retirementService: PlatformRetirementClient(
            credentialOperations: _ThrowingCredentialRunner(code),
          ),
        );
        await rig.app.refreshInventory();
        mockCredentialMethods(messenger, channel, (call) async {
          final arguments = call.arguments as Map;
          final id = arguments['id'] as String;
          if (call.method == 'launchVaultRetirement') {
            return {'version': 1, 'id': id, 'status': 'cancelled'};
          }
          if (call.method == 'cancelVaultRetirement') {
            return {'version': 1, 'id': id, 'status': 'absent'};
          }
          throw MissingPluginException(call.method);
        });

        rig.app.openRetirement();
        await rig.app.launchRetirement();

        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.custodyFault?.kind, expectedFault);
        expect(rig.app.storageProblem.kind, expectedProblem);
        expect(rig.app.privacyLockFailure, isFalse);
        expect(rig.app.canCheckRetirement, isFalse);
        expect(rig.app.retirementBusy, isFalse);
        expect(rig.app.accountNameAvailable, isFalse);
        expect(rig.app.canAttemptRecovery, isFalse);

        rig.app.openRecoveryGuide(topic: RecoveryTopic.deviceFault);
        rig.app.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
        expect(rig.app.stage, AppStage.recoveryGuide);
        expect(rig.app.guideFromStorage, isTrue);

        rig.walletSelections.retire(1);
        rig.app.onLifecycle(AppLifecycleState.hidden);
        rig.app.onLifecycle(AppLifecycleState.paused);
        rig.app.onLifecycle(AppLifecycleState.resumed);
        await settle();
        expect(rig.app.hasViewingContext, isFalse);
        expect(rig.app.stage, AppStage.recoveryGuide);

        await rig.app.closeRecoveryGuide();
        expect(rig.app.stage, AppStage.storageBlocked);
        expect(rig.app.storageProblem.kind, expectedProblem);
        expect(rig.app.privacyLockFailure, isFalse);
      },
    );
  }
}
