part of 'app_controller.dart';

typedef _SettingsPresentationKey = ({
  int wallet,
  int security,
  int context,
  String? selection,
});

/// Coordinates the selected wallet's Settings navigation and native readback.
/// AppController still owns the route, session and shared operation lease.
final class _WalletSettings {
  _WalletSettings(this._app, this._notify);

  final AppController _app;
  final VoidCallback _notify;

  AppMessage? message;
  int _securityRevision = 0;

  int get securityRevision => _securityRevision;

  bool get canManageSecurity =>
      _app.canManageWallet &&
      _app.section == AppSection.settings &&
      !_app.hasPassphraseWallet;
  bool get canReadUnlock =>
      _app.canManageWallet && _app.section == AppSection.settings;

  /// The open vault's own log, standard or passphrase-account; both use the same screen.
  bool get canReadSecurityLog =>
      _app.canManageWallet && _app.section == AppSection.settings;

  ({_SettingsPresentationKey key, SettingsPresentation value})? _presentation;
  Object? _navigation;

  int advanceSecurityRevision() => ++_securityRevision;

  void discardPresentation() => _presentation = null;
  void cancelNavigation() => _navigation = null;

  void resetPresentation() {
    message = null;
    discardPresentation();
    cancelNavigation();
  }

  _SettingsPresentationKey get _presentationKey => (
    wallet: _app.walletPresentationEpoch,
    security: securityRevision,
    context: _app._sessionRevision,
    selection: WalletSelectionController.latest,
  );

  SettingsPresentation? get presentation =>
      !_app._disposed &&
          _app._active &&
          _app.hasViewingContext &&
          _presentation?.key == _presentationKey
      ? _presentation?.value
      : null;

  Future<bool> _preparePresentation() async {
    if (!_app.canManageWallet) return false;
    if (presentation != null) return true;
    final key = _presentationKey;
    final route = _app._state.stamp;
    final navigation = _app._navigationEpoch;
    final selectedSection = _app.section;
    final value = await loadSettingsPresentation(
      session: _app.securityLogSession,
      readUnlock: _app._vault.readUnlockSettings,
      readSigning: _app.hasPassphraseWallet
          ? null
          : _app._vault.readSigningSettings,
      readEvents: _app.securityLog.read,
    );
    if (!_app.canManageWallet ||
        key != _presentationKey ||
        route != _app._state.stamp ||
        navigation != _app._navigationEpoch ||
        selectedSection != _app.section) {
      return false;
    }
    _presentation = (key: key, value: value);
    return true;
  }

  (_SettingsPresentationKey, AppRouteStamp, int, AppSection)
  get _navigationStamp => (
    _presentationKey,
    _app._state.stamp,
    _app._navigationEpoch,
    _app.section,
  );

  Future<void> open() async {
    if (!_app.canManageWallet || _navigation != null) return;
    final source = _navigationStamp;
    final token = Object();
    _navigation = token;
    try {
      if (await settingsPreparationAllowsEntry(_preparePresentation()) &&
          identical(_navigation, token) &&
          _app.canManageWallet &&
          source == _navigationStamp) {
        _app.selectSection(AppSection.settings);
      }
    } finally {
      if (identical(_navigation, token)) cancelNavigation();
    }
  }

  Future<void> openOfflineUpdate() async {
    if (!_app.canManageWallet || _app.section != AppSection.settings) return;
    final source = _navigationStamp;
    if (!await settingsPreparationAllowsEntry(_preparePresentation()) ||
        !_app.canManageWallet ||
        source != _navigationStamp) {
      return;
    }
    _app._dispatch(AppEvent.openOfflineUpdate);
    _notify();
  }

  void closeOfflineUpdate() {
    if (!_app._active || _app.stage != AppStage.offlineUpdate) return;
    _app._dispatch(AppEvent.closeOfflineUpdate);
    _notify();
  }

  Future<VaultUnlockSettings?> readUnlock() =>
      _read(canRead: () => canReadUnlock, read: _app._vault.readUnlockSettings);

  Future<VaultSigningSettings?> readSigning() => _read(
    canRead: () => canManageSecurity,
    read: _app._vault.readSigningSettings,
  );

  Future<T?> _read<T>({
    required bool Function() canRead,
    required Future<T> Function() read,
  }) async {
    if (!canRead()) return null;
    discardPresentation();
    final epoch = _app.walletPresentationEpoch;
    final revision = _securityRevision;
    final route = _app._state.stamp;
    try {
      final settings = await read();
      return canRead() &&
              epoch == _app.walletPresentationEpoch &&
              revision == _securityRevision &&
              route == _app._state.stamp
          ? settings
          : null;
    } on NativeFailure {
      return null;
    }
  }

  void _recordStorageFault(NativeFailure failure, AppRouteStamp route) {
    _app._ownCustodyFault = CustodyFault.fromCode(
      failure.code,
      diagnostic: failure.diagnostic,
    );
    _app.sessionProjection.recordEntryInspectionFailure(failure);
    _app._dispatch(AppEvent.storageFault, from: route);
  }

  AppMessage _refusal(NativeFailure failure, AppMessage fallback) =>
      switch (failure.code) {
        'vault_expired' => AppMessage.securityChangeExpired,
        'vault_screen_capture_active' => AppMessage.securityChangeCapture,
        'vault_screenshot_taken' => AppMessage.securityChangeScreenshot,
        'vault_invalid_input' => AppMessage.securityChangeInvalid,
        _ => fallback,
      };

  Future<VaultSigningSettings?> configureSigning(
    VaultSigningPolicy policy, {
    Future<void>? resultPresentation,
  }) async {
    if (!canManageSecurity) return null;
    final lease = _app._beginOperation(
      PrivateOperationKind.vaultSigningSettings,
      resultPresentation: resultPresentation,
    );
    if (lease == null) return null;
    final epoch = _app.walletPresentationEpoch;
    final route = _app._state.stamp;
    final revision = advanceSecurityRevision();
    message = null;
    _notify();
    bool ownsCurrent() =>
        !_app._disposed &&
        _app._operationIsCurrent(lease) &&
        epoch == _app.walletPresentationEpoch &&
        revision == _securityRevision &&
        route == _app._state.stamp;
    bool isCurrent() => _app._active && ownsCurrent();
    var outcome = PrivateCloseOutcome.released;
    var reload = false;
    try {
      await _app._vault.configureSigningSettings(policy);
      reload = isCurrent();
    } on NativeFailure catch (failure) {
      final info = NativeFailureInfo(failure);
      if (info.scope != NativeFaultScope.operation || !info.terminal) {
        outcome = PrivateCloseOutcome.failed;
        if (isCurrent()) {
          _recordStorageFault(failure, route);
        }
      } else if (ownsCurrent()) {
        if (!info.cancelled) {
          message = _refusal(
            failure,
            AppMessage.vaultSigningPolicyChangeFailed,
          );
          rethrow;
        }
        reload = true;
      }
    } finally {
      _app._settleOperation(lease, outcome);
      if (!_app._disposed) _notify();
    }
    return reload &&
            epoch == _app.walletPresentationEpoch &&
            revision == _securityRevision &&
            route == _app._state.stamp
        ? readSigning()
        : null;
  }

  Future<void> changeCredential({Future<void>? resultPresentation}) =>
      _configureSecurity(resultPresentation: resultPresentation);

  Future<void> configureBiometrics({
    String? biometricName,
    Future<void>? resultPresentation,
  }) => _configureSecurity(
    biometrics: true,
    biometricName: biometricName,
    resultPresentation: resultPresentation,
  );

  Future<void> _configureSecurity({
    bool biometrics = false,
    String? biometricName,
    Future<void>? resultPresentation,
  }) async {
    if (!canManageSecurity) return;
    final lease = _app._beginOperation(
      biometrics
          ? PrivateOperationKind.vaultBiometrics
          : PrivateOperationKind.passcodeChange,
      resultPresentation: resultPresentation,
    );
    if (lease == null) return;
    final operationId = biometrics ? null : newPrivateOperationId();
    advanceSecurityRevision();
    final route = _app._state.stamp;
    message = null;
    _notify();
    bool isCurrent() =>
        !_app._disposed &&
        _app._operationIsCurrent(lease) &&
        route == _app._state.stamp;
    var outcome = PrivateCloseOutcome.released;
    try {
      if (operationId == null) {
        await _app._vault.configureBiometrics();
      } else {
        PasscodeChangeOutcome change;
        try {
          change = await _app._vault.changePasscode(operationId);
        } on NativeFailure catch (failure) {
          if (NativeFailureInfo(failure).terminal) rethrow;
          change = await _app._vault.cancelPasscodeChange(operationId);
        }
        if (isCurrent() && change == PasscodeChangeOutcome.changed) {
          message ??= AppMessage.vaultCredentialChanged;
          unawaited(_app.displayOwner.refreshProjection());
          unawaited(_app._refreshWalletSummary());
        }
      }
    } on NativeFailure catch (failure) {
      final info = NativeFailureInfo(failure);
      if (info.scope != NativeFaultScope.operation || !info.terminal) {
        outcome = PrivateCloseOutcome.failed;
        if (isCurrent()) {
          _recordStorageFault(failure, route);
        }
      } else if (isCurrent() && !info.cancelled) {
        message = _refusal(
          failure,
          biometrics
              ? biometricChangeFailedAppMessage(biometricName)
              : AppMessage.vaultCredentialChangeFailed,
        );
      }
    } finally {
      _app._settleOperation(lease, outcome);
      if (!_app._disposed) _notify();
    }
  }

  Future<void> setAutoLock(AutoLockDelay value) async {
    if (!_app._active ||
        _app.busy ||
        _app.section != AppSection.settings ||
        _app.stage != AppStage.shell) {
      return;
    }
    await _app.autoLock.set(value);
  }

  Future<void> setOneTimeAddressVerification(bool value) =>
      _setExperimental(_app.oneTimeAddressVerification, value);

  Future<void> _setExperimental(
    ExperimentalSettingController setting,
    bool value,
  ) async {
    if (_app.busy ||
        _app.section != AppSection.settings ||
        _app.stage != AppStage.shell) {
      return;
    }
    final lease = _app._beginOperation(
      PrivateOperationKind.experimentalPreference,
    );
    if (lease == null) return;
    try {
      await setting.set(value);
    } finally {
      _app._settleOperation(lease, PrivateCloseOutcome.released);
      if (!_app._disposed) _notify();
    }
  }
}
