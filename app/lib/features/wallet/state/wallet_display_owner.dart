import 'dart:async';

import 'package:flutter/foundation.dart';

import '../../../core/copy/model_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/native/native_client.dart';
import '../../../core/wallet/wallet_context.dart';
import '../../../core/wallet/wallet_display_identity.dart';
import '../../../core/wallet/wallet_display_lookup_client.dart';
import '../native/account_avatar_client.dart';
import 'account_avatar_controller.dart';
import 'account_display_name_controller.dart';
import '../../../core/l10n/vault_l10n.dart';

/// Native observations supplied by the application, never display authority.
final class WalletDisplayInputs {
  const WalletDisplayInputs({
    required this.walletEpoch,
    required this.context,
    required this.networkEpoch,
    required this.active,
    required this.locked,
    required this.shell,
    required this.disposed,
    required this.backgrounded,
    required this.settingsPaintBlocked,
  });
  final int walletEpoch, networkEpoch;
  final WalletContextIdentity context;
  final bool active,
      locked,
      shell,
      disposed,
      backgrounded,
      settingsPaintBlocked;
}

final class WalletDisplayRefreshResult {
  const WalletDisplayRefreshResult({
    this.ready = false,
    this.unavailableHidden,
  });
  final bool ready;
  final WalletContextIdentity? unavailableHidden;
}

/// Owns transient profile lookup and paint. It cannot select, close or sign.
final class WalletDisplayOwner extends ChangeNotifier {
  WalletDisplayOwner({
    required WalletDisplayInputs Function() observeContext,
    required WalletDisplayLookupClient lookupClient,
    required VoidCallback requestSummary,
    AccountDisplayNameClient? nameStore,
    AccountAvatarClient? avatarStore,
  }) : _readInputs = observeContext,
       _displayLookup = lookupClient,
       _refreshSummary = requestSummary {
    accountNames = AccountDisplayNameController(
      _ObservedAccountDisplayNameStore(
        nameStore ?? const _UnavailableAccountDisplayNameStore(),
        _accountNameMutationFailed,
        _accountNameWritten,
        () => walletPresentationEpoch,
      ),
    )..addListener(_forwardAccountNameChange);
    accountAvatars = AccountAvatarController(
      avatarStore ?? PlatformAccountAvatarClient(),
      canUse: () =>
          !_disposed &&
          _active &&
          hasLockedVault &&
          _walletContext == WalletContextKind.base,
    )..addListener(_forwardAccountNameChange);
  }
  final WalletDisplayInputs Function() _readInputs;
  final WalletDisplayLookupClient _displayLookup;
  final VoidCallback _refreshSummary;
  late final AccountDisplayNameController accountNames;
  late final AccountAvatarController accountAvatars;
  bool _locallyDisposed = false;
  WalletDisplayInputs get _inputs => _readInputs();
  bool get _disposed => _locallyDisposed || _inputs.disposed;
  bool get _active => _inputs.active;
  bool get hasLockedVault => _inputs.locked;
  WalletContextIdentity get _walletIdentity => _inputs.context;
  WalletContextKind get _walletContext => _walletIdentity.kind;
  int get walletPresentationEpoch => _inputs.walletEpoch;
  bool get homePresentationSettled => _homePresentationSettled;
  bool get foregroundPresentationRefresh => _foregroundPresentationRefresh;

  void discardIdentity() {
    _displayIdentity = null;
  }

  void observeProfileChange() => _forwardAccountNameChange();

  void discardSettingsName() {
    _settingsNamePresentation = null;
  }

  void invalidateLookup() {
    ++_accountNameEpoch;
  }

  Future<void> refreshAvatar() => accountAvatars.load();

  void retire() {
    invalidate();
    accountNames.invalidate();
  }

  void rememberReturnTarget() {
    _returnVaultName = homeWalletName;
  }

  void clearReturnTarget() {
    _returnVaultName = null;
  }

  WalletContextKind? _homePresentationContext;
  AccountDisplayName? _homePresentationName;
  bool _foregroundPresentationRefresh = false;
  bool _homePresentationRefreshFailed = false;
  var _accountNameEpoch = 0;
  int? _presentationRefreshEpoch;
  var _accountNameAvailable = false;
  String? _returnVaultName;
  var _homePresentationSettled = false;
  ({AccountDisplayName name, int networkEpoch})? _settingsNamePresentation;
  bool get hasPassphraseWallet =>
      _walletContext == WalletContextKind.passphrase;
  Object get walletDisplayContextToken =>
      (walletPresentationEpoch, _walletIdentity);
  bool get hasViewingContext =>
      _walletContext != WalletContextKind.unavailable &&
      (!hasPassphraseWallet || walletDisplayIdentity != null);
  // Saved base aliases keep their existing presentation admission. Native
  // personas need a current projection before a name-bearing QR can open.
  bool get hasAccountContextName =>
      hasViewingContext &&
      ((!hasPassphraseWallet && !accountNames.value.isDefault) ||
          walletDisplayIdentity != null);
  ({int epoch, WalletContextIdentity context})? _basePersonaFailure;
  bool get basePersonaNameFailed =>
      !_disposed &&
      _active &&
      _walletContext == WalletContextKind.base &&
      accountNames.value.isDefault &&
      walletDisplayIdentity == null &&
      _basePersonaFailure?.epoch == walletPresentationEpoch &&
      _basePersonaFailure?.context == _walletIdentity;
  AccountAvatar? get _derivedAvatar => walletDisplayIdentity == null
      ? null
      : AccountAvatar.values[walletDisplayIdentity!.avatar - 1];
  AccountAvatar? get accountAvatar => hasPassphraseWallet
      ? _derivedAvatar
      : accountAvatars.value ??
            (accountAvatars.available ? _derivedAvatar : null);

  ({int epoch, WalletContextIdentity context, WalletDisplayIdentity value})?
  _displayIdentity;
  WalletDisplayIdentity? get walletDisplayIdentity {
    final display = _displayIdentity;
    return !_disposed &&
            _active &&
            _walletContext != WalletContextKind.unavailable &&
            hasLockedVault &&
            display?.epoch == walletPresentationEpoch &&
            display?.context == _walletIdentity
        ? display!.value
        : null;
  }

  /// Confirmed return destination for the neutral confirmation only.
  /// This never supplies the selected vault's profile or signing identity.
  String? get returnVaultName =>
      !_disposed &&
          _active &&
          _inputs.shell &&
          hasLockedVault &&
          homeShowsPassphraseBadge
      ? (_returnVaultName?.isNotEmpty == true ? _returnVaultName : null)
      : null;

  /// Acknowledged Settings paint only; never an edit or signing admission.
  AccountDisplayName? get settingsAccountNamePresentation {
    final snapshot = _settingsNamePresentation;
    if (snapshot == null ||
        _disposed ||
        !_active ||
        !_inputs.shell ||
        !hasLockedVault ||
        _walletContext != WalletContextKind.base ||
        snapshot.networkEpoch != _inputs.networkEpoch ||
        accountNames.busy ||
        _inputs.settingsPaintBlocked) {
      return null;
    }
    return snapshot.name;
  }

  /// The existing lifecycle decision, observed only to retire public paint.
  bool get accountPresentationBackgrounded => _inputs.backgrounded;

  /// Display refresh observation only; grants no editing or custody authority.
  bool get accountPresentationRefreshing =>
      !_disposed &&
      _active &&
      _inputs.shell &&
      hasLockedVault &&
      _presentationRefreshEpoch == _accountNameEpoch;

  bool get accountNameAvailable =>
      _accountNameAvailable &&
      hasLockedVault &&
      hasViewingContext &&
      !hasPassphraseWallet;
  AccountDisplayName get accountDisplayName {
    if (hasPassphraseWallet ||
        (_accountNameAvailable && accountNames.value.isDefault)) {
      final name = walletDisplayIdentity?.name;
      return name == null
          ? AccountDisplayName.defaultAccount0
          : AccountDisplayName.fromStoredName(name);
    }
    return _accountNameAvailable
        ? accountNames.value
        : AccountDisplayName.defaultAccount0;
  }

  bool get _hasRetainedHomePresentation =>
      _foregroundPresentationRefresh &&
      _homePresentationContext != null &&
      _homePresentationName != null &&
      hasLockedVault &&
      _inputs.shell;
  bool get hasHomePresentation =>
      hasViewingContext || _hasRetainedHomePresentation;
  bool get homeShowsPassphraseBadge => _hasRetainedHomePresentation
      ? _homePresentationContext == WalletContextKind.passphrase
      : hasPassphraseWallet;
  bool get homeAccessUnavailable =>
      hasLockedVault &&
      (_homePresentationRefreshFailed ||
          (_walletContext == WalletContextKind.base &&
              accountNames.value.isDefault &&
              walletDisplayIdentity == null) ||
          (!hasViewingContext && !_hasRetainedHomePresentation));
  String? get homeAccountLabel => _hasRetainedHomePresentation
      ? _homePresentationName!.homeLabel
      : hasViewingContext && (hasPassphraseWallet || _homePresentationSettled)
      ? (hasPassphraseWallet
                ? AccountDisplayName.defaultAccount0
                : accountNames.value)
            .homeLabel
      : null;
  String get homeWalletName {
    if (!hasHomePresentation) return '';
    final name = _hasRetainedHomePresentation
        ? _homePresentationName!
        : accountNames.value;
    return homeShowsPassphraseBadge || name.isDefault
        ? walletDisplayIdentity?.name ?? ''
        : name.customLabel!;
  }

  bool get homeAvatarReady =>
      hasPassphraseWallet || accountAvatars.presentationReady;
  AccountAvatar? get homeAvatar => hasPassphraseWallet
      ? _derivedAvatar
      : accountAvatars.presentationValue ??
            (accountAvatars.available ? _derivedAvatar : null);
  String? get signingAccountLabel =>
      hasViewingContext ? accountDisplayName.signingLabel : null;
  Future<WalletDisplayRefreshResult> refreshVerified() async {
    if (hasPassphraseWallet) {
      final context = _walletIdentity;
      if (walletDisplayIdentity == null &&
          !await _refreshProjection(attempts: 2)) {
        return WalletDisplayRefreshResult(unavailableHidden: context);
      }
      if (_disposed || !_active || context != _walletIdentity) {
        return const WalletDisplayRefreshResult();
      }
      _refreshSummary();
      _settingsNamePresentation = null;
      _accountNameAvailable = false;
      _homePresentationSettled = true;
      return const WalletDisplayRefreshResult(ready: true);
    }
    _settingsNamePresentation = null;
    final epoch = ++_accountNameEpoch;
    _presentationRefreshEpoch = epoch;
    notifyListeners();
    unawaited(accountAvatars.load());
    var loaded = false;
    try {
      await accountNames.load();
      loaded = true;
    } catch (_) {
      // The native store remains authoritative. Retry requires a fresh read.
    }
    if (_presentationRefreshEpoch == epoch) _presentationRefreshEpoch = null;
    if (_disposed ||
        !_active ||
        epoch != _accountNameEpoch ||
        !_inputs.shell ||
        !hasLockedVault) {
      return const WalletDisplayRefreshResult();
    }
    _accountNameAvailable = loaded && !accountNames.busy;
    _homePresentationSettled = true;
    var projectionReady = true;
    if (accountNames.value.isDefault && walletDisplayIdentity == null) {
      final context = _walletIdentity;
      final presentation = walletPresentationEpoch;
      _basePersonaFailure = null;
      notifyListeners();
      projectionReady = await _refreshProjection(attempts: 2);
      if (_disposed ||
          !_active ||
          epoch != _accountNameEpoch ||
          context != _walletIdentity ||
          presentation != walletPresentationEpoch) {
        return const WalletDisplayRefreshResult();
      }
      if (!projectionReady) {
        _basePersonaFailure = (epoch: presentation, context: context);
      }
      if (projectionReady && _homePresentationRefreshFailed) {
        completeHomePresentationRefresh();
      }
      _refreshSummary();
    } else {
      // An optional ID/avatar lookup must not hide a confirmed saved alias.
      if (!accountNames.value.isDefault) {
        unawaited(_refreshProjection(attempts: 2));
      }
      _refreshSummary();
    }
    notifyListeners();
    return WalletDisplayRefreshResult(
      ready: loaded && !accountNames.busy && projectionReady,
    );
  }

  void invalidate({
    bool notify = false,
    bool preserveHomePresentation = false,
    bool preserveAvatarPresentation = false,
    bool preserveSettingsNamePresentation = false,
  }) {
    _basePersonaFailure = null;
    if (!preserveSettingsNamePresentation) {
      _settingsNamePresentation = null;
    } else if (_accountNameAvailable && !accountNames.busy) {
      _settingsNamePresentation = (
        name: accountNames.value,
        networkEpoch: _inputs.networkEpoch,
      );
    }
    accountAvatars.invalidate(preservePresentation: preserveAvatarPresentation);
    if (!preserveHomePresentation) {
      _returnVaultName = null;
      clearHomePresentation();
      _homePresentationSettled = false;
    }
    ++_accountNameEpoch;
    _accountNameAvailable = false;
    if (notify && !_disposed) notifyListeners();
  }

  void retainHomePresentationForForegroundRefresh() {
    if (!_inputs.shell || !hasLockedVault || !hasViewingContext) {
      return;
    }
    if (_foregroundPresentationRefresh &&
        _homePresentationContext == _walletContext &&
        _homePresentationName != null &&
        !_accountNameAvailable) {
      return;
    }
    _homePresentationContext = _walletContext;
    // Derived labels belong only to the exact live display identity. Retained
    // presentation can hold a saved base alias, never a derived persona.
    _homePresentationName = hasPassphraseWallet
        ? AccountDisplayName.defaultAccount0
        : accountNames.value;
    _foregroundPresentationRefresh = true;
    _homePresentationRefreshFailed = false;
  }

  void completeHomePresentationRefresh() {
    if (!hasViewingContext || !_inputs.shell || !hasLockedVault) {
      clearHomePresentation();
      return;
    }
    final sameContext = _homePresentationContext == _walletContext;
    if (hasPassphraseWallet || _accountNameAvailable) {
      // Derived labels belong only to the exact live display identity. Retained
      // presentation can hold a saved base alias, never a derived persona.
      _homePresentationName = hasPassphraseWallet
          ? AccountDisplayName.defaultAccount0
          : accountNames.value;
    } else if (!sameContext) {
      _homePresentationName = AccountDisplayName.defaultAccount0;
    }
    _homePresentationContext = _walletContext;
    _foregroundPresentationRefresh = false;
    _homePresentationRefreshFailed = false;
  }

  void failHomePresentationRefresh() {
    _homePresentationContext = null;
    _homePresentationName = null;
    _foregroundPresentationRefresh = false;
    _homePresentationRefreshFailed = true;
  }

  void clearHomePresentation() {
    _homePresentationContext = null;
    _homePresentationName = null;
    _foregroundPresentationRefresh = false;
    _homePresentationRefreshFailed = false;
  }

  void _accountNameMutationFailed() {
    // A missing write ACK revokes edit/read admission, not the last confirmed
    // same-wallet Home paint. A fresh read settles the actual stored result.
    invalidate(
      notify: true,
      preserveHomePresentation: true,
      preserveAvatarPresentation: true,
    );
  }

  /// A base profile write changes the native projection name. Re-read it
  /// before the controller publishes the write, so Home and Signing with never
  /// pair the new stored name with a projection read under the old one.
  Future<void> _accountNameWritten(int epoch) async {
    if (_disposed ||
        !_active ||
        epoch != walletPresentationEpoch ||
        _walletContext != WalletContextKind.base) {
      return;
    }
    final stale = _displayIdentity;
    if (!await _refreshProjection(attempts: 2) &&
        identical(_displayIdentity, stale)) {
      // An unconfirmed read retires the old name; the existing refresh path
      // reports the missing projection instead of painting it.
      _displayIdentity = null;
      if (!_disposed) notifyListeners();
    }
  }

  /// The existing bounded projection lookup for a pending context transition.
  Future<bool> refreshProjection() => _refreshProjection(attempts: 2);

  Future<bool> _refreshProjection({int attempts = 1}) async {
    final epoch = walletPresentationEpoch;
    final context = _walletIdentity;
    String? selection;
    bool current() =>
        !_disposed &&
        _active &&
        hasLockedVault &&
        epoch == walletPresentationEpoch &&
        context == _walletIdentity &&
        context.kind != WalletContextKind.unavailable &&
        (selection == null || selection == _displayLookup.latestSelection);
    Future<({String session, WalletDisplayIdentity display})> read() async {
      final session = await _displayLookup.captureSelection();
      selection ??= session;
      if (!current() || session != selection) {
        throw const NativeFailure('vault_inactive');
      }
      final display = await _displayLookup.readIdentity(
        session,
        viewingGeneration: context.generation,
      );
      return (session: session, display: display);
    }

    for (var attempt = 0; attempt < attempts && current(); attempt++) {
      try {
        // Required and optional projections share the same bounded reads.
        // Required reads also fit the existing 15-second presentation deadline.
        // Late replies cannot publish or move the retry to another selection.
        final pending = read();
        final (:session, :display) = attempts > 1
            ? await pending.timeout(const Duration(seconds: 5))
            : await pending;
        if (!current() || session != _displayLookup.latestSelection) {
          return false;
        }
        _displayIdentity = (epoch: epoch, context: context, value: display);
        notifyListeners();
        return true;
      } catch (_) {
        // Retry only this exact live context; no alternate title admits it.
      }
    }
    return false;
  }

  void _forwardAccountNameChange() {
    if (accountNames.busy) _settingsNamePresentation = null;
    if (!_disposed) notifyListeners();
  }

  ({String name, String detail, AccountAvatar? avatar, bool nameIsNotice})
  get settingsProfile {
    final unavailable = hasViewingContext && !hasPassphraseWallet;
    return (
      name: hasPassphraseWallet
          ? homeWalletName
          : accountNames.busy
          ? ShellCopy.loading
          : accountNameAvailable
          ? homeWalletName
          : settingsAccountNamePresentation?.customLabel ??
                (unavailable
                    ? ShellCopy.couldnTLoadTapToRetry
                    : homeWalletName),
      detail:
          unavailable &&
              accountAvatars.allowed &&
              !accountAvatars.available &&
              !accountAvatars.loading
          ? ShellCopy.imageUnavailableTapToRetry
          : l10n.nameAndPicture,
      avatar: hasPassphraseWallet ? homeAvatar : accountAvatar,
      nameIsNotice:
          unavailable &&
          !accountNames.busy &&
          !accountNameAvailable &&
          settingsAccountNamePresentation?.customLabel == null,
    );
  }

  bool get profilePending {
    final personaFailed = basePersonaNameFailed;
    final needsPersona = hasPassphraseWallet || accountNames.value.isDefault;
    final profilePending =
        !_disposed &&
        _active &&
        ((!hasViewingContext && !personaFailed) ||
            (needsPersona && walletDisplayIdentity == null && !personaFailed) ||
            (!hasPassphraseWallet && accountNames.busy));
    return profilePending;
  }

  @override
  void dispose() {
    _locallyDisposed = true;
    _displayIdentity = null;
    _settingsNamePresentation = null;
    _returnVaultName = null;
    clearHomePresentation();
    accountAvatars.removeListener(_forwardAccountNameChange);
    accountAvatars.dispose();
    accountNames.removeListener(_forwardAccountNameChange);
    accountNames.dispose();
    super.dispose();
  }
}

final class _UnavailableAccountDisplayNameStore
    implements AccountDisplayNameClient {
  const _UnavailableAccountDisplayNameStore();

  @override
  Future<AccountDisplayName?> load() =>
      Future.error(const NativeFailure('presentation_unavailable'));

  @override
  Future<void> save(AccountDisplayName name) =>
      Future.error(const NativeFailure('presentation_unavailable'));

  @override
  Future<void> clear() =>
      Future.error(const NativeFailure('presentation_unavailable'));
}

final class _ObservedAccountDisplayNameStore
    implements
        AccountDisplayNameClient,
        SelectedAccountNameClient,
        AccountProfileClient {
  _ObservedAccountDisplayNameStore(
    this._delegate,
    this._onMutationFailure,
    this._onMutation,
    this._sessionEpoch,
  );

  final AccountDisplayNameClient _delegate;
  final VoidCallback _onMutationFailure;
  final Future<void> Function(int epoch) _onMutation;
  final int Function() _sessionEpoch;

  @override
  bool get canBindSelection =>
      _delegate is! SelectedAccountNameClient ||
      (_delegate as SelectedAccountNameClient).canBindSelection;

  @override
  AccountDisplayNameClient bindSelection() => _ObservedAccountDisplayNameStore(
    _delegate is SelectedAccountNameClient
        ? (_delegate as SelectedAccountNameClient).bindSelection()
        : _delegate,
    _onMutationFailure,
    _onMutation,
    _sessionEpoch,
  );

  @override
  Future<AccountDisplayName?> load() => _delegate.load();

  @override
  Future<void> save(AccountDisplayName name) async {
    final epoch = _sessionEpoch();
    try {
      await _delegate.save(name);
    } catch (_) {
      if (epoch == _sessionEpoch()) _onMutationFailure();
      rethrow;
    }
    await _onMutation(epoch);
  }

  @override
  Future<void> saveProfile(
    AccountDisplayName name, {
    required String avatarId,
  }) async {
    final epoch = _sessionEpoch();
    try {
      final delegate = _delegate;
      if (delegate is! AccountProfileClient) {
        throw StateError('The profile edit was not bound');
      }
      await delegate.saveProfile(name, avatarId: avatarId);
    } catch (_) {
      if (epoch == _sessionEpoch()) _onMutationFailure();
      rethrow;
    }
    await _onMutation(epoch);
  }

  @override
  Future<void> clear() async {
    final epoch = _sessionEpoch();
    try {
      await _delegate.clear();
    } catch (_) {
      if (epoch == _sessionEpoch()) _onMutationFailure();
      rethrow;
    }
    await _onMutation(epoch);
  }
}
