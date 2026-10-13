import 'dart:async';

import 'package:flutter/foundation.dart';

import '../data/native_service.dart';
import '../data/recovery_service.dart';
import '../data/vault_service.dart';
import 'seal_controller.dart';

enum AppStage {
  loading,
  storageBlocked,
  welcome,
  checklist,
  protection,
  shell,
  syntheticReview,
}

enum AppSection { home, security, settings }

class AppController extends ChangeNotifier {
  AppController(
    this.signer, {
    VaultService? vaultService,
    RecoveryService? recoveryService,
    AppStage initialStage = AppStage.loading,
  }) : _vault = vaultService ?? PlatformVaultService(),
       _recovery = recoveryService ?? PlatformRecoveryService(),
       stage = initialStage {
    signer.addListener(_forwardSignerChange);
  }

  final SealController signer;
  final VaultService _vault;
  final RecoveryService _recovery;
  AppStage stage;
  AppSection section = AppSection.home;
  VaultInventory? inventory;
  RecoveryProfile? selectedProfile;
  String? recoveryMessage;
  bool inventoryBusy = false;
  bool recoveryBusy = false;
  final Set<int> _checkedPreparationItems = <int>{};
  int? preparationErrorIndex;
  var _navigationEpoch = 0;
  var _inventoryEpoch = 0;
  var _disposed = false;
  var _active = true;
  Completer<void>? _resume;
  RecoveryProfile? _expectedCreatedProfile;
  bool _setupCleanupFault = false;
  bool _returnToPreviewAfterInventory = false;

  bool get busy => signer.busy || inventoryBusy || recoveryBusy || !_active;
  bool get hasLockedVault => inventory?.state == VaultState.locked;
  List<RecoveryProfile> get recoveryProfiles =>
      signer.capability?.recoveryProfiles ?? const [];
  bool get canAttemptRecovery =>
      !busy &&
      !_setupCleanupFault &&
      _expectedCreatedProfile == null &&
      inventory?.state == VaultState.empty &&
      selectedProfile != null &&
      recoveryProfiles.contains(selectedProfile) &&
      signer.review == null &&
      signer.scanHandle == null &&
      (stage == AppStage.protection || stage == AppStage.shell);

  void setActive(bool active) {
    if (_disposed) return;
    _active = active;
    if (!active) {
      ++_inventoryEpoch;
      inventoryBusy = false;
    } else {
      _resume?.complete();
      _resume = null;
      if (!recoveryBusy && stage != AppStage.syntheticReview) {
        unawaited(refreshInventory());
      }
    }
    notifyListeners();
  }

  Future<void> refreshInventory() async {
    if (_disposed || !_active || inventoryBusy || recoveryBusy) return;
    await _readInventory();
  }

  Future<bool> _readInventory() async {
    final epoch = ++_inventoryEpoch;
    final routeOnLoad =
        stage == AppStage.loading || stage == AppStage.storageBlocked;
    inventoryBusy = true;
    notifyListeners();
    VaultInventory? observed;
    try {
      observed = await _vault.inventory();
    } catch (_) {
      /* Stable unavailable UI; no provider detail. */
    }
    if (_disposed || !_active || epoch != _inventoryEpoch) return false;
    inventoryBusy = false;
    inventory = observed;
    if (_setupCleanupFault) {
      stage = AppStage.storageBlocked;
    } else if (_expectedCreatedProfile != null) {
      if (observed?.state == VaultState.locked &&
          observed?.profile == _expectedCreatedProfile!.wireId) {
        _expectedCreatedProfile = null;
        section = AppSection.home;
        stage = AppStage.shell;
        recoveryMessage =
            'Vault setup completed. Keep your recovery backup safe.';
      } else {
        stage = AppStage.storageBlocked;
        recoveryMessage = 'Vault setup could not be verified. Keep your recovery backup. Inspect storage again before continuing.';
      }
    } else if (observed == null ||
        !const {VaultState.empty, VaultState.locked}.contains(observed.state)) {
      stage = AppStage.storageBlocked;
    } else if (routeOnLoad) {
      stage =
          observed.state == VaultState.locked || _returnToPreviewAfterInventory
          ? AppStage.shell
          : AppStage.welcome;
      _returnToPreviewAfterInventory = false;
    } else if (observed.state == VaultState.locked &&
        stage != AppStage.syntheticReview) {
      stage = AppStage.shell;
    }
    notifyListeners();
    return true;
  }

  void selectRecoveryProfile(RecoveryProfile profile) {
    if (busy ||
        inventory?.state != VaultState.empty ||
        !recoveryProfiles.contains(profile)) {
      return;
    }
    selectedProfile = profile;
    recoveryMessage = null;
    notifyListeners();
  }

  Future<void> launchRecovery(RecoveryMode mode) async {
    if (!canAttemptRecovery) return;
    final profile = selectedProfile!;
    recoveryBusy = true;
    recoveryMessage = null;
    notifyListeners();
    try {
      // Clear a previous non-secret review before the native modal takes custody.
      // Recovery has its own channel, so lifecycle reset is never queued behind it.
      await signer.cancel();
      if (_disposed || !_active) return;
      final outcome = await _recovery.launch(mode, profile);
      if (_disposed) return;
      if (outcome == RecoveryOutcome.completed) {
        _expectedCreatedProfile = profile;
      } else {
        recoveryMessage = 'Vault setup cancelled.';
      }
    } on NativeFailure catch (failure) {
      if (failure.code == 'vault_storage') _setupCleanupFault = true;
      if (!_disposed) {
        recoveryMessage = switch (failure.code) {
          'vault_expired' => 'Setup expired. Start again in a private space.',
          'vault_denied' =>
            'Device authentication was denied. Your vault was not confirmed.',
          'vault_storage' => 'Storage cleanup could not be confirmed. Close and reopen the app before another setup attempt.',
          _ => 'Vault setup did not complete. Inspect storage before trying again.',
        };
      }
    } catch (_) {
      if (!_disposed) recoveryMessage = 'Vault setup did not complete. Inspect storage before trying again.';
    } finally {
      while (!_disposed) {
        if (!_active) {
          _resume ??= Completer<void>();
          await _resume!.future;
        }
        if (_disposed || await _readInventory()) break;
      }
      if (!_disposed) {
        recoveryBusy = false;
        notifyListeners();
      }
    }
  }

  bool isPreparationChecked(int index) =>
      _checkedPreparationItems.contains(index);

  bool get preparationComplete => _checkedPreparationItems.length == 4;

  void begin() {
    if (busy) return;
    stage = AppStage.checklist;
    notifyListeners();
  }

  void setPreparationItem(int index, {required bool checked}) {
    if (busy || index < 0 || index >= 4) return;
    if (checked) {
      _checkedPreparationItems.add(index);
      if (preparationErrorIndex == index) preparationErrorIndex = null;
    } else {
      _checkedPreparationItems.remove(index);
    }
    notifyListeners();
  }

  void inspectProtection() {
    if (busy) return;
    if (!preparationComplete) {
      preparationErrorIndex = List.generate(
        4,
        (index) => index,
      ).firstWhere((index) => !_checkedPreparationItems.contains(index));
      notifyListeners();
      return;
    }
    preparationErrorIndex = null;
    stage = AppStage.protection;
    notifyListeners();
  }

  Future<void> runCapabilityProbe() async {
    if (busy) return;
    await signer.probe();
    if (_disposed) return;
    if (!recoveryProfiles.contains(selectedProfile)) selectedProfile = null;
    // TEE is always an explicit choice, including on phones without StrongBox.
    if (selectedProfile == null &&
        recoveryProfiles.contains(RecoveryProfile.androidStrongBox)) {
      selectedProfile = RecoveryProfile.androidStrongBox;
    } else if (selectedProfile == null &&
        recoveryProfiles.contains(RecoveryProfile.iosKeychain)) {
      selectedProfile = RecoveryProfile.iosKeychain;
    }
    notifyListeners();
  }

  void openLimitedShell() {
    if (signer.capability == null || busy) return;
    section = AppSection.home;
    stage = AppStage.shell;
    notifyListeners();
  }

  void selectSection(AppSection value) {
    if (busy) return;
    section = value;
    notifyListeners();
  }

  void openSyntheticReview() {
    if (busy) return;
    stage = AppStage.syntheticReview;
    notifyListeners();
  }

  Future<void> closeSyntheticReview() async {
    if (recoveryBusy) return;
    final navigationEpoch = ++_navigationEpoch;
    await signer.cancel();
    if (_disposed || navigationEpoch != _navigationEpoch) return;
    _returnToPreviewAfterInventory = true;
    stage = AppStage.loading;
    notifyListeners();
    await refreshInventory();
  }

  Future<void> goBack() async {
    if (busy) return;
    switch (stage) {
      case AppStage.loading:
      case AppStage.storageBlocked:
      case AppStage.welcome:
        return;
      case AppStage.checklist:
        stage = AppStage.welcome;
      case AppStage.protection:
        stage = AppStage.checklist;
      case AppStage.shell:
        if (!hasLockedVault) stage = AppStage.protection;
      case AppStage.syntheticReview:
        await closeSyntheticReview();
        return;
    }
    notifyListeners();
  }

  void _forwardSignerChange() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    ++_navigationEpoch;
    ++_inventoryEpoch;
    _resume?.complete();
    _resume = null;
    signer.removeListener(_forwardSignerChange);
    super.dispose();
  }
}
