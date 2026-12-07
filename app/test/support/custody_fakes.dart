import 'dart:async';

import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

class RecordingWalletSelectionEvents implements WalletSelectionEventClient {
  final events = StreamController<WalletSelectionRetirement>.broadcast(
    sync: true,
  );
  @override
  Stream<WalletSelectionRetirement> get walletSelectionsRetired =>
      events.stream;
  WalletSelectionRetirement retire(int epoch, {bool forAddition = false}) {
    final event = WalletSelectionRetirement(epoch, forAddition: forAddition);
    events.add(event);
    return event;
  }

  Future<void> close() => events.close();
}

class RecordingAccountService implements ReceiveAddressAccountClient {
  final privacy = StreamController<String>.broadcast(sync: true);
  final reveals = <String>[];
  final receiveAddressReveals = <String>[];
  final cancellations = <String>[];
  Future<AccountDisplay> Function()? onReveal;
  Future<AccountDisplay> Function()? onReceiveAddressReveal;
  Future<void> Function()? onCancel;

  @override
  Stream<String> get privacyRevocations => privacy.stream;
  @override
  Future<AccountDisplay> reveal(String id) async {
    reveals.add(id);
    if (onReveal == null) throw const NativeFailure('vault_denied');
    return onReveal!();
  }

  @override
  Future<AccountDisplay> revealReceiveAddress(String id) async {
    receiveAddressReveals.add(id);
    if (onReceiveAddressReveal == null) {
      throw const NativeFailure('vault_unavailable');
    }
    return onReceiveAddressReveal!();
  }

  @override
  Future<void> cancel(String id) async {
    cancellations.add(id);
    await onCancel?.call();
  }
}

class MemoryVaultService implements VaultClient {
  MemoryVaultService({
    this.state = VaultState.empty,
    this.profile,
    this.recoveryEligible,
  });
  VaultState state;
  String? profile;
  bool? recoveryEligible;
  Future<VaultInventory> Function()? onInventory;
  Future<bool> Function()? onCapacityReached;
  bool capacityReachedValue = false;
  int capacityReads = 0;
  @override
  Future<bool> capacityReached() async {
    capacityReads++;
    return onCapacityReached == null
        ? capacityReachedValue
        : await onCapacityReached!();
  }

  Future<VaultInventory> Function()? onInspect;
  Future<VaultEntryResult> Function()? onEntry;
  Future<void> Function()? onLock;
  Future<PasscodeChangeOutcome> Function(String)? onChangePasscode;
  Future<PasscodeChangeOutcome> Function(String)? onCancelPasscodeChange;
  Future<void> Function()? onConfigureBiometrics;
  int walletAdditions = 0;
  final additionPublicFrames = <bool>[];
  Future<WalletAdditionResult> Function()? onBeginAddition;
  @override
  Future<WalletAdditionResult> beginWalletAddition({
    bool publicFramePainted = false,
  }) async {
    walletAdditions++;
    additionPublicFrames.add(publicFramePainted);
    return await onBeginAddition?.call() ?? WalletAdditionResult.locked;
  }

  int walletLocks = 0;
  @override
  Future<void> lockWallet({bool publicFramePainted = false}) async {
    walletLocks++;
    await onLock?.call();
  }

  @override
  Future<PasscodeChangeOutcome> changePasscode(String id) async =>
      await onChangePasscode?.call(id) ?? PasscodeChangeOutcome.cancelled;
  @override
  Future<PasscodeChangeOutcome> cancelPasscodeChange(String id) async =>
      await onCancelPasscodeChange?.call(id) ?? PasscodeChangeOutcome.cancelled;
  VaultUnlockSettings unlockSettings = const VaultUnlockSettings(
    usesPassword: false,
    biometricName: 'Biometrics',
    biometricEnabled: false,
    biometricAvailable: true,
  );
  Future<VaultUnlockSettings> Function()? onReadUnlockSettings;
  int unlockSettingsReads = 0;

  @override
  Future<VaultUnlockSettings> readUnlockSettings() async {
    unlockSettingsReads++;
    return await onReadUnlockSettings?.call() ?? unlockSettings;
  }

  @override
  Future<void> configureBiometrics() async => onConfigureBiometrics?.call();
  VaultSigningSettings signingSettings = const VaultSigningSettings(
    usesPassword: false,
    biometricName: 'Biometrics',
    biometricEnabled: false,
    biometricAvailable: true,
    policy: VaultSigningPolicy.credential,
  );
  Future<VaultSigningSettings> Function()? onReadSigningSettings;
  Future<VaultSigningConfigurationOutcome> Function(VaultSigningPolicy)?
  onConfigureSigningSettings;
  int signingSettingsReads = 0;
  final signingSettingsChanges = <VaultSigningPolicy>[];

  @override
  Future<VaultSigningSettings> readSigningSettings() async {
    signingSettingsReads++;
    return await onReadSigningSettings?.call() ?? signingSettings;
  }

  @override
  Future<VaultSigningConfigurationOutcome> configureSigningSettings(
    VaultSigningPolicy policy,
  ) async {
    signingSettingsChanges.add(policy);
    return await onConfigureSigningSettings?.call(policy) ??
        VaultSigningConfigurationOutcome.cancelled;
  }

  bool setupInterrupted = false;
  int setupInterruptionAcknowledgements = 0;
  Future<void> Function()? onAcknowledgeSetupInterruption;
  @override
  Future<void> acknowledgeSetupInterruption() async {
    await onAcknowledgeSetupInterruption?.call();
    setupInterruptionAcknowledgements++;
    setupInterrupted = false;
  }

  int inspections = 0;
  int authenticatedInspections = 0;
  Future<void> Function()? onVerifyNetwork;
  @override
  Future<void> verifyNetwork() async => await onVerifyNetwork?.call();
  @override
  Future<VaultEntryResult> inspect() async {
    authenticatedInspections++;
    if (onEntry != null) return onEntry!();
    final observed = onInspect == null
        ? await _readInventory()
        : await onInspect!();
    return observed.state == VaultState.locked
        ? VaultEntryOpened(observed)
        : VaultEntryObserved(observed);
  }

  @override
  Future<VaultInventory> inventory() async {
    inspections++;
    return _readInventory();
  }

  Future<VaultInventory> _readInventory() async {
    if (onInventory != null) return onInventory!();
    return VaultInventory.fromNative({
      'version': 1,
      'state': state.name,
      if (profile != null) 'profile': profile,
      'recoveryEligible': recoveryEligible ?? state == VaultState.locked,
      if (setupInterrupted) 'setupInterruption': 'vault_recovery_interrupted',
    });
  }
}

class RecordingRecoveryService implements RecoveryClient {
  final calls = <(RecoveryMode, RecoveryProfile)>[];
  Future<RecoveryOutcome> Function()? onLaunch;
  int _generation = 0;
  final _launches = <int, (RecoveryMode, RecoveryProfile)>{};
  final _pending = <int, Future<RecoveryOutcome>>{};
  final _receipts = <int, SetupFlowSnapshot>{};
  final _terminationWaiters = <int, Completer<SetupFlowSnapshot>>{};

  @override
  Future<SetupFlowSnapshot> begin(
    String id,
    RecoveryMode mode,
    RecoveryProfile profile,
  ) async {
    final generation = ++_generation;
    _launches[generation] = (mode, profile);
    return SetupFlowSnapshot(
      id: id,
      generation: generation,
      revision: 1,
      phase: SetupFlowPhase.lockChoice,
      method: SetupCredentialMethod.pin,
      useBiometrics: false,
      biometricName: 'Fingerprint',
      biometricAvailability: SetupBiometricAvailability.available,
    );
  }

  SetupFlowSnapshot _result(SetupFlowSnapshot owner, RecoveryOutcome outcome) {
    final result = SetupFlowSnapshot(
      id: owner.id,
      generation: owner.generation,
      revision: owner.revision! + 2,
      phase: switch (outcome) {
        RecoveryOutcome.completed => SetupFlowPhase.completed,
        RecoveryOutcome.cancelled => SetupFlowPhase.cancelled,
        RecoveryOutcome.cancelledAfterBackupExhaustion =>
          SetupFlowPhase.cancelledAfterBackupExhaustion,
        RecoveryOutcome.capacityReached => SetupFlowPhase.failed,
      },
      code: outcome == RecoveryOutcome.capacityReached
          ? 'vault_wallet_full'
          : null,
    );
    final waiter = _terminationWaiters[owner.generation];
    if (waiter != null && !waiter.isCompleted) waiter.complete(result);
    return result;
  }

  @override
  Future<SetupFlowSnapshot> awaitTermination(SetupFlowSnapshot owner) async =>
      _receipts[owner.generation] ??
      await _terminationWaiters
          .putIfAbsent(owner.generation, Completer<SetupFlowSnapshot>.new)
          .future;

  @override
  Future<SetupFlowSnapshot> continueFlow(
    SetupFlowSnapshot frame,
    SetupCredentialMethod method,
    bool useBiometrics,
  ) async {
    calls.add(_launches[frame.generation]!);
    final pending = _pending[frame.generation] = Future.sync(
      () => onLaunch?.call() ?? RecoveryOutcome.cancelled,
    );
    final result = _result(frame, await pending);
    return _receipts[frame.generation] = result;
  }

  @override
  Future<SetupFlowSnapshot> cancel(SetupFlowSnapshot owner) async {
    if (_receipts[owner.generation] case final receipt?) return receipt;
    if (_pending[owner.generation] case final pending?) {
      try {
        return _receipts[owner.generation] = _result(owner, await pending);
      } catch (_) {
        // Native accepted work drained without publication before cancellation.
      }
    }
    return _receipts[owner.generation] = _result(
      owner,
      RecoveryOutcome.cancelled,
    );
  }

  @override
  Future<SetupFlowSnapshot> continueBackup(
    SetupFlowSnapshot frame,
    SetupBackupAction action,
  ) async =>
      throw StateError('Unexpected public backup action in this fixture');

  @override
  Future<SetupFlowSnapshot> awaitCompletion(SetupFlowSnapshot saving) async =>
      throw StateError('Unexpected saving wait in this fixture');

  @override
  Future<SetupFlowSnapshot> read(SetupFlowSnapshot owner) async =>
      _receipts[owner.generation] ?? owner;
}

class CustodyObservationNative implements CapabilityClient {
  String platform = 'android';
  String profile = 'android-strongbox';
  String status = 'available';
  Future<Map<String, dynamic>> Function()? onProbe;
  int probeCalls = 0;

  @override
  Future<Map<String, dynamic>> probe() async {
    probeCalls++;
    if (onProbe != null) return onProbe!();
    return {
      'platform': platform,
      'status': status,
      'physicalValidation': false,
      'details': ['Synthetic runtime observation only.'],
      'profiles': [
        {
          'id': profile,
          'status': status,
          'reason': 'Synthetic runtime observation only.',
          'securityLevel': profile == 'android-tee'
              ? 'trusted_environment'
              : 'strongbox',
        },
      ],
    };
  }
}
