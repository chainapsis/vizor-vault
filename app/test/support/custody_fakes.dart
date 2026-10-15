import 'dart:async';

import 'package:seal/data/account_service.dart';
import 'package:seal/data/adoption_service.dart';
import 'package:seal/data/native_service.dart';
import 'package:seal/data/recovery_service.dart';
import 'package:seal/data/vault_service.dart';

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
  Future<VaultInventory> Function()? onInspect;
  int inspections = 0;
  int authenticatedInspections = 0;
  Future<void> Function()? onVerifyNetwork;
  @override
  Future<void> verifyNetwork() async => await onVerifyNetwork?.call();
  @override
  Future<VaultInventory> inspect() async {
    authenticatedInspections++;
    return onInspect == null ? await inventory() : await onInspect!();
  }

  @override
  Future<VaultInventory> inventory() async {
    inspections++;
    if (onInventory != null) return onInventory!();
    return VaultInventory.fromNative({
      'version': 1,
      'state': state.name,
      if (profile != null) 'profile': profile,
      'recoveryEligible': recoveryEligible ?? state == VaultState.locked,
    });
  }
}

class RecordingAdoptionService implements AdoptionService {
  RecordingAdoptionService({this.isSupported = true});

  @override
  final bool isSupported;
  final launches = <String>[];
  final cancellations = <String>[];
  Future<void> Function(String id)? onLaunch;
  Future<void> Function(String id)? onCancel;

  @override
  Future<void> launch(String id) async {
    launches.add(id);
    await onLaunch?.call(id);
  }

  @override
  Future<void> cancel(String id) async {
    cancellations.add(id);
    await onCancel?.call(id);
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
  String profile = 'android-strongbox';
  String status = 'available';
  final calls = <Map<String, dynamic>>[];
  @override
  Future<Map<String, dynamic>> call(Map<String, dynamic> command) async {
    calls.add(Map.of(command));
    return {'ok': true};
  }

  @override
  Future<Map<String, dynamic>> probe() async => {
    'platform': 'android',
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
        'hardwareAuthentication': true,
      },
    ],
  };
}
