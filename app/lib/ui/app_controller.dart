import 'dart:async';

import 'package:flutter/widgets.dart';

import '../data/account_service.dart';
import '../data/address_service.dart';
import '../data/camera_service.dart';
import '../data/native_service.dart';
import '../data/privacy_events.dart';
import '../data/phrase_service.dart';
import '../data/recovery_service.dart';
import '../data/review_scan_service.dart';
import '../data/vault_service.dart';
import 'seal_controller.dart';
import 'request_controller.dart';
import 'address_controller.dart';

enum AppStage {
  loading,
  storageBlocked,
  welcome,
  checklist,
  protection,
  shell,
  syntheticReview,
  accountReveal,
  requestReview,
  addressCheck,
  phraseView,
}

enum AppSection { home, security, settings }

Duration Function() _newAccountClock() {
  final watch = Stopwatch()..start();
  return () => watch.elapsed;
}

class AppController extends ChangeNotifier {
  AppController(
    this.signer, {
    VaultService? vaultService,
    RecoveryService? recoveryService,
    PhraseService? phraseService,
    AccountService? accountService,
    ReviewScanService? reviewScanService,
    CameraService? requestCameraService,
    AddressService? addressService,
    CameraService? addressCameraService,
    Future<void> Function()? waitForHiddenFrame,
    Duration Function()? accountNow,
    AppStage initialStage = AppStage.loading,
  }) : _vault = vaultService ?? PlatformVaultService(),
       _recovery = recoveryService ?? PlatformRecoveryService(),
       _phrase = phraseService ?? PlatformPhraseService(),
       _account = accountService ?? PlatformAccountService(),
       _waitForHiddenFrame = waitForHiddenFrame ?? Future<void>.value,
       _accountNow = accountNow ?? _newAccountClock(),
       requests = RequestController(
         reviewScanService ?? PlatformReviewScanService(),
         camera: requestCameraService,
         waitForHiddenFrame: waitForHiddenFrame ?? Future<void>.value,
       ),
       addresses = AddressController(
         addressService ?? PlatformAddressService(),
         camera: addressCameraService,
         waitForHiddenFrame: waitForHiddenFrame ?? Future<void>.value,
       ),
       stage = initialStage {
    signer.addListener(_forwardSignerChange);
    requests.addListener(_forwardSignerChange);
    addresses.addListener(_forwardSignerChange);
    _privacySubscription = _account.privacyRevocations.listen((id) {
      if (!_disposed && stage == AppStage.accountReveal && id == _accountId) {
        unawaited(closeAccountReveal());
      }
    });
  }

  final SealController signer;
  final RequestController requests;
  final AddressController addresses;
  final VaultService _vault;
  final RecoveryService _recovery;
  final PhraseService _phrase;
  final AccountService _account;
  final Future<void> Function() _waitForHiddenFrame;
  final Duration Function() _accountNow;
  static const _accountLifetime = Duration(seconds: 120);
  static const _accountExpiredMessage =
      'Account reveal expired. Authenticate again to show a new QR.';
  StreamSubscription<String>? _privacySubscription;
  AppStage stage;
  AppSection section = AppSection.home;
  VaultInventory? inventory;
  RecoveryProfile? selectedProfile;
  String? recoveryMessage;
  bool inventoryBusy = false;
  bool recoveryBusy = false;
  bool phraseBusy = false;
  bool phraseAcknowledged = false;
  String? phraseMessage;
  String? _phraseId;
  int _phraseEpoch = 0;
  bool _phraseClosing = false;
  bool accountBusy = false;
  bool accountAcknowledged = false;
  AccountDisplay? accountDisplay;
  AccountDisplay? _pendingAccountDisplay;
  String? accountMessage;
  String? _accountId;
  int _accountEpoch = 0;
  Timer? _accountTimeout;
  bool _accountClosing = false;
  final Set<int> _checkedPreparationItems = <int>{};
  int? preparationErrorIndex;
  var _navigationEpoch = 0;
  var _inventoryEpoch = 0;
  var _disposed = false;
  var _active = true;
  Completer<void>? _resume;
  RecoveryProfile? _expectedCreatedProfile;
  String? _establishedProfile;
  bool _establishedInventoryFault = false;
  bool _setupCleanupFault = false;
  bool _returnToPreviewAfterInventory = false;

  bool get busy =>
      signer.busy ||
      inventoryBusy ||
      recoveryBusy ||
      phraseBusy ||
      accountBusy ||
      requests.busy ||
      requests.hasCleanupFault ||
      addresses.busy ||
      addresses.hasCleanupFault ||
      !_active;
  bool get hasLockedVault =>
      !_setupCleanupFault &&
      _expectedCreatedProfile == null &&
      inventory?.state == VaultState.locked &&
      (_establishedProfile == null ||
          inventory?.profile == _establishedProfile);
  List<RecoveryProfile> get recoveryProfiles =>
      signer.capability?.recoveryProfiles ?? const [];
  bool get canAttemptRecovery =>
      !busy &&
      !_setupCleanupFault &&
      _expectedCreatedProfile == null &&
      _establishedProfile == null &&
      inventory?.state == VaultState.empty &&
      selectedProfile != null &&
      recoveryProfiles.contains(selectedProfile) &&
      signer.review == null &&
      signer.scanHandle == null &&
      !requests.hasOwner &&
      !requests.hasCleanupFault &&
      !addresses.hasOwner &&
      !addresses.hasCleanupFault &&
      (stage == AppStage.protection || stage == AppStage.shell);

  void setActive(bool active) {
    if (_disposed) return;
    _active = active;
    if (!active) {
      ++_inventoryEpoch;
      inventoryBusy = false;
      if (stage == AppStage.accountReveal && !accountBusy) {
        unawaited(closeAccountReveal());
      }
      if (stage == AppStage.phraseView && !phraseBusy) {
        phraseAcknowledged = false;
      }
    } else {
      _resume?.complete();
      _resume = null;
      if (!recoveryBusy &&
          !phraseBusy &&
          !accountBusy &&
          stage != AppStage.syntheticReview &&
          stage != AppStage.requestReview &&
          stage != AppStage.addressCheck &&
          stage != AppStage.phraseView &&
          stage != AppStage.accountReveal) {
        unawaited(refreshInventory());
      }
    }
    notifyListeners();
  }

  Future<void> refreshInventory() async {
    if (_disposed ||
        !_active ||
        inventoryBusy ||
        recoveryBusy ||
        phraseBusy ||
        accountBusy ||
        stage == AppStage.requestReview ||
        requests.hasOwner ||
        requests.hasCleanupFault ||
        stage == AppStage.addressCheck ||
        addresses.hasOwner ||
        addresses.hasCleanupFault) {
      return;
    }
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
    } else if (_establishedProfile != null &&
        (observed?.state != VaultState.locked ||
            observed?.profile != _establishedProfile)) {
      _establishedInventoryFault = true;
      stage = AppStage.storageBlocked;
      recoveryMessage = switch (observed?.state) {
        VaultState.empty => 'This app previously observed a protected vault. Its storage is now absent. Keep your recovery backup before taking any recovery steps.',
        VaultState.locked => 'The vault protection profile has changed. Keep your recovery backup and inspect this device before continuing.',
        _ => null,
      };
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
        stage != AppStage.syntheticReview &&
        stage != AppStage.requestReview &&
        stage != AppStage.accountReveal &&
        stage != AppStage.phraseView) {
      stage = AppStage.shell;
    }
    if (!_setupCleanupFault &&
        _expectedCreatedProfile == null &&
        observed?.state == VaultState.locked &&
        (_establishedProfile == null ||
            observed?.profile == _establishedProfile)) {
      _establishedProfile = observed!.profile;
      if (_establishedInventoryFault) recoveryMessage = null;
      _establishedInventoryFault = false;
    }
    notifyListeners();
    return true;
  }

  void selectRecoveryProfile(RecoveryProfile profile) {
    if (busy ||
        _setupCleanupFault ||
        _establishedProfile != null ||
        _expectedCreatedProfile != null ||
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

  void openPhraseView() {
    if (busy ||
        _setupCleanupFault ||
        !hasLockedVault ||
        stage != AppStage.shell) {
      return;
    }
    phraseAcknowledged = false;
    phraseMessage = null;
    stage = AppStage.phraseView;
    notifyListeners();
  }

  void acknowledgePhrase(bool value) {
    if (busy || stage != AppStage.phraseView) return;
    phraseAcknowledged = value;
    notifyListeners();
  }

  Future<void> launchPhraseView() async {
    if (busy ||
        !hasLockedVault ||
        !phraseAcknowledged ||
        stage != AppStage.phraseView ||
        _setupCleanupFault) {
      return;
    }
    final epoch = ++_phraseEpoch;
    final id = newPrivateOperationId();
    _phraseId = id;
    phraseBusy = true;
    phraseAcknowledged = false;
    phraseMessage = null;
    notifyListeners();
    try {
      await signer.cancel();
      if (_disposed || !_active || epoch != _phraseEpoch) return;
      final outcome = await _phrase.launch(id);
      if (_disposed || epoch != _phraseEpoch) return;
      phraseMessage = outcome == PhraseOutcome.closed
          ? 'Recovery words hidden.'
          : 'Phrase viewing cancelled.';
    } on NativeFailure catch (failure) {
      if (_disposed || epoch != _phraseEpoch) return;
      if (failure.code == 'vault_storage') _setupCleanupFault = true;
      if (!PlatformPhraseService.terminalFailures.contains(failure.code) &&
          failure.code != 'phrase_not_supported') {
        var uncertain = false;
        try {
          await _phrase.cancel(id);
        } catch (_) {
          uncertain = true;
        }
        if (_disposed || epoch != _phraseEpoch) return;
        if (uncertain) _setupCleanupFault = true;
      }
      phraseMessage = _setupCleanupFault
          ? 'Custody cleanup could not be confirmed. Close and reopen the app before continuing.'
          : switch (failure.code) {
              'vault_denied' => 'Device authentication was denied. Your recovery words were not shown.',
              'vault_expired' =>
                'Phrase viewing expired. Start again in a private space.',
              'vault_unavailable' || 'phrase_not_supported' =>
                'Phrase viewing is unavailable on this device.',
              _ => 'Phrase viewing did not complete. Try again while this app is active.',
            };
    } catch (_) {
      var uncertain = false;
      try {
        await _phrase.cancel(id);
      } catch (_) {
        uncertain = true;
      }
      if (_disposed || epoch != _phraseEpoch) return;
      if (uncertain) _setupCleanupFault = true;
      phraseMessage =
          'Phrase viewing did not complete. Inspect storage before continuing.';
    } finally {
      if (!_disposed && epoch == _phraseEpoch) {
        _phraseId = null;
        while (!_disposed && epoch == _phraseEpoch) {
          if (!_active) {
            _resume ??= Completer<void>();
            await _resume!.future;
          }
          if (_disposed || epoch != _phraseEpoch || await _readInventory()) {
            break;
          }
        }
        if (!_disposed && epoch == _phraseEpoch) {
          phraseBusy = false;
          if (_setupCleanupFault) stage = AppStage.storageBlocked;
          notifyListeners();
        }
      }
    }
  }

  Future<void> closePhraseView() async {
    if (_disposed || _phraseClosing || stage != AppStage.phraseView) return;
    _phraseClosing = true;
    ++_phraseEpoch;
    phraseBusy = true;
    phraseAcknowledged = false;
    final id = _phraseId;
    notifyListeners();
    try {
      if (id != null) await _phrase.cancel(id);
    } catch (_) {
      _setupCleanupFault = true;
    }
    if (_disposed) return;
    _phraseId = null;
    phraseBusy = false;
    _phraseClosing = false;
    stage = _setupCleanupFault ? AppStage.storageBlocked : AppStage.loading;
    if (_setupCleanupFault) recoveryMessage = 'Custody cleanup could not be confirmed. Close and reopen the app before continuing.';
    notifyListeners();
    await refreshInventory();
  }

  bool isPreparationChecked(int index) =>
      _checkedPreparationItems.contains(index);

  void openAccountReveal() {
    if (busy ||
        !hasLockedVault ||
        stage != AppStage.shell ||
        _setupCleanupFault) {
      return;
    }
    accountAcknowledged = false;
    accountMessage = null;
    stage = AppStage.accountReveal;
    notifyListeners();
  }

  void onLifecycle(AppLifecycleState state) {
    requests.onLifecycle(state);
    addresses.onLifecycle(state);
    setActive(state == AppLifecycleState.resumed);
  }

  void openRequestReview() {
    if (busy ||
        !hasLockedVault ||
        stage != AppStage.shell ||
        _setupCleanupFault ||
        requests.hasOwner) {
      return;
    }
    stage = AppStage.requestReview;
    notifyListeners();
  }

  void openAddressCheck() {
    if (busy ||
        !hasLockedVault ||
        stage != AppStage.shell ||
        _setupCleanupFault ||
        addresses.hasOwner ||
        requests.hasOwner) {
      return;
    }
    stage = AppStage.addressCheck;
    notifyListeners();
  }

  Future<void> closeAddressCheck() async {
    final epoch = ++_navigationEpoch;
    await addresses.close();
    if (_disposed || epoch != _navigationEpoch) return;
    if (addresses.hasCleanupFault) {
      _setupCleanupFault = true;
      recoveryMessage = AddressController.cleanupMessage;
      stage = AppStage.storageBlocked;
      notifyListeners();
      return;
    }
    stage = AppStage.loading;
    notifyListeners();
    await refreshInventory();
  }

  Future<void> closeRequestReview() async {
    final epoch = ++_navigationEpoch;
    await requests.close();
    if (_disposed || epoch != _navigationEpoch) return;
    if (requests.hasCleanupFault) {
      _setupCleanupFault = true;
      recoveryMessage = RequestController.cleanupMessage;
      stage = AppStage.storageBlocked;
      notifyListeners();
      return;
    }
    stage = AppStage.loading;
    notifyListeners();
    await refreshInventory();
  }

  void acknowledgeAccount(bool value) {
    if (busy || stage != AppStage.accountReveal || accountDisplay != null) {
      return;
    }
    accountAcknowledged = value;
    notifyListeners();
  }

  Future<void> revealAccount() async {
    if (busy ||
        !hasLockedVault ||
        !accountAcknowledged ||
        stage != AppStage.accountReveal ||
        accountDisplay != null ||
        _setupCleanupFault) {
      return;
    }
    final epoch = ++_accountEpoch;
    final id = newPrivateOperationId();
    final deadline = _accountNow() + _accountLifetime;
    _accountId = id;
    accountBusy = true;
    accountMessage = null;
    _accountTimeout = Timer(
      _accountLifetime,
      () => unawaited(
        closeAccountReveal(returnHome: false, message: _accountExpiredMessage),
      ),
    );
    notifyListeners();
    try {
      await signer.cancel();
      if (_disposed || epoch != _accountEpoch || !_active) return;
      if (_accountNow() >= deadline) {
        await closeAccountReveal(
          returnHome: false,
          message: _accountExpiredMessage,
        );
        return;
      }
      final display = await _account.reveal(id);
      if (_disposed ||
          epoch != _accountEpoch ||
          stage != AppStage.accountReveal) {
        display.close();
        return;
      }
      _pendingAccountDisplay = display;
      // A protected read may finish before Flutter receives the resumed event
      // from the OS prompt. Keep presentation hidden within the original window.
      while (!_disposed && epoch == _accountEpoch && !_active) {
        _resume ??= Completer<void>();
        await _resume!.future;
      }
      if (identical(_pendingAccountDisplay, display)) {
        _pendingAccountDisplay = null;
      }
      if (_disposed ||
          epoch != _accountEpoch ||
          !_active ||
          stage != AppStage.accountReveal) {
        display.close();
        return;
      }
      if (_accountNow() >= deadline) {
        display.close();
        await closeAccountReveal(
          returnHome: false,
          message: _accountExpiredMessage,
        );
        return;
      }
      accountDisplay = display;
    } on NativeFailure catch (failure) {
      if (!_disposed && epoch == _accountEpoch) {
        if (failure.code == 'vault_storage') {
          _setupCleanupFault = true;
          stage = AppStage.storageBlocked;
        }
        accountMessage = switch (failure.code) {
          'vault_expired' => _accountExpiredMessage,
          'vault_denied' || 'vault_cancelled' => 'Authentication was cancelled. Reveal the account only when you are ready.',
          'vault_storage' => 'Custody cleanup could not be confirmed. Close and reopen the app before continuing.',
          _ => 'The account could not be revealed. Keep your recovery backup and inspect this device before retrying.',
        };
      }
    } catch (_) {
      if (!_disposed && epoch == _accountEpoch) accountMessage = 'The account could not be revealed. Try again while this app is active.';
    } finally {
      if (!_disposed && epoch == _accountEpoch) {
        if (accountDisplay == null) {
          try {
            await _account.cancel(id);
          } catch (_) {
            _setupCleanupFault = true;
          }
          if (!_disposed && epoch == _accountEpoch) {
            _accountId = null;
            accountAcknowledged = false;
            _accountTimeout?.cancel();
            _accountTimeout = null;
            if (_setupCleanupFault) stage = AppStage.storageBlocked;
          }
        }
        if (!_disposed && epoch == _accountEpoch) {
          accountBusy = false;
          if (_setupCleanupFault) recoveryMessage = 'Custody cleanup could not be confirmed. Close and reopen the app before continuing.';
          notifyListeners();
        }
      }
    }
  }

  Future<void> closeAccountReveal({
    bool returnHome = true,
    String? message,
  }) async {
    if (_accountClosing ||
        (stage != AppStage.accountReveal && _accountId == null)) {
      return;
    }
    _accountClosing = true;
    final epoch = ++_accountEpoch;
    final id = _accountId;
    _accountId = null;
    _accountTimeout?.cancel();
    _accountTimeout = null;
    accountDisplay?.close();
    accountDisplay = null;
    _pendingAccountDisplay?.close();
    _pendingAccountDisplay = null;
    _resume?.complete();
    _resume = null;
    accountAcknowledged = false;
    accountMessage = message;
    accountBusy = id != null;
    if (returnHome) stage = AppStage.loading;
    if (!_disposed) notifyListeners();
    try {
      await _waitForHiddenFrame();
      if (id != null) await _account.cancel(id);
    } catch (_) {
      _setupCleanupFault = true;
    }
    _accountClosing = false;
    if (_disposed || epoch != _accountEpoch) return;
    accountBusy = false;
    if (_setupCleanupFault) {
      stage = AppStage.storageBlocked;
      recoveryMessage = 'Custody cleanup could not be confirmed. Close and reopen the app before continuing.';
    }
    notifyListeners();
    if (returnHome) await refreshInventory();
  }

  bool get preparationComplete => _checkedPreparationItems.length == 4;

  void begin() {
    if (busy || stage == AppStage.storageBlocked) return;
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
    if (busy || stage == AppStage.storageBlocked) return;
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
    if (signer.capability == null || busy || stage == AppStage.storageBlocked) {
      return;
    }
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
    if (busy || stage == AppStage.storageBlocked) return;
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
    if (stage == AppStage.phraseView) {
      await closePhraseView();
      return;
    }
    if (stage == AppStage.addressCheck) {
      await closeAddressCheck();
      return;
    }
    if (stage == AppStage.requestReview) {
      await closeRequestReview();
      return;
    }
    if (stage == AppStage.accountReveal) {
      await closeAccountReveal();
      return;
    }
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
      case AppStage.accountReveal:
      case AppStage.requestReview:
      case AppStage.addressCheck:
      case AppStage.phraseView:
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
    ++_accountEpoch;
    ++_phraseEpoch;
    final phraseId = _phraseId;
    _phraseId = null;
    if (phraseId != null) {
      unawaited(_phrase.cancel(phraseId).catchError((_) {}));
    }
    unawaited(_privacySubscription?.cancel());
    _accountTimeout?.cancel();
    accountDisplay?.close();
    accountDisplay = null;
    _pendingAccountDisplay?.close();
    _pendingAccountDisplay = null;
    final id = _accountId;
    _accountId = null;
    if (id != null) {
      // Native retains its privacy cover until the replacement frame hides QR.
      // If no frame can be observed during engine teardown, do not acknowledge.
      unawaited(() async {
        try {
          await _waitForHiddenFrame();
          await _account.cancel(id);
        } catch (_) {
          /* Native custody stays blocked until lifecycle teardown. */
        }
      }());
    }
    _resume?.complete();
    _resume = null;
    signer.removeListener(_forwardSignerChange);
    requests.removeListener(_forwardSignerChange);
    requests.dispose();
    addresses.removeListener(_forwardSignerChange);
    addresses.dispose();
    super.dispose();
  }
}
