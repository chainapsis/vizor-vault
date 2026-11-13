import 'dart:async';

import 'package:vault/data/account_service.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/privacy_events.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/vault_service.dart';

class RecordingWalletSelectionEvents implements WalletSelectionEvents {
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

class RecordingAccountService implements AccountService {
  final privacy = StreamController<String>.broadcast(sync: true);
  final reveals = <String>[];
  final cancellations = <String>[];
  Future<AccountDisplay> Function()? onReveal;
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
  Future<void> cancel(String id) async {
    cancellations.add(id);
    await onCancel?.call();
  }
}

class MemoryVaultService implements VaultService {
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
  int walletAdditions = 0;
  Future<WalletAdditionResult> Function()? onBeginAddition;
  @override
  Future<WalletAdditionResult> beginWalletAddition() async {
    walletAdditions++;
    return await onBeginAddition?.call() ?? WalletAdditionResult.locked;
  }

  int walletLocks = 0;
  @override
  Future<void> lockWallet() async {
    walletLocks++;
    await onLock?.call();
  }

  @override
  Future<PasscodeChangeOutcome> changePasscode(String id) async =>
      await onChangePasscode?.call(id) ?? PasscodeChangeOutcome.cancelled;
  @override
  Future<PasscodeChangeOutcome> cancelPasscodeChange(String id) async =>
      await onCancelPasscodeChange?.call(id) ?? PasscodeChangeOutcome.cancelled;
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

class RecordingRecoveryService implements RecoveryService {
  final calls = <(RecoveryMode, RecoveryProfile)>[];
  Future<RecoveryOutcome> Function()? onLaunch;
  @override
  Future<RecoveryOutcome> launch(
    RecoveryMode mode,
    RecoveryProfile profile,
  ) async {
    calls.add((mode, profile));
    return onLaunch == null ? RecoveryOutcome.cancelled : await onLaunch!();
  }
}

class CustodyObservationNative implements NativeService {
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
