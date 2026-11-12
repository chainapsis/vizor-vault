import 'copy/model_copy.dart';
import 'copy/app_messages.dart';
import '../data/signer_network.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../data/account_service.dart';
import '../data/account_display_name.dart';
import '../data/account_avatar.dart';
import '../data/wallet_selection_session.dart';
import 'account_avatar_controller.dart';
import '../data/address_service.dart';
import '../data/camera_service.dart';
import '../data/native_service.dart';
import '../data/native_outcome.dart';
import '../data/native_support_diagnostic.dart';
import '../data/one_time_address_verification_service.dart';
import '../data/privacy_events.dart';
import '../data/qr_auto_close_service.dart';
import '../data/qr_lifetime.dart';
import '../data/phrase_service.dart';
import '../data/passphrase_service.dart';
import '../data/recovery_service.dart';
import '../data/retirement_service.dart';
import '../data/retirement_diagnostic.dart';
import '../data/shared_spend_service.dart';
import '../data/unified_scan_service.dart';
import '../data/setup_metadata_service.dart';
import '../data/vault_service.dart';
import '../data/custody_fault.dart';
import 'vault_problem.dart';
import 'app_state.dart';
import 'private_operation.dart';
import 'qr_auto_close_controller.dart';
import 'one_time_address_verification_controller.dart';

export 'app_state.dart' show AppStage;
import 'request_phase.dart' show RequestPhase;
import 'vault_controller.dart';
import 'shared_request_controller.dart';
import 'address_controller.dart';
import 'unified_scan_controller.dart';

const _recoveryPresentationFailureCodes = {
  'vault_recovery_interrupted',
  'vault_screen_capture_active',
  'vault_recovery_screenshot_exposure',
};
const _phrasePresentationFailureCodes = {
  'vault_phrase_interrupted',
  'vault_screen_capture_active',
  'vault_recovery_screenshot_exposure',
};

final class _PreparedAppUnifiedSelection implements PreparedUnifiedSelection {
  const _PreparedAppUnifiedSelection({
    required this.selectedHandle,
    required this._acceptsSelectedState,
    required this._selectedStateEpoch,
    required this._preserveSelectedTerminalCause,
    required this._applySelectedState,
    required this._commit,
    required this._cleanup,
  });

  @override
  final String selectedHandle;
  final bool Function() _acceptsSelectedState;
  final int Function() _selectedStateEpoch;
  final void Function(SelectedScanSnapshot state)
  _preserveSelectedTerminalCause;
  final String? Function(SelectedScanSnapshot state) _applySelectedState;
  final void Function(QrLifetime maximumLifetime) _commit;
  final Future<PrivateCloseOutcome> Function(NativeFailure? failure) _cleanup;

  @override
  bool get acceptsSelectedState => _acceptsSelectedState();

  @override
  int get selectedStateEpoch => _selectedStateEpoch();

  @override
  void preserveSelectedTerminalCause(SelectedScanSnapshot state) =>
      _preserveSelectedTerminalCause(state);

  @override
  String? applySelectedState(SelectedScanSnapshot state) =>
      _applySelectedState(state);

  @override
  void commit(QrLifetime maximumLifetime) => _commit(maximumLifetime);

  @override
  Future<PrivateCloseOutcome> cleanup({NativeFailure? failure}) =>
      _cleanup(failure);
}

class _PrivateRead {
  _PrivateRead(this.id, this.lease);
  final String id;
  final PrivateOperationLease lease;
  ProtectedReadReturn readReturn = ProtectedReadReturn.notAttempted;
  Future<void>? cleanup;
  int? cleanupEpoch;
  int? cleanupRoute;
}

final class _EntryInspectionFailure {
  const _EntryInspectionFailure(
    this.supportCode,
    this.classificationCode,
    this.diagnostic,
  );

  factory _EntryInspectionFailure.fromNative(NativeFailure failure) =>
      _EntryInspectionFailure(
        _supportCode(failure.code),
        failure is CustodyFault
            ? null
            : VaultInspectionCode.fromFailure(failure.code),
        failure.diagnostic,
      );

  factory _EntryInspectionFailure.fromObservation(VaultInventory inventory) {
    final code = inventory.inspectionCode!;
    return _EntryInspectionFailure(code.wireId, code, null);
  }

  static String _supportCode(String code) =>
      NativeFailureInfo(NativeFailure(code)).terminal ||
          code == 'vault_inventory_unavailable'
      ? code
      : 'vault_inventory_unavailable';

  final String supportCode;
  final VaultInspectionCode? classificationCode;
  final NativeSupportDiagnostic? diagnostic;
}

/// Exact native launch evidence; this never authorizes a protected read.
final class _CredentialWindow {
  _CredentialWindow(CredentialHandoffEvent event, this.now, this.onExpired)
    : purpose = event.purpose,
      id = event.id,
      token = event.token,
      deadline = now() + Duration(milliseconds: event.remainingMs!) {
    timer = Timer(deadline - now(), onExpired);
  }
  final CredentialHandoffPurpose purpose;
  final String? id;
  final String token;
  final Duration Function() now;
  final void Function() onExpired;
  Duration deadline;
  Timer? timer;
  bool launched = false;
  bool completed = false;
  bool get preserves => launched && !completed && now() < deadline;
  bool accept(CredentialHandoffEvent event) {
    if (event.begin ||
        event.purpose != purpose ||
        event.id != id ||
        event.token != token ||
        now() >= deadline) {
      return false;
    }
    if (event.launched) {
      if (launched || completed) return false;
      final tightened = now() + Duration(milliseconds: event.remainingMs!);
      if (tightened < deadline) {
        deadline = tightened;
        timer?.cancel();
        timer = Timer(deadline - now(), onExpired);
      }
      launched = true;
    } else {
      if (completed && !event.revoked) return false;
      if (event.revoked) close();
      completed = true;
    }
    return true;
  }

  void close() {
    timer?.cancel();
    timer = null;
    launched = false;
  }
}

class _RetirementAttempt {
  _RetirementAttempt(this.id);
  final String id;
  RetirementStatus? receipt;
  bool backgrounded = false;
  Completer<RetirementStatus>? pending;
  Future<void>? task, cancellation;
}

enum AppSection { home, settings }

enum WalletEntryState { closed, opened, adding }

enum _InventoryReadOutcome { completed, deferred, stale }

enum _InventoryReason {
  coldEntry,
  protectedReadReturn,
  foreground,
  manualRetry,
}

typedef _InventoryRequest = ({_InventoryReason reason, bool authenticate});

final class _InventoryFlight {
  const _InventoryFlight(this.request);
  final _InventoryRequest request;
}

final class _UnavailableAccountDisplayNameStore
    implements AccountDisplayNameStore {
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
    implements AccountDisplayNameStore, SelectedAccountNameStore {
  _ObservedAccountDisplayNameStore(
    this._delegate,
    this._onMutationFailure,
    this._sessionEpoch,
  );

  final AccountDisplayNameStore _delegate;
  final VoidCallback _onMutationFailure;
  final int Function() _sessionEpoch;

  @override
  bool get canBindSelection =>
      _delegate is! SelectedAccountNameStore ||
      (_delegate as SelectedAccountNameStore).canBindSelection;

  @override
  AccountDisplayNameStore bindSelection() => _ObservedAccountDisplayNameStore(
    _delegate is SelectedAccountNameStore
        ? (_delegate as SelectedAccountNameStore).bindSelection()
        : _delegate,
    _onMutationFailure,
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
  }
}

Duration Function() _newAccountClock() {
  final watch = Stopwatch()..start();
  return () => watch.elapsed;
}

class AppController extends ChangeNotifier {
  AppController(
    this.signer, {
    VaultService? vaultService,
    NetworkService? networkService,
    QrAutoCloseService? qrAutoCloseService,
    OneTimeAddressVerificationService? oneTimeAddressVerificationService,
    RecoveryService? recoveryService,
    PhraseService? phraseService,
    PassphraseService? passphraseService,
    RetirementService? retirementService,
    AccountService? accountService,
    AccountDisplayNameStore? accountDisplayNameStore,
    AccountAvatarStore? accountAvatarStore,
    SetupMetadataService? setupMetadataService,
    SharedSpendService? sharedSpendService,
    CameraService? requestCameraService,
    AddressService? addressService,
    CameraService? addressCameraService,
    UnifiedScanService? unifiedScanService,
    CameraService? unifiedCameraService,
    CredentialHandoffEvents? credentialHandoffEvents,
    WalletSelectionEvents? walletSelectionEvents,
    Future<void> Function()? waitForHiddenFrame,
    Duration Function()? accountNow,
    AppStage initialStage = AppStage.loading,
  }) : _vault = vaultService ?? PlatformVaultService(),
       _network = networkService ?? PlatformNetworkService(),
       qrAutoClose = QrAutoCloseController(
         qrAutoCloseService ?? PlatformQrAutoCloseService(),
       ),
       oneTimeAddressVerification = OneTimeAddressVerificationController(
         oneTimeAddressVerificationService ??
             PlatformOneTimeAddressVerificationService(),
       ),
       _recovery = recoveryService ?? PlatformRecoveryService(),
       _phrase = phraseService ?? PlatformPhraseService(),
       _passphrase = passphraseService ?? PlatformPassphraseService(),
       _retirement = retirementService ?? PlatformRetirementService(),
       _account = accountService ?? PlatformAccountService(),
       _setupMetadata = setupMetadataService,
       _waitForHiddenFrame = waitForHiddenFrame ?? Future<void>.value,
       _accountNow = accountNow ?? _newAccountClock(),
       requests = SharedRequestController(
         sharedSpendService ?? PlatformSharedSpendService(),
         camera: requestCameraService,
         waitForHiddenFrame: waitForHiddenFrame ?? Future<void>.value,
       ),
       addresses = AddressController(
         addressService ?? PlatformAddressService(),
         camera: addressCameraService,
         waitForHiddenFrame: waitForHiddenFrame ?? Future<void>.value,
       ),
       _state = AppState(initialStage) {
    unified = UnifiedScanController(
      unifiedScanService ?? PlatformUnifiedScanService(),
      prepareSelection: _prepareUnifiedSelection,
      waitForHiddenFrame: waitForHiddenFrame ?? Future<void>.value,
      camera: unifiedCameraService,
    )..addListener(_forwardUnifiedChange);
    if (initialStage == AppStage.loading) {
      _pendingInventory = (
        reason: _InventoryReason.coldEntry,
        authenticate: false,
      );
    }
    accountNames = AccountDisplayNameController(
      _ObservedAccountDisplayNameStore(
        accountDisplayNameStore ?? const _UnavailableAccountDisplayNameStore(),
        _accountNameMutationFailed,
        () => _walletEntryEpoch,
      ),
    )..addListener(_forwardAccountNameChange);
    accountAvatars = AccountAvatarController(
      accountAvatarStore ?? PlatformAccountAvatarStore(),
      canUse: () =>
          !_disposed &&
          _active &&
          hasLockedVault &&
          _walletContext == WalletContextKind.base,
    )..addListener(_forwardAccountNameChange);
    signer.addListener(_forwardSignerChange);
    qrAutoClose.addListener(_forwardQrPreferenceChange);
    oneTimeAddressVerification.addListener(_forwardAccountNameChange);
    requests.addListener(_forwardSignerChange);
    addresses.addListener(_forwardSignerChange);
    _privacySubscription = _account.privacyRevocations.listen((id) {
      if (!_disposed && stage == AppStage.accountReveal && id == _accountId) {
        unawaited(closeAccountReveal());
      }
    });
    _credentialSubscription =
        (credentialHandoffEvents ?? PlatformPrivacyEvents.instance)
            .credentialHandoffs
            .listen(_acceptCredentialHandoff);
    _walletSelectionSubscription =
        (walletSelectionEvents ?? PlatformPrivacyEvents.instance)
            .walletSelectionsRetired
            .listen((event) {
              if (_disposed || event.epoch <= _lastNativeWalletRetirement) {
                event.acknowledgeFrame(rendered: false);
                return;
              }
              _pendingRetirementFrame?.acknowledgeFrame(rendered: false);
              _pendingRetirementFrame = event;
              _lastNativeWalletRetirement = event.epoch;
              _retireWalletForBackground();
              // Let any lifecycle event already queued with native retirement
              // settle first. A foreground-only retirement still needs entry,
              // without waiting for a resumed transition that will never arrive.
              scheduleMicrotask(() {
                if (_disposed || !_active || !_restartAfterBackground) return;
                _restartAfterBackground = false;
                _pendingInventory ??= (
                  reason: _InventoryReason.coldEntry,
                  authenticate: false,
                );
                unawaited(_drainInventory());
              });
            });
  }

  final VaultController signer;
  final QrAutoCloseController qrAutoClose;
  int _qrCredentialRetirementGeneration = 0;
  final OneTimeAddressVerificationController oneTimeAddressVerification;
  late final AccountDisplayNameController accountNames;
  late final AccountAvatarController accountAvatars;
  final SharedRequestController requests;
  final AddressController addresses;
  late final UnifiedScanController unified;
  final VaultService _vault;
  WalletEntryState _walletEntryState = WalletEntryState.closed;
  WalletEntryState get walletEntryState => _walletEntryState;

  /// Ends retained page subtrees as well as model publications at wallet Lock.
  int get walletPresentationEpoch => _walletEntryEpoch;
  WalletSelectionRetirement? _pendingRetirementFrame;

  /// Called only by the rendered route boundary, never by a lifecycle timer.
  void acknowledgeRetiredWalletFrame(int presentationEpoch) {
    if (_disposed ||
        presentationEpoch != _walletEntryEpoch ||
        _walletEntryState != WalletEntryState.closed) {
      return;
    }
    final pending = _pendingRetirementFrame;
    if (pending == null) return;
    _pendingRetirementFrame = null;
    pending.acknowledgeFrame(rendered: true);
  }

  int _walletEntryEpoch = 0;
  bool _walletLockPending = false;
  bool _restartAfterBackground = false;
  bool get walletEntryBusy =>
      _privateOwner.isKind(PrivateOperationKind.walletLock) ||
      _privateOwner.isKind(PrivateOperationKind.passcodeChange);
  final NetworkService _network;
  final RecoveryService _recovery;
  final PhraseService _phrase;
  final PassphraseService _passphrase;
  WalletContextKind _walletContext = WalletContextKind.unavailable;
  WalletContextKind? _homePresentationContext;
  AccountDisplayName? _homePresentationName;
  bool _foregroundPresentationRefresh = false;
  bool _homePresentationRefreshFailed = false;
  bool get passphraseBusy =>
      _privateOwner.isKind(PrivateOperationKind.passphrase);
  AppMessage? passphraseMessage;
  WalletContextKind? _passphraseMessageContext;
  String? _passphraseId;
  int _passphraseEpoch = 0;
  int _walletContextEpoch = 0;
  final RetirementService _retirement;
  final AccountService _account;
  final SetupMetadataService? _setupMetadata;
  final Future<void> Function() _waitForHiddenFrame;
  final Duration Function() _accountNow;
  static const _accountExpiredMessage = AppMessage.accountQrExpired;
  static const _setupCompletedMessage = AppMessage.setupCompleted;
  static const applicationSettingsFailureMessage =
      AppMessage.appSettingsUnavailable;
  StreamSubscription<String>? _privacySubscription;
  StreamSubscription<CredentialHandoffEvent>? _credentialSubscription;
  StreamSubscription<WalletSelectionRetirement>? _walletSelectionSubscription;
  int _lastNativeWalletRetirement = 0;
  _CredentialWindow? _entryCredentialWindow;
  int? _entryCredentialEpoch;
  int? _entryCredentialUsedEpoch;
  _CredentialWindow? _nativeCredentialWindow;
  PrivateOperationLease? _nativeCredentialOwner;
  PrivateOperationLease? _nativeCredentialTokenOwner;
  final Set<String> _nativeCredentialTokens = {};
  final Set<PrivateOperationLease> _credentialRetiredOwners = {};
  final Set<AppLifecycleState> _credentialPauseStates = {};
  String? _credentialPauseToken;

  final AppState _state;
  AppStage get stage => _state.stage;
  bool _dispatch(AppEvent event, {AppRouteStamp? from}) =>
      _state.dispatch(event, from: from ?? _state.stamp);
  final _privateOwner = PrivateOperationOwner();

  PrivateOperationLease? _beginOperation(PrivateOperationKind kind) {
    final lease = _privateOwner.open(kind);
    if (lease != null) _privateOwner.enterNative(lease);
    return lease;
  }

  void _settleOperation(
    PrivateOperationLease? lease,
    PrivateCloseOutcome outcome,
  ) {
    if (lease != null) {
      if (identical(_nativeCredentialOwner, lease)) {
        _clearNativeCredentialWindow();
      }
      if (identical(_nativeCredentialTokenOwner, lease)) {
        _nativeCredentialTokenOwner = null;
        _nativeCredentialTokens.clear();
      }
      _credentialRetiredOwners.remove(lease);
      _privateOwner.settle(lease, outcome);
      if (_active && stage == AppStage.loading && _pendingInventory != null) {
        scheduleMicrotask(() => unawaited(_drainInventory()));
      }
    }
  }

  AppSection section = AppSection.home;
  VaultInventory? inventory;
  VaultInspectionCode? _inventoryFailure;
  NativeSupportDiagnostic? _inventoryDiagnostic;
  _EntryInspectionFailure? _entryInspectionFailure;
  bool _inventoryContextIsEntry = false;
  bool _inventoryRequiresAuthentication = false;
  bool get requiresInventoryAuthentication => _inventoryRequiresAuthentication;
  int? _inventoryAuthenticationEpoch;
  bool get _inventoryAuthenticating => _inventoryAuthenticationEpoch != null;
  // Controls the initial UI attempt only. Native process state decides whether
  // viewing is ready; this flag grants no signing or key-access authority.
  bool _coldEntryAttempted = false;

  bool get _ownsEntryCredentialHandoff =>
      _entryCredentialWindow != null &&
      _entryCredentialEpoch == _inventoryAuthenticationEpoch &&
      _entryCredentialEpoch == _inventoryEpoch;

  bool get _hasEntryCredentialHandoff =>
      _ownsEntryCredentialHandoff && _entryCredentialWindow!.preserves;

  void _clearEntryCredentialHandoff() {
    _entryCredentialWindow?.close();
    _entryCredentialWindow = null;
    _entryCredentialEpoch = null;
  }

  void _revokeEntryCredentialHandoff() {
    final current = _ownsEntryCredentialHandoff;
    _clearEntryCredentialHandoff();
    if (current) {
      ++_inventoryEpoch;
      _inventoryAuthenticationEpoch = null;
      inventoryBusy = false;
      _inventoryFlight = null;
    }
  }

  bool _credentialOperationIsCurrent(PrivateOperationLease lease) =>
      _privateOwner.owns(lease) && !_credentialRetiredOwners.contains(lease);

  void _clearNativeCredentialWindow() {
    _nativeCredentialWindow?.close();
    _nativeCredentialWindow = null;
    _nativeCredentialOwner = null;
  }

  void _retireCredentialContext() {
    _credentialPauseToken = null;
    _credentialPauseStates.clear();
    _retainHomePresentationForForegroundRefresh(endsPassphraseContext: true);
    ++_walletContextEpoch;
    _walletContext = WalletContextKind.unavailable;
    _backgrounded = true;
    final owner = _privateOwner.current;
    if (owner != null) _credentialRetiredOwners.add(owner);
    _clearNativeCredentialWindow();
    _networkCredentialWindow?.close();
    _networkCredentialWindow = null;
    _revokeEntryCredentialHandoff();
  }

  bool _acceptNativeCredentialHandoff(CredentialHandoffEvent event) {
    final kind = switch (event.purpose) {
      CredentialHandoffPurpose.creation => PrivateOperationKind.recovery,
      CredentialHandoffPurpose.legacySigning => PrivateOperationKind.request,
      CredentialHandoffPurpose.phraseReveal => PrivateOperationKind.phrase,
      CredentialHandoffPurpose.passphraseOpen =>
        PrivateOperationKind.passphrase,
      CredentialHandoffPurpose.retirement => PrivateOperationKind.retirement,
      _ => null,
    };
    final owner = _privateOwner.current;
    if (kind == null ||
        owner == null ||
        owner.kind != kind ||
        (owner.phase == PrivateOperationPhase.closing &&
            (event.begin || event.launched)) ||
        !_credentialOperationIsCurrent(owner)) {
      return false;
    }
    if (event.begin) {
      if (!_active || (_nativeCredentialWindow?.completed == false)) {
        return false;
      }
      if (!identical(_nativeCredentialTokenOwner, owner)) {
        _nativeCredentialTokenOwner = owner;
        _nativeCredentialTokens.clear();
      }
      if (!_nativeCredentialTokens.add(event.token)) return false;
      _clearNativeCredentialWindow();
      _nativeCredentialOwner = owner;
      _nativeCredentialWindow = _CredentialWindow(event, _accountNow, () {
        if (identical(_nativeCredentialOwner, owner)) {
          _retireCredentialContext();
        }
      });
      return true;
    }
    if (!identical(_nativeCredentialOwner, owner) ||
        _nativeCredentialWindow?.accept(event) != true) {
      return false;
    }
    if (event.revoked) _retireCredentialContext();
    return true;
  }

  void _forwardQrPreferenceChange() {
    if (_disposed) return;
    final generation = qrAutoClose.credentialRetirementGeneration;
    if (_qrCredentialRetirementGeneration != generation) {
      _qrCredentialRetirementGeneration = generation;
      _retireCredentialContext();
    }
    _forwardAccountNameChange();
  }

  void _acceptCredentialEvent(CredentialHandoffEvent event) {
    event.accept();
    if (event.launched) {
      _credentialPauseToken = event.token;
      _credentialPauseStates.clear();
    } else if (!event.begin) {
      _credentialPauseToken = null;
      _credentialPauseStates.clear();
    }
  }

  bool _consumeCredentialPause(AppLifecycleState state) {
    if (_credentialPauseToken == null || state == AppLifecycleState.detached) {
      return false;
    }
    if (state == AppLifecycleState.hidden &&
        _credentialPauseStates.contains(AppLifecycleState.paused)) {
      return false;
    }
    return _credentialPauseStates.add(state);
  }

  void _acceptCredentialHandoff(CredentialHandoffEvent event) {
    if (_disposed || (event.begin && !_active)) return;
    if (event.purpose == CredentialHandoffPurpose.qrPreference) {
      if (qrAutoClose.acceptCredentialHandoff(event)) {
        _acceptCredentialEvent(event);
        if (event.revoked) _retireCredentialContext();
      }
      return;
    }
    if (event.purpose == CredentialHandoffPurpose.signing) {
      if (stage != AppStage.requestReview) return;
      final id = event.id!;
      final accepted = event.begin
          ? requests.beginCredentialHandoff(id, event.token, event.remainingMs!)
          : event.launched
          ? requests.markCredentialHandoffLaunched(
              id,
              event.token,
              event.remainingMs!,
            )
          : requests.endCredentialHandoff(
              id,
              event.token,
              revoked: event.revoked,
            );
      if (accepted) {
        _acceptCredentialEvent(event);
        if (event.revoked) {
          _retireCredentialContext();
          unawaited(closeRequestReview());
        }
      }
      return;
    }
    if (event.purpose != CredentialHandoffPurpose.entry) {
      if (_acceptNativeCredentialHandoff(event)) _acceptCredentialEvent(event);
      return;
    }
    if (networkBusy) {
      if (event.begin) {
        if (_networkCredentialUsed ||
            _networkCredentialWindow != null ||
            !_credentialOperationIsCurrent(_privateOwner.current!)) {
          return;
        }
        _networkCredentialUsed = true;
        _networkCredentialWindow = _CredentialWindow(
          event,
          _accountNow,
          _retireCredentialContext,
        );
      } else if (_networkCredentialWindow?.accept(event) != true) {
        return;
      }
      if (event.revoked) _retireCredentialContext();
      _acceptCredentialEvent(event);
      return;
    }
    if (event.begin) {
      if (!inventoryBusy ||
          _inventoryAuthenticationEpoch == null ||
          _inventoryAuthenticationEpoch != _inventoryEpoch ||
          _entryCredentialUsedEpoch == _inventoryAuthenticationEpoch ||
          _entryCredentialWindow != null) {
        return;
      }
      _entryCredentialEpoch = _inventoryAuthenticationEpoch;
      _entryCredentialUsedEpoch = _inventoryAuthenticationEpoch;
      _entryCredentialWindow = _CredentialWindow(
        event,
        _accountNow,
        _retireCredentialContext,
      );
    } else if (!_ownsEntryCredentialHandoff ||
        _entryCredentialWindow?.accept(event) != true) {
      return;
    }
    if (event.revoked) _retireCredentialContext();
    _acceptCredentialEvent(event);
  }

  bool get networkBusy => _privateOwner.isKind(PrivateOperationKind.network);
  AppMessage? networkMessage;
  NativeFailure? networkFailure;
  AppNetworkTarget? networkTargetLabel;
  String? _networkOperationId;
  _CredentialWindow? _networkCredentialWindow;
  bool _networkCredentialUsed = false;

  bool get canSwitchNetwork =>
      _networkVerified &&
      hasLockedVault &&
      !busy &&
      !accountNames.busy &&
      !requests.hasOwner &&
      !addresses.hasOwner &&
      stage == AppStage.shell;

  Future<String?> captureNetworkEdit() => _network is PlatformNetworkService
      ? WalletSelectionSession.capture()
      : Future.value(null);

  Future<void> switchNetwork(
    bool testnet, {
    String? session,
    int? presentationEpoch,
  }) async {
    if (presentationEpoch != null && presentationEpoch != _walletEntryEpoch) {
      return;
    }
    final target = testnet ? 2 : 1;
    if (!canSwitchNetwork || target == signerNetworkState.network) return;
    final lease = _beginOperation(PrivateOperationKind.network);
    if (lease == null) return;
    final route = _state.stamp;
    final operation = newPrivateOperationId();
    _networkOperationId = operation;
    _networkCredentialUsed = false;
    networkMessage = null;
    networkFailure = null;
    networkTargetLabel = target == 2
        ? AppNetworkTarget.testnet
        : AppNetworkTarget.mainnet;
    _settingsNamePresentation = null;
    ++_inventoryEpoch;
    inventoryBusy = false;
    ++_walletContextEpoch;
    notifyListeners();
    var committed = false;
    try {
      final selected = await _network.switchTo(target, session: session);
      committed = true;
      if (!_active && !_disposed) await (_resume ??= Completer<void>()).future;
      if (_disposed ||
          !_credentialOperationIsCurrent(lease) ||
          _networkOperationId != operation) {
        return;
      }
      if (selected.network != target || route != _state.stamp) {
        throw const NativeFailure('vault_network_mismatch');
      }
      // Native publication is complete. Old presentation state can now retire.
      _invalidateAccountName();
      _ownCustodyFault = null;
      _entryInspectionFailure = null;
      _inventoryFailure = null;
      _inventoryDiagnostic = null;
      _establishedProfile = null;
      _establishedInventoryFault = false;
      _inventoryRequiresAuthentication = false;
      _expectedCreatedProfile = null;
      _walletContext = WalletContextKind.unavailable;
      _setupCleanupFault = false;
      inventory = null;
      _clearUnifiedScanFailure();
      recoveryMessage = null;
      phraseMessage = null;
      passphraseMessage = null;
      _coldEntryAttempted = false;
      _networkVerified = true;
      final observed = await _vault.inventory();
      if (_disposed ||
          !_credentialOperationIsCurrent(lease) ||
          route != _state.stamp) {
        return;
      }
      inventory = observed;
      if (observed.state == VaultState.empty) {
        _dispatch(AppEvent.networkEmpty);
      } else if (observed.state == VaultState.locked) {
        _establishedProfile = observed.profile;
        await _refreshWalletContext();
        if (_disposed ||
            !_credentialOperationIsCurrent(lease) ||
            route != _state.stamp) {
          return;
        }
        if (_walletContext != WalletContextKind.base &&
            _walletContext != WalletContextKind.passphrase) {
          throw const NativeFailure('vault_unavailable');
        }
        _dispatch(AppEvent.inventoryReady);
      } else {
        _dispatch(AppEvent.storageFault);
      }
    } on NativeFailure catch (failure) {
      if (!_disposed &&
          _credentialOperationIsCurrent(lease) &&
          (committed ||
              failure is NetworkActivationUncertain ||
              const {
                NativeFailureKind.custodyMissing,
                NativeFailureKind.custodyCorrupt,
                NativeFailureKind.storage,
                NativeFailureKind.networkMismatch,
              }.contains(NativeFailureInfo(failure).kind))) {
        if (failure is NetworkActivationUncertain) {
          _networkVerified = false;
          inventory = null;
          _walletContext = WalletContextKind.unavailable;
          _invalidateAccountName();
        }
        _ownCustodyFault = CustodyFault.fromCode(
          failure.code,
          diagnostic: failure.diagnostic,
        );
        _entryInspectionFailure = _EntryInspectionFailure.fromNative(failure);
        _dispatch(AppEvent.storageFault);
      } else if (!_disposed && _credentialOperationIsCurrent(lease)) {
        if (!const {
          NativeFailureKind.cancelled,
          NativeFailureKind.denied,
          NativeFailureKind.busy,
          NativeFailureKind.inactive,
        }.contains(NativeFailureInfo(failure).kind)) {
          networkFailure = failure;
        }
        networkMessage = switch (NativeFailureInfo(failure).kind) {
          NativeFailureKind.cancelled || NativeFailureKind.denied => null,
          NativeFailureKind.busy ||
          NativeFailureKind.inactive => AppMessage.networkBusy,
          NativeFailureKind.authenticationFailed =>
            AppMessage.authenticationFailed,
          NativeFailureKind.authenticationLocked =>
            AppMessage.authenticationLocked,
          NativeFailureKind.authenticationTimeout =>
            AppMessage.authenticationTimeout,
          NativeFailureKind.authenticationUnavailable =>
            AppMessage.authenticationUnavailable,
          _ => AppMessage.networkChangeFailed,
        };
      }
    } finally {
      if (_networkOperationId == operation) {
        _networkOperationId = null;
        _networkCredentialWindow?.close();
        _networkCredentialWindow = null;
      }
      _settleOperation(lease, PrivateCloseOutcome.released);
      notifyListeners();
    }
    if (!_disposed && hasLockedVault) {
      await _refreshWalletContext();
      await _loadPresentationForVerifiedVault();
    }
  }

  bool _networkVerified = false;
  RecoveryProfile? selectedProfile;
  AppMessage? recoveryMessage;
  Object? _setupInterruptionReceipt;
  bool _setupInterruptionAckInFlight = false;

  Object? get setupInterruptionReceipt =>
      stage == AppStage.welcome &&
          recoveryMessage == AppMessage.recoveryInterrupted
      ? _setupInterruptionReceipt
      : null;

  Future<void> acknowledgeSetupInterruption() async {
    if (_disposed ||
        !_active ||
        setupInterruptionReceipt == null ||
        _setupInterruptionAckInFlight) {
      return;
    }
    final navigation = _navigationEpoch;
    _setupInterruptionAckInFlight = true;
    try {
      await _vault.acknowledgeSetupInterruption();
      if (!_disposed && navigation == _navigationEpoch) {
        _setupInterruptionReceipt = null;
      }
    } on NativeFailure {
      // A later inventory observation may offer the unconsumed result again.
    } finally {
      _setupInterruptionAckInFlight = false;
    }
  }

  UnifiedScanFailureNotice? _unifiedScanFailureNotice;
  UnifiedScanFailureNotice? get unifiedScanFailureNotice =>
      _unifiedScanFailureNotice;
  bool inventoryBusy = false;
  _InventoryRequest? _pendingInventory;
  _InventoryFlight? _inventoryFlight;
  bool get recoveryBusy => _privateOwner.isKind(PrivateOperationKind.recovery);
  bool get phraseBusy =>
      _privateOwner.isKind(PrivateOperationKind.phrase) &&
      _privateOwner.current!.phase != PrivateOperationPhase.opening;
  bool phraseAcknowledged = false;
  AppMessage? phraseMessage;
  NativeFailure? _phraseAttemptFailure;
  bool get retirementBusy =>
      _privateOwner.isKind(PrivateOperationKind.retirement) &&
      _privateOwner.current!.phase != PrivateOperationPhase.opening;
  AppMessage? retirementMessage;
  RetirementDiagnostic? _retirementDiagnostic;
  RetirementDiagnostic? get retirementDiagnostic => _retirementDiagnostic;
  _RetirementAttempt? _retirementAttempt;
  AppStage _retirementOrigin = AppStage.shell;
  AppStage _phraseOrigin = AppStage.shell;
  String? _phraseId;
  int _phraseEpoch = 0;
  bool get _phraseClosing =>
      _privateOwner.isKind(PrivateOperationKind.phrase) &&
      _privateOwner.current!.phase == PrivateOperationPhase.closing;
  bool get accountBusy =>
      _privateOwner.isKind(PrivateOperationKind.account) &&
      (_accountClosing || accountDisplay == null);
  bool accountAcknowledged = false;
  AccountDisplay? accountDisplay;
  AccountDisplay? _pendingAccountDisplay;
  AppMessage? accountMessage;
  String? _accountId;
  int _accountEpoch = 0;
  Timer? _accountTimeout;
  Duration? _accountDisplayDeadline;
  bool get _accountClosing =>
      _privateOwner.isKind(PrivateOperationKind.account) &&
      _privateOwner.current!.phase == PrivateOperationPhase.closing;
  var _navigationEpoch = 0;
  int? _restoreEntryIntent;
  bool _restoreEntryRoute = false;
  var _privateRouteEpoch = 0;
  var _inventoryEpoch = 0;
  var _completedInventorySerial = 0;
  var _accountNameEpoch = 0;
  int? _presentationRefreshEpoch;
  var _accountNameAvailable = false;
  ({AccountDisplayName name, int networkEpoch})? _settingsNamePresentation;
  VaultSetupMetadata? setupMetadata;
  bool setupMetadataKnown = false;
  bool connectionIntroductionPending = false;
  var _disposed = false;
  var _active = true;
  bool _backgrounded = false;
  int _seenSigningReadSerial = 0;
  Completer<void>? _resume;
  RecoveryProfile? _expectedCreatedProfile;
  int _setupCompletionSerial = 0;
  String? _establishedProfile;
  bool _establishedInventoryFault = false;
  bool _setupCleanupFault = false;
  CustodyFault? _ownCustodyFault;
  _PrivateRead? _accountRead, _phraseRead;
  Future<void>? _accountCleanup, _phraseCleanup;
  bool _accountReturnHomeAfterCleanup = false;
  AppStage _guideOrigin = AppStage.storageBlocked;
  RecoveryTopic recoveryTopic = RecoveryTopic.deviceFault;
  VaultProblem? guideProblem;
  AppMessage? unlockHelpMessage;

  CustodyFault? get custodyFault =>
      _ownCustodyFault ?? requests.custodyFault ?? addresses.custodyFault;

  /// Exact native reveal ID while its live QR display can be presented.
  String? get accountDisplayId {
    final display = accountDisplay;
    return !_disposed &&
            _active &&
            stage == AppStage.accountReveal &&
            !accountBusy &&
            !_accountClosing &&
            display != null &&
            !display.isClosed &&
            _accountRead?.id == _accountId
        ? _accountId
        : null;
  }

  bool get hasTimedAccountDisplay =>
      accountDisplay != null &&
      !accountDisplay!.isClosed &&
      _accountDisplayDeadline != null;

  Duration get accountDisplayRemaining {
    if (!hasTimedAccountDisplay) return Duration.zero;
    final remaining = _accountDisplayDeadline! - _accountNow();
    return remaining.isNegative ? Duration.zero : remaining;
  }

  bool get hasPassphraseWallet =>
      _walletContext == WalletContextKind.passphrase;
  bool get hasViewingContext => _walletContext != WalletContextKind.unavailable;
  bool get canManagePassphraseWallet =>
      !busy &&
      hasLockedVault &&
      stage == AppStage.shell &&
      !addresses.hasOwner &&
      _walletContext != WalletContextKind.unavailable;
  AccountAvatar? get accountAvatar => accountAvatars.value;
  bool get canEditAccountAvatar =>
      !busy &&
      !accountNames.busy &&
      !accountAvatars.saving &&
      stage == AppStage.shell &&
      accountAvatars.canBeginEdit &&
      accountAvatars.allowed;

  Future<void> refreshAccountAvatar() async {
    if (canEditAccountAvatar) await accountAvatars.load();
  }

  /// Acknowledged Settings paint only; never an edit or signing admission.
  AccountDisplayName? get settingsAccountNamePresentation {
    final snapshot = _settingsNamePresentation;
    if (snapshot == null ||
        _disposed ||
        !_active ||
        stage != AppStage.shell ||
        !hasLockedVault ||
        _walletContext != WalletContextKind.base ||
        snapshot.networkEpoch != signerNetworkState.epoch ||
        accountNames.busy ||
        inventoryBusy ||
        networkBusy ||
        passphraseBusy ||
        recoveryBusy ||
        _retirementAttempt != null ||
        custodyFault != null ||
        _setupCleanupFault ||
        _establishedInventoryFault) {
      return null;
    }
    return snapshot.name;
  }

  /// The existing lifecycle decision, observed only to retire public paint.
  bool get accountPresentationBackgrounded => _backgrounded;

  /// Display refresh observation only; grants no editing or custody authority.
  bool get accountPresentationRefreshing =>
      !_disposed &&
      _active &&
      stage == AppStage.shell &&
      hasLockedVault &&
      _presentationRefreshEpoch == _accountNameEpoch;

  bool get accountNameAvailable =>
      _accountNameAvailable && hasViewingContext && !hasPassphraseWallet;
  AccountDisplayName get accountDisplayName => hasPassphraseWallet
      ? AccountDisplayName.defaultAccount0
      : _accountNameAvailable
      ? accountNames.value
      : AccountDisplayName.defaultAccount0;
  bool get _hasRetainedHomePresentation =>
      _foregroundPresentationRefresh &&
      _homePresentationContext != null &&
      _homePresentationName != null &&
      hasLockedVault &&
      stage == AppStage.shell;
  bool get hasHomePresentation =>
      hasViewingContext || _hasRetainedHomePresentation;
  bool get homeShowsPassphraseBadge => _hasRetainedHomePresentation
      ? _homePresentationContext == WalletContextKind.passphrase
      : hasPassphraseWallet;
  bool get homeAccessUnavailable =>
      hasLockedVault &&
      (_homePresentationRefreshFailed ||
          (!hasViewingContext && !_hasRetainedHomePresentation));
  String? get homeAccountLabel => _hasRetainedHomePresentation
      ? _homePresentationName!.homeLabel
      : hasViewingContext
      ? accountDisplayName.homeLabel
      : null;
  String? get signingAccountLabel =>
      hasViewingContext ? accountDisplayName.signingLabel : null;
  int get setupCompletionSerial => _setupCompletionSerial;
  bool get _privateWork =>
      _inventoryAuthenticating ||
      !_privateOwner.isIdle ||
      _retirementAttempt != null ||
      (requests.hasOwner && !requests.canStart) ||
      addresses.hasOwner ||
      signer.busy;

  bool get canOpenRecoveryGuide =>
      !_disposed &&
      _active &&
      !inventoryBusy &&
      !_privateWork &&
      (stage == AppStage.storageBlocked ||
          stage == AppStage.shell ||
          ((stage == AppStage.welcome || stage == AppStage.protection) &&
              recoveryMessage == AppMessage.recoveryScreenshotExposure) ||
          (stage == AppStage.retirement && canLaunchRetirement) ||
          stage == AppStage.recoveryGuide);
  bool get guideFromStorage => _guideOrigin == AppStage.storageBlocked;
  VaultProblem get storageProblem {
    final entryInspection = _entryInspectionFailure;
    final currentInspectionCode = _inventoryContextIsEntry
        ? null
        : _inventoryFailure ?? inventory?.inspectionCode;
    final classificationCode =
        currentInspectionCode ?? entryInspection?.classificationCode;
    final primaryPhraseCode = _phraseSupportCode(_phraseAttemptFailure?.code);
    final primaryPhraseDiagnostic = _phraseAttemptFailure?.diagnostic;
    if (_walletLockPending ||
        _setupCleanupFault ||
        requests.hasCleanupFault ||
        addresses.hasCleanupFault) {
      return VaultProblem.cleanup(
        custodyFault: custodyFault,
        retirementDiagnostic: _retirementDiagnostic,
        inspectionCode: currentInspectionCode,
        entryInspectionCode: entryInspection?.supportCode,
        entryInspectionDiagnostic: entryInspection?.diagnostic,
        primaryPhraseCode: primaryPhraseCode,
        primaryPhraseDiagnostic: primaryPhraseDiagnostic,
        inventoryDiagnostic: _inventoryDiagnostic,
      );
    }
    if (custodyFault case final fault?) {
      return VaultProblem.custody(
        fault.kind,
        custodyFault: fault,
        inspectionCode: currentInspectionCode,
        entryInspectionCode: entryInspection?.supportCode,
        entryInspectionDiagnostic: entryInspection?.diagnostic,
        primaryPhraseCode: primaryPhraseCode,
        primaryPhraseDiagnostic: primaryPhraseDiagnostic,
        inventoryDiagnostic: _inventoryDiagnostic,
      );
    }
    if (classificationCode == VaultInspectionCode.networkMismatch) {
      return VaultProblem.observation(
        VaultProblemKind.networkMismatch,
        inspectionCode: currentInspectionCode,
        entryInspectionCode: entryInspection?.supportCode,
        entryInspectionDiagnostic: entryInspection?.diagnostic,
        primaryPhraseCode: primaryPhraseCode,
        primaryPhraseDiagnostic: primaryPhraseDiagnostic,
        inventoryDiagnostic: _inventoryDiagnostic,
      );
    }
    if (_inventoryRequiresAuthentication &&
        const {
          VaultInspectionCode.iosInteractionRequired,
          VaultInspectionCode.entryAuthenticationRequired,
          VaultInspectionCode.inspectionCancelled,
          VaultInspectionCode.inspectionDenied,
          VaultInspectionCode.inspectionExpired,
          VaultInspectionCode.authenticationFailed,
          VaultInspectionCode.authenticationLocked,
          VaultInspectionCode.authenticationTimeout,
          VaultInspectionCode.authenticationUnavailable,
        }.contains(classificationCode)) {
      return VaultProblem.observation(
        VaultProblemKind.authenticationRequired,
        inspectionCode: currentInspectionCode,
        entryInspectionCode: entryInspection?.supportCode,
        entryInspectionDiagnostic: entryInspection?.diagnostic,
        primaryPhraseCode: primaryPhraseCode,
        primaryPhraseDiagnostic: primaryPhraseDiagnostic,
        inventoryDiagnostic: _inventoryDiagnostic,
      );
    }
    if (_expectedCreatedProfile != null) {
      return VaultProblem.observation(
        VaultProblemKind.setupUnverified,
        inspectionCode: currentInspectionCode,
        entryInspectionCode: entryInspection?.supportCode,
        entryInspectionDiagnostic: entryInspection?.diagnostic,
        primaryPhraseCode: primaryPhraseCode,
        primaryPhraseDiagnostic: primaryPhraseDiagnostic,
        inventoryDiagnostic: _inventoryDiagnostic,
      );
    }
    return VaultProblem.observation(
      switch (inventory?.state) {
        VaultState.empty when _establishedProfile != null =>
          VaultProblemKind.missing,
        VaultState.locked
            when _establishedProfile != null &&
                inventory?.profile != _establishedProfile =>
          VaultProblemKind.profileChanged,
        VaultState.missing => VaultProblemKind.missing,
        VaultState.corrupt => VaultProblemKind.corrupt,
        VaultState.inconsistent => VaultProblemKind.inconsistent,
        _ => VaultProblemKind.unavailable,
      },
      inspectionCode: currentInspectionCode,
      entryInspectionCode: entryInspection?.supportCode,
      entryInspectionDiagnostic: entryInspection?.diagnostic,
      primaryPhraseCode: primaryPhraseCode,
      primaryPhraseDiagnostic: primaryPhraseDiagnostic,
      inventoryDiagnostic: _inventoryDiagnostic,
    );
  }

  static String? _phraseSupportCode(String? code) {
    if (code == null) return null;
    return NativeFailureInfo(NativeFailure(code)).terminal ||
            const {
              'phrase_not_supported',
              'invalid_phrase_result',
              'invalid_phrase_id',
            }.contains(code)
        ? code
        : 'phrase_unavailable';
  }

  void _newPrivateRoute() {
    ++_navigationEpoch;
    ++_privateRouteEpoch;
    _phraseAttemptFailure = null;
    _inventoryDiagnostic = null;
    requests.invalidateRetiredFailures();
    addresses.invalidateRetiredFailures();
  }

  void _blockAfterCleanup() {
    if (_disposed ||
        _privateWork ||
        stage == AppStage.recoveryGuide ||
        stage == AppStage.retirement) {
      return;
    }
    if (custodyFault != null ||
        _setupCleanupFault ||
        requests.hasCleanupFault ||
        addresses.hasCleanupFault) {
      ++_inventoryEpoch;
      _invalidateAccountName();
      inventoryBusy = false;
      phraseAcknowledged = false;
      accountAcknowledged = false;
      _dispatch(AppEvent.storageFault);
    }
  }

  Future<void> _latePrivateFault(
    _PrivateRead read,
    CustodyFault fault, {
    required bool phrase,
  }) async {
    bool matches() =>
        !_disposed &&
        identical(phrase ? _phraseRead : _accountRead, read) &&
        read.cleanup != null &&
        read.cleanupEpoch == (phrase ? _phraseEpoch : _accountEpoch) &&
        read.cleanupRoute == _privateRouteEpoch;
    if (!matches()) return;
    _ownCustodyFault ??= fault;
    await read.cleanup;
    if (!matches()) return;
    _blockAfterCleanup();
    notifyListeners();
  }

  bool get busy =>
      walletEntryBusy ||
      networkBusy ||
      qrAutoClose.changing ||
      oneTimeAddressVerification.changing ||
      signer.busy ||
      inventoryBusy ||
      _inventoryAuthenticating ||
      recoveryBusy ||
      phraseBusy ||
      passphraseBusy ||
      accountBusy ||
      retirementBusy ||
      _retirementAttempt != null ||
      requests.busy ||
      requests.hasCleanupFault ||
      addresses.busy ||
      addresses.hasCleanupFault ||
      unified.busy ||
      unified.hasCleanupFault ||
      !_active;
  bool get hasLockedVault =>
      _walletEntryState == WalletEntryState.opened &&
      !_walletLockPending &&
      _networkVerified &&
      _retirementAttempt == null &&
      !_setupCleanupFault &&
      custodyFault == null &&
      !requests.hasCleanupFault &&
      !addresses.hasCleanupFault &&
      !unified.hasCleanupFault &&
      _expectedCreatedProfile == null &&
      inventory?.state == VaultState.locked &&
      (_establishedProfile == null ||
          inventory?.profile == _establishedProfile);
  bool get canViewRecoveryWords =>
      _walletEntryState == WalletEntryState.opened &&
      _networkVerified &&
      !busy &&
      !_setupCleanupFault &&
      custodyFault == null &&
      inventory?.recoveryEligible == true &&
      _retirementAttempt == null &&
      !requests.hasCleanupFault &&
      !addresses.hasOwner &&
      !addresses.hasCleanupFault &&
      const {
        AppStage.shell,
        AppStage.storageBlocked,
        AppStage.phraseView,
      }.contains(stage);
  List<RecoveryProfile> get recoveryProfiles =>
      signer.capability?.recoveryProfiles ?? const [];
  bool get canAttemptRecovery =>
      _networkVerified &&
      !busy &&
      !_setupCleanupFault &&
      _expectedCreatedProfile == null &&
      custodyFault == null &&
      _canSetUpObservedStore &&
      selectedProfile != null &&
      recoveryProfiles.contains(selectedProfile) &&
      !requests.hasOwner &&
      !requests.hasCleanupFault &&
      !addresses.hasOwner &&
      !addresses.hasCleanupFault &&
      (stage == AppStage.protection || stage == AppStage.shell);

  bool get _canEnterRestore =>
      !_disposed &&
      _active &&
      _networkVerified &&
      !busy &&
      !_setupCleanupFault &&
      _expectedCreatedProfile == null &&
      custodyFault == null &&
      _canSetUpObservedStore &&
      !requests.hasOwner &&
      !requests.hasCleanupFault &&
      !addresses.hasOwner &&
      !addresses.hasCleanupFault;

  bool get _canSetUpObservedStore =>
      (_walletEntryState == WalletEntryState.closed &&
          inventory?.state == VaultState.empty) ||
      (_walletEntryState == WalletEntryState.adding &&
          const {
            VaultState.empty,
            VaultState.locked,
          }.contains(inventory?.state));

  RecoveryProfile? get _preferredSetupProfile {
    if (_walletEntryState == WalletEntryState.adding &&
        inventory?.state == VaultState.locked) {
      for (final profile in recoveryProfiles) {
        if (profile.wireId == inventory?.profile) return profile;
      }
      return null;
    }
    return signer.capability?.preferredRecoveryProfile;
  }

  bool _isLiveRestoreRoute(int routeEpoch) =>
      _navigationEpoch == routeEpoch &&
      stage == AppStage.protection &&
      _restoreEntryRoute &&
      _canEnterRestore;

  bool _isLiveRestoreEntry(int intent) =>
      _restoreEntryIntent == intent && _isLiveRestoreRoute(intent);

  void _cancelRestoreEntry() {
    if (_restoreEntryIntent == null && !_restoreEntryRoute) return;
    _restoreEntryIntent = null;
    _restoreEntryRoute = false;
    ++_navigationEpoch;
  }

  void setActive(bool active) {
    if (_disposed) return;
    _active = active;
    if (!active) {
      _cancelRestoreEntry();
      ++_walletContextEpoch;
      if (!_inventoryAuthenticating) {
        final flight = _inventoryFlight;
        if (flight != null) {
          // Retain only the public observation trigger. An admitted protected
          // read is never replayed after a lifecycle interruption.
          _pendingInventory ??= (
            reason: flight.request.reason,
            authenticate: false,
          );
        }
        ++_inventoryEpoch;
        inventoryBusy = false;
      }
      // A native full-screen intent also hides the Flutter host view. Native
      // scene/Activity callbacks own cancellation before irreversible commit.
      if (stage == AppStage.accountReveal && !accountBusy) {
        unawaited(closeAccountReveal());
      }
      if (stage == AppStage.phraseView && !phraseBusy) {
        phraseAcknowledged = false;
      }
    } else {
      _resume?.complete();
      _resume = null;
      if (!networkBusy &&
          !recoveryBusy &&
          !_inventoryAuthenticating &&
          !phraseBusy &&
          !passphraseBusy &&
          !accountBusy &&
          _retirementAttempt == null &&
          stage != AppStage.requestReview &&
          stage != AppStage.unifiedScan &&
          stage != AppStage.addressCheck &&
          stage != AppStage.phraseView &&
          stage != AppStage.accountReveal &&
          stage != AppStage.recoveryGuide &&
          stage != AppStage.retirement) {
        if (_backgrounded) {
          _backgrounded = false;
          unawaited(_refreshSessionInventory());
        } else {
          unawaited(_drainInventory());
        }
      }
    }
    notifyListeners();
  }

  Future<void> refreshInventory() => _requestInventory(
    stage == AppStage.loading
        ? _InventoryReason.coldEntry
        : _InventoryReason.manualRetry,
  );

  Future<void> refreshAccountName() async {
    if (_disposed || !_active || stage != AppStage.shell || !hasLockedVault) {
      _invalidateAccountName(notify: true);
      return;
    }
    if (accountNames.busy) return;
    await _loadPresentationForVerifiedVault();
  }

  Future<void> _refreshSessionInventory() =>
      _requestInventory(_InventoryReason.foreground);

  Future<void> inspectStorage() => _walletLockPending
      ? _lockAndEnterWallet(add: false)
      : _requestInventory(_InventoryReason.manualRetry, authenticate: true);

  bool get canManageWallet =>
      !_disposed &&
      _active &&
      stage == AppStage.shell &&
      hasLockedVault &&
      !busy &&
      !accountNames.busy &&
      !accountAvatars.saving &&
      !_privateWork &&
      !addresses.hasOwner &&
      !unified.busy;

  Future<void> lockWallet() => _lockAndEnterWallet(add: false);
  Future<void> addWallet() => _lockAndEnterWallet(add: true);

  Future<void> closeWalletFull() async {
    if (_disposed ||
        !_active ||
        busy ||
        (stage != AppStage.walletFull &&
            !(stage == AppStage.welcome &&
                _walletEntryState == WalletEntryState.adding))) {
      return;
    }
    _walletEntryState = WalletEntryState.closed;
    _walletLockPending = true;
    _dispatch(AppEvent.walletEntryClosed);
    _pendingInventory = (
      reason: _InventoryReason.coldEntry,
      authenticate: false,
    );
    await _drainInventory();
  }

  /// Drops display caches and publication epochs, without editing stored metadata
  /// or abandoning native owners that still have to drain.
  void _retireWalletPresentation() {
    _walletEntryState = WalletEntryState.closed;
    ++_walletEntryEpoch;
    ++_inventoryEpoch;
    ++_navigationEpoch;
    ++_privateRouteEpoch;
    ++_walletContextEpoch;
    _pendingInventory = null;
    _inventoryAuthenticationEpoch = null;
    _clearEntryCredentialHandoff();
    inventoryBusy = false;
    _coldEntryAttempted = false;
    _walletContext = WalletContextKind.unavailable;
    _establishedProfile = null;
    _expectedCreatedProfile = null;
    _establishedInventoryFault = false;
    _invalidateAccountName();
    accountNames.invalidate();
    connectionIntroductionPending = false;
    accountAcknowledged = false;
    phraseAcknowledged = false;
    accountMessage = null;
    phraseMessage = null;
    passphraseMessage = null;
    retirementMessage = null;
    recoveryMessage = null;
    _clearUnifiedScanFailure();
    networkMessage = null;
    networkFailure = null;
    networkTargetLabel = null;
    section = AppSection.home;
  }

  Future<void> _lockAndEnterWallet({required bool add}) async {
    if (!_walletLockPending && !canManageWallet) return;
    if (_disposed || !_active || walletEntryBusy || !_privateOwner.isIdle) {
      return;
    }
    final lease = _beginOperation(PrivateOperationKind.walletLock);
    if (lease == null) return;
    final observed = inventory;
    _walletLockPending = true;
    _retireWalletPresentation();
    _dispatch(AppEvent.walletEntryClosed);
    final epoch = _walletEntryEpoch;
    notifyListeners();
    var locked = false;
    try {
      // An explicit wallet switch terminally retires accepted round prefixes too.
      await requests.close(terminal: true);
      await addresses.close();
      await unified.close();
      if (requests.hasCleanupFault ||
          addresses.hasCleanupFault ||
          unified.hasCleanupFault) {
        throw const NativeFailure('wallet_lock_unconfirmed');
      }
      await _vault.lockWallet();
      locked = true;
      if (_disposed || epoch != _walletEntryEpoch) return;
      _walletLockPending = false;
      if (!_active) return;
      requests.acceptVerifiedWalletLock();
      await _vault.verifyNetwork();
      if (_disposed || !_active || epoch != _walletEntryEpoch) return;
      if (add) {
        _walletEntryState = WalletEntryState.adding;
        inventory = observed;
        _dispatch(AppEvent.walletSetup);
      } else {
        inventory = null;
        _dispatch(AppEvent.walletEntryClosed);
        _pendingInventory = (
          reason: _InventoryReason.coldEntry,
          authenticate: false,
        );
      }
    } catch (_) {
      if (!_disposed && epoch == _walletEntryEpoch) {
        // No custody file mutation is involved. Keep a retryable lock fence,
        // rather than turning a missing ACK into a permanent storage fault.
        _walletLockPending = !locked;
        _inventoryRequiresAuthentication = true;
        _dispatch(AppEvent.storageFault);
        recoveryMessage = AppMessage.custodyCleanupUncertain;
      }
    } finally {
      _settleOperation(lease, PrivateCloseOutcome.released);
      if (!_disposed) {
        notifyListeners();
        await _drainInventory();
      }
    }
  }

  Future<void> _requestInventory(
    _InventoryReason reason, {
    bool authenticate = false,
  }) async {
    final pending = _pendingInventory;
    _pendingInventory = (
      reason: reason,
      authenticate: authenticate || (pending?.authenticate ?? false),
    );
    await _drainInventory();
  }

  Future<void> _drainInventory() async {
    if (_pendingInventory == null ||
        _disposed ||
        !_active ||
        inventoryBusy ||
        _inventoryFlight != null ||
        _inventoryAuthenticating ||
        !_privateOwner.isIdle ||
        _retirementAttempt != null ||
        stage == AppStage.retirement ||
        stage == AppStage.walletRemoved ||
        stage == AppStage.walletFull ||
        stage == AppStage.requestReview ||
        requests.hasOwner ||
        requests.hasCleanupFault ||
        stage == AppStage.addressCheck ||
        stage == AppStage.recoveryGuide ||
        addresses.hasOwner ||
        addresses.hasCleanupFault) {
      return;
    }
    if (_walletLockPending) {
      await _lockAndEnterWallet(add: false);
      return;
    }
    final request = _pendingInventory!;
    _pendingInventory = null;
    final flight = _InventoryFlight(request);
    _inventoryFlight = flight;
    late final _InventoryReadOutcome outcome;
    try {
      outcome = await _readInventory(authenticate: request.authenticate);
    } finally {
      if (identical(_inventoryFlight, flight)) _inventoryFlight = null;
    }
    if (outcome == _InventoryReadOutcome.deferred) {
      _pendingInventory ??= (reason: request.reason, authenticate: false);
    } else if (_pendingInventory != null) {
      // Another real trigger arrived while this observation was in flight.
      await _drainInventory();
    }
  }

  Future<_InventoryReadOutcome> _readInventory({
    bool authenticate = false,
  }) async {
    final route = _state.stamp;
    _settingsNamePresentation = null;
    final epoch = ++_inventoryEpoch;
    final routeOnLoad =
        stage == AppStage.loading || stage == AppStage.storageBlocked;
    inventoryBusy = true;
    var entryRequested = authenticate;
    if (entryRequested) {
      _entryInspectionFailure = null;
      _inventoryFailure = null;
      _inventoryDiagnostic = null;
      _coldEntryAttempted = true;
      _inventoryAuthenticationEpoch = epoch;
    }
    notifyListeners();
    VaultInventory? observed;
    VaultInspectionCode? failureCode;
    NativeSupportDiagnostic? failureDiagnostic;
    NativeFailure? caughtFailure;
    var openedProof = false;
    var setupRequested = false;
    Future<void> enter() async {
      entryRequested = true;
      _coldEntryAttempted = true;
      _inventoryAuthenticationEpoch = epoch;
      _entryInspectionFailure = null;
      notifyListeners();
      switch (await _vault.inspect()) {
        case VaultEntryOpened(:final inventory):
          observed = inventory;
          openedProof = true;
        case VaultEntryObserved(:final inventory):
          observed = inventory;
        case VaultEntrySetup():
          // Native has drained the keypad owner and locked its selection.
          // This public observation cannot prompt or open any wallet.
          observed = await _vault.inventory();
          setupRequested = true;
        case VaultEntryCancelled():
          caughtFailure = const NativeFailure('vault_cancelled');
          failureCode = VaultInspectionCode.inspectionCancelled;
      }
    }

    try {
      if (!_networkVerified) {
        await _vault.verifyNetwork();
        _networkVerified = true;
      }
      if (authenticate) {
        await enter();
      } else {
        observed = await _vault.inventory();
        // A storage hint may finish after departure. It cannot admit a new
        // native keypad/protected read in the retired lifecycle generation.
        if (_disposed || !_active || epoch != _inventoryEpoch) {
          return _InventoryReadOutcome.stale;
        }
        if (observed?.state == VaultState.locked &&
            (_walletEntryState != WalletEntryState.opened ||
                _expectedCreatedProfile != null) &&
            (_walletEntryState != WalletEntryState.adding ||
                _expectedCreatedProfile != null)) {
          if (!_coldEntryAttempted || _expectedCreatedProfile != null) {
            await enter();
          } else {
            caughtFailure = const NativeFailure(
              'vault_authentication_required',
            );
            failureCode = VaultInspectionCode.entryAuthenticationRequired;
          }
        }
      }
    } on NativeFailure catch (failure) {
      caughtFailure = failure;
      if (failure is! CustodyFault) {
        failureCode = VaultInspectionCode.fromFailure(failure.code);
      }
      failureDiagnostic = failure.diagnostic;
    } catch (_) {
      caughtFailure = const NativeFailure('vault_inventory_unavailable');
      failureCode = VaultInspectionCode.channelUnavailable;
    }
    final settledFailure = caughtFailure;
    final settledInventory = observed;
    if (entryRequested && !_disposed && !_active) {
      _resume ??= Completer<void>();
      await _resume!.future;
    }
    if (entryRequested && _inventoryAuthenticationEpoch == epoch) {
      _clearEntryCredentialHandoff();
      _inventoryAuthenticationEpoch = null;
    }
    if (_disposed || !_active || epoch != _inventoryEpoch) {
      if (entryRequested && !_disposed && _active && !inventoryBusy) {
        unawaited(refreshInventory());
      }
      return _InventoryReadOutcome.stale;
    }
    inventoryBusy = false;
    if (settledFailure != null && NativeFailureInfo(settledFailure).deferred) {
      if (entryRequested && route.stage == AppStage.loading) {
        _pendingInventory = (
          reason: _InventoryReason.coldEntry,
          authenticate: true,
        );
      }
      // Observation or proven non-admission only; never replay a protected
      // action here. A real foreground/owner-settled event drains this request.
      notifyListeners();
      return _InventoryReadOutcome.deferred;
    }
    if (route != _state.stamp) {
      notifyListeners();
      return _InventoryReadOutcome.stale;
    }
    if (setupRequested &&
        settledFailure == null &&
        const {
          VaultState.empty,
          VaultState.locked,
        }.contains(settledInventory?.state)) {
      _retireWalletPresentation();
      requests.acceptVerifiedWalletLock();
      inventory = settledInventory;
      _walletEntryState = WalletEntryState.adding;
      _dispatch(AppEvent.walletSetup);
      ++_completedInventorySerial;
      notifyListeners();
      return _InventoryReadOutcome.completed;
    }
    if (openedProof && settledFailure == null) {
      _walletEntryState = WalletEntryState.opened;
      _walletLockPending = false;
      passphraseMessage = null;
      accountMessage = null;
      phraseMessage = null;
    } else if (entryRequested) {
      _walletEntryState = WalletEntryState.closed;
      ++_walletEntryEpoch;
      _walletContext = WalletContextKind.unavailable;
      _invalidateAccountName();
      accountNames.invalidate();
    }
    inventory = settledInventory;
    if (settledInventory?.state == VaultState.empty) _clearUnifiedScanFailure();
    final protectedFailure = settledFailure is CustodyFault;
    if (settledFailure case final CustodyFault fault) {
      _ownCustodyFault ??= fault;
    }
    if (entryRequested) {
      _inventoryContextIsEntry = true;
      _inventoryFailure = null;
      _inventoryDiagnostic = null;
      if (settledFailure != null) {
        _entryInspectionFailure = _EntryInspectionFailure.fromNative(
          settledFailure,
        );
      } else if (settledInventory?.inspectionCode != null &&
          settledInventory?.state != VaultState.locked) {
        _entryInspectionFailure = _EntryInspectionFailure.fromObservation(
          settledInventory!,
        );
      }
    } else if (protectedFailure && _entryInspectionFailure == null) {
      _inventoryContextIsEntry = true;
      _inventoryFailure = null;
      _inventoryDiagnostic = null;
      _entryInspectionFailure = _EntryInspectionFailure.fromNative(
        settledFailure,
      );
    } else {
      _inventoryContextIsEntry = false;
      _inventoryFailure = failureCode;
      _inventoryDiagnostic = failureDiagnostic;
    }
    if (const {
          VaultInspectionCode.entryAuthenticationRequired,
          VaultInspectionCode.inspectionCancelled,
          VaultInspectionCode.inspectionDenied,
          VaultInspectionCode.inspectionExpired,
          VaultInspectionCode.authenticationFailed,
          VaultInspectionCode.authenticationLocked,
          VaultInspectionCode.authenticationTimeout,
          VaultInspectionCode.authenticationUnavailable,
        }.contains(failureCode) ||
        settledInventory?.inspectionCode ==
            VaultInspectionCode.iosInteractionRequired) {
      _inventoryRequiresAuthentication = true;
    } else if (settledInventory != null &&
        settledInventory.state != VaultState.unavailable) {
      _inventoryRequiresAuthentication = false;
    }
    if (_setupCleanupFault || custodyFault != null) {
      _dispatch(AppEvent.storageFault);
    } else if (_expectedCreatedProfile != null) {
      if (openedProof &&
          settledInventory?.state == VaultState.locked &&
          settledInventory?.profile == _expectedCreatedProfile!.wireId) {
        _expectedCreatedProfile = null;
        ++_setupCompletionSerial;
        connectionIntroductionPending = true;
        section = AppSection.home;
        _dispatch(AppEvent.inventoryReady);
        recoveryMessage = _setupCompletedMessage;
      } else {
        _dispatch(AppEvent.storageFault);
        recoveryMessage = _inventoryRequiresAuthentication
            ? null
            : AppMessage.setupUnverified;
      }
    } else if (_walletEntryState == WalletEntryState.adding &&
        settledFailure == null &&
        const {
          VaultState.empty,
          VaultState.locked,
        }.contains(settledInventory?.state)) {
      // Setup cancellation must not reopen a former wallet or start its PIN
      // prompt. The public storage hint only keeps this setup route usable.
    } else if (_establishedProfile != null &&
        (settledInventory?.state != VaultState.locked ||
            settledInventory?.profile != _establishedProfile)) {
      _establishedInventoryFault = true;
      _dispatch(AppEvent.storageFault);
      recoveryMessage = switch (settledInventory?.state) {
        VaultState.empty => AppMessage.establishedWalletMissing,
        VaultState.locked => AppMessage.establishedProfileChanged,
        _ => null,
      };
    } else if (settledInventory == null ||
        (settledInventory.state == VaultState.locked &&
            _walletEntryState != WalletEntryState.opened) ||
        !const {
          VaultState.empty,
          VaultState.locked,
        }.contains(settledInventory.state)) {
      _dispatch(AppEvent.storageFault);
    } else if (routeOnLoad) {
      _dispatch(
        settledInventory.state == VaultState.locked
            ? AppEvent.inventoryReady
            : AppEvent.inventoryEmpty,
      );
    } else if (settledInventory.state == VaultState.locked &&
        stage != AppStage.requestReview &&
        stage != AppStage.accountReveal &&
        stage != AppStage.phraseView) {
      _dispatch(AppEvent.inventoryReady);
    }
    if (!_setupCleanupFault &&
        custodyFault == null &&
        _expectedCreatedProfile == null &&
        _walletEntryState == WalletEntryState.opened &&
        settledInventory?.state == VaultState.locked &&
        (_establishedProfile == null ||
            settledInventory?.profile == _establishedProfile)) {
      if (stage != AppStage.phraseView) _phraseAttemptFailure = null;
      _entryInspectionFailure = null;
      _establishedProfile = settledInventory!.profile;
      if (_establishedInventoryFault) recoveryMessage = null;
      _establishedInventoryFault = false;
    }
    if (hasLockedVault) {
      await _refreshWalletContext();
    } else {
      ++_walletContextEpoch;
      _walletContext = WalletContextKind.unavailable;
    }
    if (_disposed || !_active || epoch != _inventoryEpoch) {
      return _InventoryReadOutcome.stale;
    }
    var presentationLoaded = true;
    if (hasLockedVault && stage == AppStage.shell) {
      presentationLoaded = await _loadPresentationForVerifiedVault();
    }
    if (_disposed || !_active || epoch != _inventoryEpoch) {
      return _InventoryReadOutcome.stale;
    }
    if (_foregroundPresentationRefresh) {
      if (settledFailure == null &&
          settledInventory?.state == VaultState.locked &&
          hasViewingContext &&
          presentationLoaded) {
        _completeHomePresentationRefresh();
      } else {
        _failHomePresentationRefresh();
      }
    }
    if (settledInventory?.setupInterrupted == true &&
        (stage == AppStage.welcome ||
            recoveryMessage == AppMessage.recoveryInterrupted)) {
      recoveryMessage = AppMessage.recoveryInterrupted;
      _setupInterruptionReceipt = Object();
    }
    ++_completedInventorySerial;
    notifyListeners();
    return _InventoryReadOutcome.completed;
  }

  Future<bool> _loadPresentationForVerifiedVault() async {
    _settingsNamePresentation = null;
    final epoch = ++_accountNameEpoch;
    _presentationRefreshEpoch = epoch;
    _accountNameAvailable = false;
    setupMetadataKnown = false;
    setupMetadata = null;
    notifyListeners();
    unawaited(accountAvatars.load());
    var loaded = false;
    try {
      await accountNames.load();
      loaded = true;
    } catch (_) {
      // The native store remains authoritative. Retry requires a fresh read.
    }
    VaultSetupMetadata? metadata;
    var metadataRead = false;
    try {
      metadata = await _setupMetadata?.load();
      metadataRead = _setupMetadata != null;
    } catch (_) {
      // Unknown metadata keeps conservative birthday guidance available.
    }
    if (_presentationRefreshEpoch == epoch) _presentationRefreshEpoch = null;
    if (_disposed ||
        !_active ||
        epoch != _accountNameEpoch ||
        stage != AppStage.shell ||
        !hasLockedVault) {
      return false;
    }
    _accountNameAvailable = loaded && !accountNames.busy;
    setupMetadata = metadata;
    setupMetadataKnown = metadataRead;
    notifyListeners();
    return loaded && !accountNames.busy;
  }

  void _invalidateAccountName({
    bool notify = false,
    bool preserveHomePresentation = false,
    bool preserveAvatarPresentation = false,
    bool preserveSettingsNamePresentation = false,
  }) {
    if (!preserveSettingsNamePresentation) {
      _settingsNamePresentation = null;
    } else if (_accountNameAvailable && !accountNames.busy) {
      _settingsNamePresentation = (
        name: accountNames.value,
        networkEpoch: signerNetworkState.epoch,
      );
    }
    accountAvatars.invalidate(preservePresentation: preserveAvatarPresentation);
    if (!preserveHomePresentation) _clearHomePresentation();
    ++_accountNameEpoch;
    _accountNameAvailable = false;
    setupMetadata = null;
    setupMetadataKnown = false;
    if (notify && !_disposed) notifyListeners();
  }

  void _retainHomePresentationForForegroundRefresh({
    required bool endsPassphraseContext,
  }) {
    if (stage != AppStage.shell || !hasLockedVault || !hasViewingContext) {
      return;
    }
    // Actual background ends a hidden wallet. Its public Home snapshot must
    // not imply that the old hidden identity remains selected on return.
    final returningToBase = endsPassphraseContext && hasPassphraseWallet;
    final retainedContext = returningToBase
        ? WalletContextKind.base
        : _walletContext;
    // Lifecycle and credential retirement can both arrive before the refresh.
    // Keep the verified snapshot rather than replacing it with the fallback
    // after the first notification has invalidated the live name.
    if (_foregroundPresentationRefresh &&
        _homePresentationContext == retainedContext &&
        _homePresentationName != null &&
        !_accountNameAvailable) {
      return;
    }
    _homePresentationContext = retainedContext;
    _homePresentationName = returningToBase
        ? _accountNameAvailable
              ? accountNames.value
              : AccountDisplayName.defaultAccount0
        : accountDisplayName;
    _foregroundPresentationRefresh = true;
    _homePresentationRefreshFailed = false;
  }

  void _completeHomePresentationRefresh() {
    if (!hasViewingContext || stage != AppStage.shell || !hasLockedVault) {
      _clearHomePresentation();
      return;
    }
    final sameContext = _homePresentationContext == _walletContext;
    if (hasPassphraseWallet || _accountNameAvailable) {
      _homePresentationName = accountDisplayName;
    } else if (!sameContext) {
      _homePresentationName = AccountDisplayName.defaultAccount0;
    }
    _homePresentationContext = _walletContext;
    _foregroundPresentationRefresh = false;
    _homePresentationRefreshFailed = false;
  }

  void _failHomePresentationRefresh() {
    _homePresentationContext = null;
    _homePresentationName = null;
    _foregroundPresentationRefresh = false;
    _homePresentationRefreshFailed = true;
  }

  void _clearHomePresentation() {
    _homePresentationContext = null;
    _homePresentationName = null;
    _foregroundPresentationRefresh = false;
    _homePresentationRefreshFailed = false;
  }

  void _accountNameMutationFailed() {
    _clearHomePresentation();
    _invalidateAccountName(notify: true);
  }

  Future<void> _refreshWalletContext() async {
    final epoch = ++_walletContextEpoch;
    var context = WalletContextKind.unavailable;
    try {
      context = await _passphrase.context();
    } catch (_) {
      // No base label or viewing action follows an unavailable native result.
    }
    if (!_disposed && epoch == _walletContextEpoch) {
      if (context != _walletContext || context != WalletContextKind.base) {
        _settingsNamePresentation = null;
        accountAvatars.invalidate();
      }
      _walletContext = context;
      if (_passphraseMessageContext != null &&
          _passphraseMessageContext != context) {
        passphraseMessage = null;
        _passphraseMessageContext = null;
      }
    }
  }

  Future<void> openPassphraseWallet() => _changePassphraseWallet(close: false);

  Future<void> closePassphraseWallet() => _changePassphraseWallet(close: true);

  Future<void> _changePassphraseWallet({required bool close}) async {
    if (!canManagePassphraseWallet || close != hasPassphraseWallet) return;
    if (requests.hasOwner) {
      await requests.close(terminal: true);
      if (!canManagePassphraseWallet || close != hasPassphraseWallet) return;
    }
    final lease = _beginOperation(PrivateOperationKind.passphrase);
    if (lease == null) return;
    final epoch = ++_passphraseEpoch;
    ++_walletContextEpoch;
    final id = newPrivateOperationId();
    _passphraseId = id;
    var readReturn = ProtectedReadReturn.notAttempted;

    _walletContext = WalletContextKind.unavailable;
    _settingsNamePresentation = null;
    accountAvatars.invalidate();
    passphraseMessage = null;
    _passphraseMessageContext = null;
    _newPrivateRoute();
    notifyListeners();
    try {
      if (_disposed || epoch != _passphraseEpoch || !_active) return;
      var opened = false;
      if (close) {
        await _passphrase.close(id);
      } else {
        final result = await NativeOutcome.capture(
          () => _passphrase.launch(id),
          operation: NativeOperation.passphrase,
        );
        readReturn = result.protectedReadReturn;
        opened = result.valueOrThrow == PassphraseOutcome.opened;
      }
      if (_disposed ||
          epoch != _passphraseEpoch ||
          !_credentialOperationIsCurrent(lease)) {
        return;
      }
      final contextEpoch = ++_walletContextEpoch;
      final selected = await _passphrase.context();
      if (_disposed ||
          epoch != _passphraseEpoch ||
          contextEpoch != _walletContextEpoch) {
        return;
      }
      if (selected == WalletContextKind.unavailable ||
          (!close && !opened && selected != WalletContextKind.base) ||
          (close && selected != WalletContextKind.base)) {
        throw const NativeFailure('invalid_passphrase_result');
      }
      _walletContext = selected;
      _passphraseMessageContext = selected;
      passphraseMessage = close
          ? AppMessage.passphraseClosed
          : opened
          ? selected == WalletContextKind.passphrase
                ? AppMessage.passphraseOpened
                : AppMessage.passphraseClosed
          : AppMessage.passphraseCancelled;
    } on NativeFailure catch (failure) {
      if (_disposed || epoch != _passphraseEpoch) return;
      if (failure is CustodyFault) _ownCustodyFault ??= failure;
      if (failure.code == 'vault_storage') _setupCleanupFault = true;
      if (!NativeFailureInfo(failure).terminalFor(NativeOperation.passphrase) &&
          failure.code != 'passphrase_not_supported') {
        _setupCleanupFault = true;
        if (close) {
          // A repeated global close could target a replacement context.
          _setupCleanupFault = true;
        } else {
          try {
            await _passphrase.cancel(id);
          } catch (_) {
            _setupCleanupFault = true;
          }
        }
      }
      if (_disposed || epoch != _passphraseEpoch) return;
      passphraseMessage = switch (failure.code) {
        'vault_denied' => AppMessage.passphraseAuthenticationCancelled,
        'vault_expired' => AppMessage.passphraseExpired,
        'passphrase_not_supported' ||
        'vault_unavailable' => AppMessage.passphraseUnavailable,
        _ => AppMessage.walletChangeFailed,
      };
    } catch (_) {
      if (_disposed || epoch != _passphraseEpoch) return;
      _setupCleanupFault = true;
      if (!close) {
        try {
          await _passphrase.cancel(id);
        } catch (_) {
          _setupCleanupFault = true;
        }
      } else {
        _setupCleanupFault = true;
      }
      passphraseMessage = AppMessage.walletChangeFailed;
    } finally {
      if (!_disposed && epoch == _passphraseEpoch) {
        _passphraseId = null;
        while (!_disposed && epoch == _passphraseEpoch && !_active) {
          _resume ??= Completer<void>();
          await _resume!.future;
        }
        if (!_disposed && epoch == _passphraseEpoch) {
          _settleOperation(lease, PrivateCloseOutcome.released);
          _blockAfterCleanup();
          if (stage == AppStage.shell && readReturn.requiresObservation) {
            await _requestInventory(_InventoryReason.protectedReadReturn);
          }
          if (!_disposed) notifyListeners();
        }
      }
    }
  }

  Future<void> launchRecovery(RecoveryMode mode) => _launchRecovery(
    mode,
    restoreRouteEpoch: mode == RecoveryMode.restore && _restoreEntryRoute
        ? _navigationEpoch
        : null,
  );

  Future<void> _launchRecovery(
    RecoveryMode mode, {
    int? restoreEntryIntent,
    int? restoreRouteEpoch,
  }) async {
    if (!canAttemptRecovery) return;
    final profile = selectedProfile!;
    final guardedRestoreEpoch = restoreEntryIntent ?? restoreRouteEpoch;
    if (guardedRestoreEpoch != null) {
      if (!(restoreEntryIntent == null
              ? _isLiveRestoreRoute(guardedRestoreEpoch)
              : _isLiveRestoreEntry(restoreEntryIntent)) ||
          selectedProfile != profile ||
          !recoveryProfiles.contains(profile)) {
        return;
      }
      _restoreEntryIntent = null;
      _restoreEntryRoute = false;
    }
    final lease = _beginOperation(PrivateOperationKind.recovery);
    if (lease == null) return;
    _newPrivateRoute();
    final attemptEpoch = _navigationEpoch;
    final returnsToWelcomeOnCancel = guardedRestoreEpoch != null;
    _invalidateAccountName();

    recoveryMessage = null;
    notifyListeners();
    RecoveryOutcome? outcome;
    NativeFailure? presentationFailure;
    try {
      if (_disposed || !_active) return;
      outcome = await _recovery.launch(mode, profile);
      final closedWithoutSaving =
          outcome == RecoveryOutcome.cancelled ||
          outcome == RecoveryOutcome.cancelledAfterBackupExhaustion;
      // A full-screen native presenter can hide the Flutter host while owning
      // its foreground checks. Preserve its exact, drained no-save result;
      // a retired credential context still cannot publish setup completion.
      if (_disposed ||
          !_privateOwner.owns(lease) ||
          (!closedWithoutSaving && !_credentialOperationIsCurrent(lease))) {
        outcome = null;
        return;
      }
      if (outcome == RecoveryOutcome.completed) {
        _expectedCreatedProfile = profile;
      } else if (outcome == RecoveryOutcome.capacityReached) {
        recoveryMessage = null;
        _dispatch(AppEvent.walletCapacityReached);
      } else if (outcome == RecoveryOutcome.cancelledAfterBackupExhaustion) {
        recoveryMessage = null;
      } else {
        recoveryMessage = AppMessage.setupCancelled;
      }
    } on NativeFailure catch (failure) {
      if (_recoveryPresentationFailureCodes.contains(failure.code)) {
        presentationFailure = failure;
      }
      if (failure.code == 'vault_storage') _setupCleanupFault = true;
      if (!_disposed) {
        recoveryMessage = switch (failure.code) {
          'vault_expired' => AppMessage.setupExpired,
          'vault_denied' => AppMessage.setupDenied,
          'vault_inactive' => AppMessage.setupInterrupted,
          'vault_recovery_interrupted' => AppMessage.recoveryInterrupted,
          'vault_screen_capture_active' =>
            AppMessage.recoveryScreenCaptureActive,
          'vault_recovery_screenshot_exposure' =>
            mode == RecoveryMode.restore
                ? AppMessage.recoveryScreenshotExposure
                : AppMessage.recoveryScreenshotDiscarded,
          'vault_storage' => AppMessage.setupCleanupUncertain,
          _ => AppMessage.setupIncomplete,
        };
      }
    } catch (_) {
      if (!_disposed) {
        recoveryMessage = AppMessage.setupIncomplete;
      }
    } finally {
      while (!_disposed && !_active) {
        _resume ??= Completer<void>();
        await _resume!.future;
      }
      _settleOperation(lease, PrivateCloseOutcome.released);
      final completedInventoryBeforeReturn = _completedInventorySerial;
      if (!_disposed) {
        await _requestInventory(_InventoryReason.protectedReadReturn);
        if (!_active) {
          final waiting = _beginOperation(PrivateOperationKind.recovery);
          _resume ??= Completer<void>();
          await _resume!.future;
          _settleOperation(waiting, PrivateCloseOutcome.released);
          if (!_disposed) {
            await _requestInventory(_InventoryReason.protectedReadReturn);
          }
        }
      }
      if (!_disposed) {
        final sameAttempt = attemptEpoch == _navigationEpoch;
        if (((returnsToWelcomeOnCancel &&
                    (outcome == RecoveryOutcome.cancelled ||
                        presentationFailure != null)) ||
                outcome == RecoveryOutcome.cancelledAfterBackupExhaustion) &&
            sameAttempt) {
          if (!_setupCleanupFault &&
              custodyFault == null &&
              _inventoryFailure == null &&
              _canSetUpObservedStore) {
            selectedProfile = null;
            if (outcome == RecoveryOutcome.cancelled ||
                outcome == RecoveryOutcome.cancelledAfterBackupExhaustion) {
              recoveryMessage = null;
            }
            _dispatch(AppEvent.setupCancelled);
          } else {
            _dispatch(AppEvent.storageFault);
          }
        } else if (sameAttempt &&
            const {
              RecoveryMode.create,
              RecoveryMode.createDice,
            }.contains(mode) &&
            presentationFailure?.code == 'vault_recovery_interrupted' &&
            _completedInventorySerial > completedInventoryBeforeReturn &&
            !_setupCleanupFault &&
            custodyFault == null &&
            _inventoryFailure == null &&
            inventory?.state == VaultState.empty) {
          selectedProfile = null;
          _dispatch(AppEvent.setupCancelled);
        }

        notifyListeners();
      }
    }
  }

  void openPhraseView() {
    if (!canViewRecoveryWords || stage == AppStage.phraseView) return;
    if (requests.hasOwner) {
      unawaited(_retireSigningOwnerThen(openPhraseView));
      return;
    }
    _phraseOrigin = stage;
    _newPrivateRoute();
    phraseAcknowledged = false;
    phraseMessage = null;
    _phraseAttemptFailure = null;
    _dispatch(AppEvent.openPhrase);
    notifyListeners();
  }

  void acknowledgePhrase(bool value) {
    if (busy || stage != AppStage.phraseView) return;
    phraseAcknowledged = value;
    notifyListeners();
  }

  Future<void> launchPhraseView() async {
    if (!canViewRecoveryWords ||
        !phraseAcknowledged ||
        stage != AppStage.phraseView) {
      return;
    }
    final lease = _beginOperation(PrivateOperationKind.phrase);
    if (lease == null) return;
    final epoch = ++_phraseEpoch;
    final id = newPrivateOperationId();
    _phraseAttemptFailure = null;
    final read = _PrivateRead(id, lease);
    _phraseRead = read;
    _phraseId = id;
    var closedNormally = false;

    phraseAcknowledged = false;
    phraseMessage = null;
    _consumeSetupCompletedMessage();
    notifyListeners();
    try {
      if (_disposed || !_active || epoch != _phraseEpoch) return;
      read.readReturn = ProtectedReadReturn.pending;
      final result = await NativeOutcome.capture(
        () => _phrase.launch(id),
        operation: NativeOperation.phrase,
      );
      read.readReturn = result.protectedReadReturn;
      final outcome = result.valueOrThrow;
      if (_disposed ||
          epoch != _phraseEpoch ||
          !_credentialOperationIsCurrent(lease)) {
        return;
      }
      _phraseAttemptFailure = null;
      closedNormally = outcome == PhraseOutcome.closed;
      phraseMessage = outcome == PhraseOutcome.closed
          ? AppMessage.phraseHidden
          : AppMessage.phraseCancelled;
    } on NativeFailure catch (failure) {
      if (_disposed || epoch != _phraseEpoch) {
        if (failure is CustodyFault) {
          await _latePrivateFault(read, failure, phrase: true);
        }
        return;
      }
      if (NativeFailureInfo(failure).deferred) {
        phraseMessage = null;
        return;
      }
      _phraseAttemptFailure = failure;
      if (failure is CustodyFault) _ownCustodyFault ??= failure;
      if (failure.code == 'vault_storage') _setupCleanupFault = true;
      if (!NativeFailureInfo(failure).terminalFor(NativeOperation.phrase) &&
          !_phrasePresentationFailureCodes.contains(failure.code) &&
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
          ? AppMessage.custodyCleanupUncertain
          : switch (NativeFailureInfo(failure).kind) {
              NativeFailureKind.cancelled => AppMessage.phraseCancelled,
              NativeFailureKind.denied => AppMessage.phraseDenied,
              NativeFailureKind.expired => AppMessage.phraseExpired,
              NativeFailureKind.authenticationFailed =>
                AppMessage.authenticationFailed,
              NativeFailureKind.authenticationLocked =>
                AppMessage.authenticationLocked,
              NativeFailureKind.authenticationTimeout =>
                AppMessage.authenticationTimeout,
              NativeFailureKind.authenticationUnavailable =>
                AppMessage.authenticationUnavailable,
              _ => switch (failure.code) {
                'vault_phrase_interrupted' => AppMessage.phraseInterrupted,
                'vault_screen_capture_active' =>
                  AppMessage.recoveryScreenCaptureActive,
                'vault_recovery_screenshot_exposure' =>
                  AppMessage.phraseScreenshotExposure,
                'vault_unavailable' ||
                'phrase_not_supported' => AppMessage.phraseUnavailable,
                _ => AppMessage.phraseIncompleteActive,
              },
            };
      if (!_setupCleanupFault &&
          failure.code == 'vault_recovery_screenshot_exposure') {
        recoveryMessage = AppMessage.phraseScreenshotExposure;
      }
    } catch (_) {
      var uncertain = false;
      try {
        await _phrase.cancel(id);
      } catch (_) {
        uncertain = true;
      }
      if (_disposed || epoch != _phraseEpoch) return;
      _phraseAttemptFailure = const NativeFailure('phrase_unavailable');
      if (uncertain) _setupCleanupFault = true;
      phraseMessage = AppMessage.phraseIncompleteStorage;
    } finally {
      if (!_disposed && epoch == _phraseEpoch) {
        _phraseId = null;
        while (!_disposed && epoch == _phraseEpoch && !_active) {
          _resume ??= Completer<void>();
          await _resume!.future;
        }
        if (!_disposed && epoch == _phraseEpoch) {
          _settleOperation(lease, PrivateCloseOutcome.released);
          _blockAfterCleanup();
          if (read.readReturn == ProtectedReadReturn.returned) {
            await _requestInventory(_InventoryReason.protectedReadReturn);
          }
          if (closedNormally &&
              !_disposed &&
              _active &&
              epoch == _phraseEpoch &&
              stage == AppStage.phraseView) {
            await closePhraseView();
          }
          notifyListeners();
        }
      }
    }
  }

  Future<void> closePhraseView() {
    if (_phraseClosing) return _phraseCleanup ?? Future<void>.value();
    if (_disposed || stage != AppStage.phraseView) return Future<void>.value();
    final lease = _privateOwner.isKind(PrivateOperationKind.phrase)
        ? _privateOwner.current
        : null;
    if (lease != null) _privateOwner.close(lease);
    final route = _state.stamp;
    final done = Completer<void>();
    _phraseCleanup = done.future;
    final epoch = ++_phraseEpoch;

    phraseAcknowledged = false;
    final id = _phraseId;
    final read = _phraseRead?.id == id && id != null ? _phraseRead : null;
    _phraseRead = read;
    if (read != null) {
      read.cleanup = done.future;
      read.cleanupEpoch = epoch;
      read.cleanupRoute = _privateRouteEpoch;
    }
    notifyListeners();
    unawaited(() async {
      try {
        if (id != null) await _phrase.cancel(id);
      } catch (_) {
        _setupCleanupFault = true;
      }
      if (!_disposed && epoch == _phraseEpoch) {
        _phraseId = null;
        _phraseAttemptFailure = null;
        _settleOperation(lease, PrivateCloseOutcome.released);
        _dispatch(
          _phraseOrigin == AppStage.storageBlocked
              ? AppEvent.storageFault
              : AppEvent.closePhrase,
          from: route,
        );
        _blockAfterCleanup();
        if (_setupCleanupFault) {
          recoveryMessage = AppMessage.custodyCleanupUncertain;
        }
        notifyListeners();
      }
      if (!_disposed &&
          epoch == _phraseEpoch &&
          id != null &&
          read?.readReturn.requiresObservation == true) {
        await _requestInventory(_InventoryReason.protectedReadReturn);
      }
      done.complete();
    }());
    return done.future;
  }

  void openAccountReveal() {
    if (busy ||
        !hasLockedVault ||
        !hasViewingContext ||
        stage != AppStage.shell ||
        _setupCleanupFault) {
      return;
    }
    if (requests.hasOwner) {
      unawaited(_retireSigningOwnerThen(openAccountReveal));
      return;
    }
    _newPrivateRoute();
    accountAcknowledged = false;
    accountMessage = null;
    _dispatch(AppEvent.openAccount);
    notifyListeners();
  }

  bool get _cameraPermissionOwnsPresentation =>
      PlatformPrivacyEvents.instance.hasCameraPermissionTicket &&
      _privateOwner.current != null &&
      _privateOwner.current!.phase != PrivateOperationPhase.closing &&
      (unified.phase == UnifiedScanPhase.permission ||
          requests.phase == RequestPhase.permission ||
          addresses.phase == AddressPhase.permission);

  bool get _nativeModalOwnsPresentation =>
      _inventoryAuthenticating ||
      // Native ticket retirement remains authoritative for actual stop/leave/lock.
      // A permission dialog alone must not erase the current wallet in Dart.
      _cameraPermissionOwnsPresentation ||
      const {
        PrivateOperationKind.recovery,
        PrivateOperationKind.phrase,
        PrivateOperationKind.passphrase,
        PrivateOperationKind.retirement,
        PrivateOperationKind.passcodeChange,
      }.contains(_privateOwner.current?.kind);

  void _retireWalletForBackground() {
    if (_disposed || _restartAfterBackground) return;
    _retirementAttempt?.backgrounded = true;
    _retireCredentialContext();
    if (stage == AppStage.accountReveal) unawaited(closeAccountReveal());
    if (stage == AppStage.phraseView) unawaited(closePhraseView());
    unawaited(requests.close(terminal: true));
    unawaited(addresses.close());
    unawaited(unified.close());
    final removedTerminal = stage == AppStage.walletRemoved;
    _retireWalletPresentation();
    _walletLockPending = !removedTerminal;
    _restartAfterBackground = true;
    if (!removedTerminal) _dispatch(AppEvent.walletEntryClosed);
    notifyListeners();
  }

  void onLifecycle(AppLifecycleState state) {
    final cameraPermissionCover = _cameraPermissionOwnsPresentation;
    qrAutoClose.onLifecycle(state);
    unified.onLifecycle(state, preservePermissionPrompt: cameraPermissionCover);
    requests.onLifecycle(
      state,
      preservePermissionPrompt: cameraPermissionCover,
    );
    addresses.onLifecycle(
      state,
      preservePermissionPrompt: cameraPermissionCover,
    );
    if (const {
      AppLifecycleState.hidden,
      AppLifecycleState.paused,
      AppLifecycleState.detached,
    }.contains(state)) {
      final credentialPause =
          _hasEntryCredentialHandoff ||
          (networkBusy && (_networkCredentialWindow?.preserves ?? false)) ||
          qrAutoClose.hasLaunchedCredentialHandoff ||
          requests.hasLaunchedCredentialHandoff ||
          (_nativeCredentialWindow?.preserves == true &&
              _nativeCredentialOwner != null &&
              _nativeCredentialOwner!.phase != PrivateOperationPhase.closing &&
              _credentialOperationIsCurrent(_nativeCredentialOwner!));
      final nativeModalCover =
          (cameraPermissionCover || _nativeModalOwnsPresentation) &&
          state != AppLifecycleState.detached;
      final actualBackground =
          !nativeModalCover &&
          (!credentialPause || !_consumeCredentialPause(state));
      if (!actualBackground) {
        _retainHomePresentationForForegroundRefresh(
          endsPassphraseContext: false,
        );
      }
      _backgrounded |= actualBackground;
      _invalidateAccountName(
        preserveHomePresentation: !actualBackground,
        preserveAvatarPresentation:
            credentialPause &&
            !actualBackground &&
            _walletContext == WalletContextKind.base &&
            !passphraseBusy &&
            !recoveryBusy &&
            _retirementAttempt == null &&
            custodyFault == null &&
            !_setupCleanupFault,
        preserveSettingsNamePresentation:
            credentialPause &&
            !actualBackground &&
            stage == AppStage.shell &&
            _walletContext == WalletContextKind.base &&
            !networkBusy &&
            !inventoryBusy &&
            !accountNames.busy &&
            !passphraseBusy &&
            !recoveryBusy &&
            _retirementAttempt == null &&
            custodyFault == null &&
            !_setupCleanupFault,
      );
      if (actualBackground) _retireWalletForBackground();
      if (!nativeModalCover &&
          _inventoryAuthenticating &&
          (state == AppLifecycleState.detached ||
              !_hasEntryCredentialHandoff)) {
        ++_inventoryEpoch;
        inventoryBusy = false;
      }
    }
    if (state == AppLifecycleState.resumed && _restartAfterBackground) {
      _dispatch(AppEvent.walletEntryClosed);
      _coldEntryAttempted = false;
      _restartAfterBackground = false;
    }
    if (state == AppLifecycleState.resumed && _backgrounded) {
      _pendingInventory ??= (
        reason: _InventoryReason.foreground,
        authenticate: false,
      );
      _backgrounded = false;
      // A credential sheet is only inactive. Its native removal must finish
      // before Dart reconciles anything; cancel is reserved for real background.
      if (_retirementAttempt case final attempt? when attempt.receipt == null) {
        unawaited(_queryRetirement(attempt));
      }
    }
    setActive(state == AppLifecycleState.resumed);
    if ((const {
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.detached,
        }.contains(state)) &&
        stage == AppStage.requestReview &&
        !cameraPermissionCover &&
        !requests.hasLaunchedCredentialHandoff) {
      unawaited(closeRequestReview());
    }
  }

  PreparedUnifiedSelection _prepareUnifiedSelection(
    UnifiedScanSelection selection,
  ) {
    final lease = _privateOwner.current;
    final route = _state.stamp;
    if (_disposed ||
        stage != AppStage.unifiedScan ||
        lease == null ||
        lease.kind != PrivateOperationKind.unifiedScan ||
        lease.phase != PrivateOperationPhase.nativeOwned ||
        !_privateOwner.owns(lease)) {
      throw const NativeFailure('invalid_unified_scan_selection');
    }

    void transfer(AppEvent event, PrivateOperationKind kind) {
      if (_disposed ||
          _state.stamp != route ||
          stage != AppStage.unifiedScan ||
          !_privateOwner.owns(lease) ||
          lease.kind != PrivateOperationKind.unifiedScan ||
          lease.phase != PrivateOperationPhase.nativeOwned) {
        throw const NativeFailure('invalid_unified_scan_selection');
      }
      if (!_privateOwner.transferUnified(lease, kind) ||
          !_dispatch(event, from: route)) {
        throw const NativeFailure('invalid_unified_scan_selection');
      }
    }

    return switch (selection) {
      UnifiedRequestSelection(
        :final session,
        :final requestState,
        :final progress,
      ) =>
        () {
          final adoption = requests.prepareUnifiedSelection(
            session,
            requestState,
            progress,
            confirmPresentation: () =>
                unified.acknowledgeSelectedPresentation(selection),
          );
          return _PreparedAppUnifiedSelection(
            selectedHandle: session.handle,
            acceptsSelectedState: () =>
                requests.acceptsUnifiedSelectedState(adoption),
            selectedStateEpoch: () =>
                requests.unifiedSelectedStateEpoch(adoption),
            preserveSelectedTerminalCause: (state) =>
                requests.preserveUnifiedSelectedTerminalCause(adoption, state),
            applySelectedState: (state) =>
                requests.applyUnifiedSelectedState(adoption, state),
            commit: (maximumLifetime) {
              final preparedCommit = requests.prepareUnifiedSelectionCommit(
                adoption,
                maximumLifetime,
              );
              transfer(
                AppEvent.selectUnifiedRequest,
                PrivateOperationKind.request,
              );
              requests.commitUnifiedSelection(preparedCommit);
              notifyListeners();
            },
            cleanup: (failure) =>
                requests.closeUnifiedSelection(adoption, failure: failure),
          );
        }(),
      UnifiedAddressSelection(:final session) => () {
        final adoption = addresses.prepareUnifiedSelection(
          session,
          confirmPresentation: () =>
              unified.acknowledgeSelectedPresentation(selection),
        );
        return _PreparedAppUnifiedSelection(
          selectedHandle: session.handle,
          acceptsSelectedState: () => false,
          selectedStateEpoch: () => 0,
          preserveSelectedTerminalCause: (_) =>
              throw const NativeFailure('invalid_unified_scan_selection'),
          applySelectedState: (_) =>
              throw const NativeFailure('invalid_unified_scan_selection'),
          commit: (maximumLifetime) {
            final preparedCommit = addresses.prepareUnifiedSelectionCommit(
              adoption,
              maximumLifetime,
            );
            transfer(
              AppEvent.selectUnifiedAddress,
              PrivateOperationKind.address,
            );
            addresses.commitUnifiedSelection(preparedCommit);
            notifyListeners();
          },
          cleanup: (_) => addresses.closePresentation(),
        );
      }(),
    };
  }

  Future<void> openUnifiedScan({
    UnifiedScanPurpose purpose = UnifiedScanPurpose.any,
  }) async {
    if (busy ||
        !hasLockedVault ||
        !hasViewingContext ||
        stage != AppStage.shell ||
        _setupCleanupFault ||
        requests.hasOwner ||
        addresses.hasOwner ||
        !unified.canStart) {
      return;
    }
    final lease = _beginOperation(PrivateOperationKind.unifiedScan);
    if (lease == null) return;
    if (purpose == UnifiedScanPurpose.any &&
        recoveryMessage == AppMessage.responseHiddenCheckWallet) {
      recoveryMessage = null;
    }
    _clearUnifiedScanFailure();
    _newPrivateRoute();
    _dispatch(AppEvent.openUnifiedScan);
    notifyListeners();
    await unified.start(purpose: purpose);
  }

  Future<void> closeUnifiedScan() async {
    if (stage != AppStage.unifiedScan) return;
    final route = _state.stamp;
    final lease = _privateOwner.current;
    if (lease != null) _privateOwner.close(lease);
    final epoch = ++_navigationEpoch;
    final outcome = await unified.closePresentation();
    if (_privateOwner.owns(lease)) _settleOperation(lease, outcome);
    if (_disposed || epoch != _navigationEpoch) return;
    if (outcome == PrivateCloseOutcome.failed) {
      _setupCleanupFault = true;
      recoveryMessage = AppMessage.unifiedScanCleanup;
      _dispatch(AppEvent.storageFault);
    } else {
      _dispatch(AppEvent.closeUnifiedScan, from: route);
    }
    notifyListeners();
  }

  Future<void> openRequestReview() async {
    if (busy ||
        !hasLockedVault ||
        !hasViewingContext ||
        stage != AppStage.shell ||
        _setupCleanupFault ||
        !requests.canStart) {
      return;
    }
    final lease = _beginOperation(PrivateOperationKind.request);
    if (lease == null) return;
    _newPrivateRoute();
    _dispatch(AppEvent.openRequest);
    notifyListeners();
    await requests.start();
  }

  Future<void> hideRequestResponse({bool completedNormally = true}) async {
    if (_disposed || stage != AppStage.requestReview) return;
    final route = _state.stamp;
    final lease = _privateOwner.current;
    if (lease != null) _privateOwner.close(lease);
    final epoch = ++_navigationEpoch;
    final outcome = await requests.finishResponsePresentation(
      completedNormally: completedNormally,
    );
    _settleOperation(lease, outcome);
    if (_disposed || epoch != _navigationEpoch) return;
    if (outcome == PrivateCloseOutcome.failed) {
      _setupCleanupFault |= requests.hasCleanupFault;
      recoveryMessage = AppMessage.sharedRequestCleanup;
      _dispatch(AppEvent.storageFault);
    } else {
      _dispatch(AppEvent.closeRequest, from: route);
    }
    notifyListeners();
    await _drainInventory();
  }

  Future<void> completeRequestResponse() async {
    if (!requests.responseHasNextRound) {
      await hideRequestResponse();
      if (!_disposed && stage == AppStage.shell) {
        // Done conceals the QR but cannot prove the wallet app accepted it.
        recoveryMessage = AppMessage.responseHiddenCheckWallet;
        notifyListeners();
      }
      return;
    }
    if (_disposed || stage != AppStage.requestReview) return;
    final route = _state.stamp;
    await requests.hideResponse(completedNormally: true);
    if (_disposed ||
        _state.stamp != route ||
        stage != AppStage.requestReview ||
        requests.hasCleanupFault ||
        !requests.hasOwner) {
      return;
    }
    await requests.start();
  }

  Future<void> redisplayRequestResponse() async {
    if (busy ||
        !hasLockedVault ||
        !hasViewingContext ||
        stage != AppStage.requestReview ||
        _setupCleanupFault ||
        !requests.canRedisplayResponse) {
      return;
    }
    await requests.redisplayResponse();
  }

  void openAddressCheck() {
    if (busy ||
        !hasLockedVault ||
        !hasViewingContext ||
        stage != AppStage.shell ||
        _setupCleanupFault ||
        addresses.hasOwner) {
      return;
    }
    if (requests.hasOwner) {
      unawaited(_retireSigningOwnerThen(openAddressCheck));
      return;
    }
    final lease = _beginOperation(PrivateOperationKind.address);
    if (lease == null) return;
    _newPrivateRoute();
    _dispatch(AppEvent.openAddress);
    notifyListeners();
  }

  Future<void> closeAddressCheck() async {
    if (stage != AppStage.addressCheck) return;
    final route = _state.stamp;
    final lease = _privateOwner.current;
    if (lease != null) _privateOwner.close(lease);
    final epoch = ++_navigationEpoch;
    final outcome = await addresses.closePresentation();
    _settleOperation(lease, outcome);
    if (_disposed || epoch != _navigationEpoch) return;
    if (outcome == PrivateCloseOutcome.failed) {
      _setupCleanupFault |= addresses.hasCleanupFault;
      recoveryMessage = AppMessage.addressCleanup;
      _dispatch(AppEvent.storageFault);
    } else {
      _dispatch(AppEvent.closeAddress, from: route);
    }
    notifyListeners();
    await _drainInventory();
  }

  Future<void> closeRequestReview() async {
    if (stage != AppStage.requestReview) return;
    final route = _state.stamp;
    final lease = _privateOwner.current;
    if (lease != null) _privateOwner.close(lease);
    final epoch = ++_navigationEpoch;
    final outcome = await requests.closePresentation(terminal: true);
    _settleOperation(lease, outcome);
    if (_disposed || epoch != _navigationEpoch) return;
    if (outcome == PrivateCloseOutcome.failed) {
      _setupCleanupFault |= requests.hasCleanupFault;
      recoveryMessage = AppMessage.sharedRequestCleanup;
      _dispatch(AppEvent.storageFault);
    } else {
      _dispatch(AppEvent.closeRequest, from: route);
    }
    notifyListeners();
    await _drainInventory();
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
        !hasViewingContext ||
        !accountAcknowledged ||
        stage != AppStage.accountReveal ||
        accountDisplay != null ||
        _setupCleanupFault) {
      return;
    }
    final lease = _beginOperation(PrivateOperationKind.account);
    if (lease == null) return;
    final epoch = ++_accountEpoch;
    final id = newPrivateOperationId();
    final admittedAt = _accountNow();
    final read = _PrivateRead(id, lease);
    _accountRead = read;
    _accountId = id;

    accountMessage = null;
    _consumeSetupCompletedMessage();
    notifyListeners();
    try {
      if (_disposed || epoch != _accountEpoch || !_active) return;
      final result = await NativeOutcome.capture(
        () => _account.reveal(id),
        operation: NativeOperation.account,
      );
      final display = result.valueOrThrow;
      if (_disposed ||
          epoch != _accountEpoch ||
          stage != AppStage.accountReveal) {
        display.close();
        return;
      }
      final deadline = switch (display.lifetime) {
        TimedQrLifetime(:final remaining) =>
          (_accountNow() + remaining) <
                  (admittedAt + const Duration(seconds: 120))
              ? _accountNow() + remaining
              : admittedAt + const Duration(seconds: 120),
        UntimedQrLifetime() => null,
      };
      if (display.lifetime is TimedQrLifetime) {
        _accountTimeout = Timer(
          deadline! - _accountNow(),
          () => unawaited(
            closeAccountReveal(
              returnHome: false,
              message: _accountExpiredMessage,
            ),
          ),
        );
      }
      _pendingAccountDisplay = display;
      // Keep a completed viewing disclosure hidden while the scene is inactive,
      // without extending the original account presentation window.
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
      if (deadline != null && _accountNow() >= deadline) {
        display.close();
        await closeAccountReveal(
          returnHome: false,
          message: _accountExpiredMessage,
        );
        return;
      }
      accountDisplay = display;
      _accountDisplayDeadline = deadline;
    } on NativeFailure catch (failure) {
      if (!_disposed && epoch == _accountEpoch) {
        if (NativeFailureInfo(failure).deferred) {
          accountMessage = null;
          return;
        }
        if (failure is CustodyFault) _ownCustodyFault ??= failure;
        if (failure.code == 'vault_storage') _setupCleanupFault = true;
        accountMessage = switch (failure.code) {
          'vault_expired' => _accountExpiredMessage,
          'vault_denied' || 'vault_cancelled' => AppMessage.accountQrCancelled,
          'vault_storage' => AppMessage.custodyCleanupUncertain,
          _ => AppMessage.accountRevealStorage,
        };
      } else if (failure is CustodyFault) {
        await _latePrivateFault(read, failure, phrase: false);
      }
    } catch (_) {
      if (!_disposed && epoch == _accountEpoch) {
        accountMessage = AppMessage.accountRevealActive;
      }
    } finally {
      if (!_disposed && epoch == _accountEpoch) {
        if (accountDisplay == null) {
          await closeAccountReveal(returnHome: false, message: accountMessage);
        } else {
          notifyListeners();
        }
      }
    }
  }

  Future<void> closeAccountReveal({
    bool returnHome = true,
    AppMessage? message,
  }) {
    if (_accountClosing) {
      _accountReturnHomeAfterCleanup |= returnHome;
      if (message != null) accountMessage = message;
      return _accountCleanup ?? Future<void>.value();
    }
    if (stage != AppStage.accountReveal && _accountId == null) {
      return Future<void>.value();
    }
    final lease = _privateOwner.isKind(PrivateOperationKind.account)
        ? _privateOwner.current
        : null;
    if (lease != null) _privateOwner.close(lease);
    final route = _state.stamp;
    _accountReturnHomeAfterCleanup = returnHome;
    final done = Completer<void>();
    _accountCleanup = done.future;
    final id = _accountId;
    // Closing an already hidden page is public navigation, not a replacement
    // protected read. Keep its last retired reply eligible for fault handling.
    final epoch = id == null ? _accountEpoch : ++_accountEpoch;
    final read = _accountRead?.id == id && id != null ? _accountRead : null;
    if (id != null) _accountRead = read;
    if (read != null) {
      read.cleanup = done.future;
      read.cleanupEpoch = epoch;
      read.cleanupRoute = _privateRouteEpoch;
    }
    _accountId = null;
    _accountTimeout?.cancel();
    _accountTimeout = null;
    _accountDisplayDeadline = null;
    accountDisplay?.close();
    accountDisplay = null;
    _pendingAccountDisplay?.close();
    _pendingAccountDisplay = null;
    _resume?.complete();
    _resume = null;
    accountAcknowledged = false;
    accountMessage = message;

    if (!_disposed) notifyListeners();
    unawaited(() async {
      try {
        if (id != null) {
          await _waitForHiddenFrame();
          await _account.cancel(id);
        }
      } catch (_) {
        _setupCleanupFault = true;
      }
      _settleOperation(lease, PrivateCloseOutcome.released);
      if (!_disposed && epoch == _accountEpoch) {
        if (_accountReturnHomeAfterCleanup) {
          if (accountMessage == AppMessage.accountQrPresentationFailed) {
            recoveryMessage = accountMessage;
          }
          _dispatch(AppEvent.closeAccount, from: route);
        }
        _blockAfterCleanup();
        if (_setupCleanupFault) {
          recoveryMessage = AppMessage.custodyCleanupUncertain;
        }
        notifyListeners();
      }
      done.complete();
    }());
    return done.future;
  }

  void accountPresentationShown(String id, AccountDisplay display) {
    if (_disposed ||
        stage != AppStage.accountReveal ||
        _accountId != id ||
        !identical(accountDisplay, display)) {
      return;
    }
    var changed = false;
    if (connectionIntroductionPending) {
      connectionIntroductionPending = false;
      changed = true;
    }
    if (recoveryMessage == AppMessage.accountQrPresentationFailed) {
      recoveryMessage = null;
      changed = true;
    }
    if (changed) notifyListeners();
  }

  bool get _retirementCleanupSafe =>
      !_setupCleanupFault &&
      !requests.hasCleanupFault &&
      !addresses.hasCleanupFault;
  bool get _hasRetirableStorage =>
      _establishedProfile != null ||
      _expectedCreatedProfile != null ||
      custodyFault != null ||
      (inventory != null && inventory!.state != VaultState.empty);
  bool get canOpenRetirement =>
      _walletEntryState == WalletEntryState.opened &&
      !hasPassphraseWallet &&
      !_disposed &&
      _active &&
      !busy &&
      !_privateWork &&
      _retirementCleanupSafe &&
      _hasRetirableStorage &&
      !(stage == AppStage.recoveryGuide &&
          recoveryTopic == RecoveryTopic.unlockHelp) &&
      const {
        AppStage.shell,
        AppStage.storageBlocked,
        AppStage.recoveryGuide,
      }.contains(stage);
  bool get canLaunchRetirement =>
      _walletEntryState == WalletEntryState.opened &&
      !hasPassphraseWallet &&
      !_disposed &&
      _active &&
      !busy &&
      !_privateWork &&
      _retirementCleanupSafe &&
      _hasRetirableStorage &&
      stage == AppStage.retirement;
  bool get canCheckRetirement =>
      !_disposed &&
      _active &&
      !retirementBusy &&
      stage == AppStage.retirement &&
      _retirementAttempt != null &&
      _retirementCleanupSafe;

  void openRetirement() {
    if (!canOpenRetirement) return;
    if (requests.hasOwner) {
      unawaited(_retireSigningOwnerThen(openRetirement));
      return;
    }
    if (stage == AppStage.recoveryGuide &&
        _guideOrigin == AppStage.retirement) {
      unawaited(closeRecoveryGuide());
      return;
    }
    _retirementOrigin = stage;
    ++_navigationEpoch;
    ++_inventoryEpoch;
    _invalidateAccountName();
    // Public intent and cancellation must preserve eligible late custody faults.
    // Their generations change only after verified removal and a fresh empty read.
    retirementMessage = null;
    _dispatch(AppEvent.openRetirement);
    notifyListeners();
  }

  Future<void> launchRetirement() {
    if (_retirementAttempt case final attempt?) {
      return attempt.task ?? Future<void>.value();
    }
    if (!canLaunchRetirement) return Future<void>.value();
    final lease = _beginOperation(PrivateOperationKind.retirement);
    if (lease == null) return Future<void>.value();
    final attempt = _RetirementAttempt(newPrivateOperationId());
    _retirementDiagnostic = null;
    _retirementAttempt = attempt;
    final task = _awaitRetirement(attempt);
    unawaited(() async {
      try {
        _recordRetirement(attempt, await _retirement.launch(attempt.id));
      } catch (error) {
        _retainRetirementFailure(attempt, error);
        await _queryRetirement(attempt);
      }
    }());
    return task;
  }

  void _retainRetirementFailure(_RetirementAttempt attempt, Object error) {
    if (!_disposed &&
        identical(_retirementAttempt, attempt) &&
        error is NativeFailure &&
        error.code == 'vault_cancelled' &&
        error.retirementDiagnostic != null) {
      _retirementDiagnostic ??= error.retirementDiagnostic;
      if (attempt.receipt != null &&
          attempt.receipt != RetirementStatus.cancelled) {
        _setupCleanupFault = true;
      } else {
        // The native exact receipt is still cancellation, never removal proof.
        // Keep its fixed support reason without converting it to a storage fault.
        _recordRetirement(attempt, RetirementStatus.cancelled);
      }
      return;
    }
    if (!_disposed &&
        identical(_retirementAttempt, attempt) &&
        error is NativeFailure &&
        error.code == 'vault_storage') {
      _retirementDiagnostic ??= error.retirementDiagnostic;
      _setupCleanupFault = true;
    }
  }

  void _recordRetirement(_RetirementAttempt attempt, RetirementStatus status) {
    if (_disposed || !identical(_retirementAttempt, attempt)) return;
    if (status == RetirementStatus.absent) {
      throw const NativeFailure('retirement_unconfirmed');
    }
    if (attempt.receipt != null && attempt.receipt != status) {
      throw const NativeFailure('vault_storage');
    }
    attempt.receipt = status;
    attempt.pending?.complete(status);
    attempt.pending = null;
  }

  Future<void> _queryRetirement(_RetirementAttempt attempt) {
    if (_disposed || !identical(_retirementAttempt, attempt)) {
      return Future<void>.value();
    }
    if (attempt.receipt != null) return Future<void>.value();
    if (attempt.cancellation case final pending?) return pending;
    final done = Completer<void>();
    attempt.cancellation = done.future;
    unawaited(() async {
      try {
        _recordRetirement(attempt, await _retirement.cancel(attempt.id));
      } catch (error) {
        _retainRetirementFailure(attempt, error);
        attempt.pending?.completeError(
          const NativeFailure('retirement_unconfirmed'),
        );
        attempt.pending = null;
      } finally {
        attempt.cancellation = null;
        done.complete();
      }
    }());
    return done.future;
  }

  Future<void> _awaitRetirement(_RetirementAttempt attempt) {
    if (_privateOwner.isKind(PrivateOperationKind.retirement)) {
      _privateOwner.enterNative(_privateOwner.current!);
    } else {
      _beginOperation(PrivateOperationKind.retirement);
    }
    retirementMessage = null;
    attempt.pending = attempt.receipt == null
        ? Completer<RetirementStatus>()
        : null;
    final reply = attempt.receipt == null
        ? attempt.pending!.future
        : Future.value(attempt.receipt!);
    final task = _finishRetirement(attempt, reply);
    attempt.task = task;
    notifyListeners();
    return task;
  }

  Future<void> _finishRetirement(
    _RetirementAttempt attempt,
    Future<RetirementStatus> reply,
  ) async {
    try {
      final status = await reply;
      if (_disposed || !identical(_retirementAttempt, attempt)) return;
      if (status == RetirementStatus.cancelled) {
        _retirementAttempt = null;
        retirementMessage = AppMessage.removalCancelled;
      } else {
        await _acceptRemovedReceipt(attempt);
      }
    } catch (error) {
      _retainRetirementFailure(attempt, error);
      if (!_disposed && identical(_retirementAttempt, attempt)) {
        retirementMessage = _retirementCleanupSafe
            ? AppMessage.removalUnconfirmed
            : AppMessage.removalCleanupUncertain;
      }
    } finally {
      attempt.task = null;
      if (!_disposed &&
          (_retirementAttempt == null ||
              identical(_retirementAttempt, attempt))) {
        _settleOperation(
          _privateOwner.isKind(PrivateOperationKind.retirement)
              ? _privateOwner.current
              : null,
          PrivateCloseOutcome.released,
        );
        notifyListeners();
        if (stage == AppStage.loading) await _drainInventory();
      }
    }
  }

  Future<void> _acceptRemovedReceipt(_RetirementAttempt attempt) async {
    while (!_disposed && !_active && identical(_retirementAttempt, attempt)) {
      _resume ??= Completer<void>();
      await _resume!.future;
    }
    if (_disposed || !identical(_retirementAttempt, attempt)) return;
    if (!_retirementCleanupSafe ||
        !requests.canAcceptVerifiedRetirement ||
        !addresses.canAcceptVerifiedRetirement) {
      throw const NativeFailure('vault_storage');
    }
    // The exact native receipt proves deletion of the selected slot. Other
    // slots are not queried or exposed by the completion surface.
    requests.acceptVerifiedVaultRetirement();
    addresses.acceptVerifiedVaultRetirement();
    _retireWalletPresentation();
    _ownCustodyFault = null;
    _retirementAttempt = null;
    _retirementDiagnostic = null;
    inventory = null;
    selectedProfile = null;
    guideProblem = null;
    if (attempt.backgrounded) {
      _dispatch(AppEvent.walletEntryClosed);
      _pendingInventory = (
        reason: _InventoryReason.coldEntry,
        authenticate: false,
      );
    } else {
      _dispatch(AppEvent.retirementVerified);
    }
  }

  Future<void> checkRetirementAgain() {
    final attempt = _retirementAttempt;
    if (attempt == null || !canCheckRetirement) return Future<void>.value();
    final task = _awaitRetirement(attempt);
    if (attempt.receipt == null) unawaited(_queryRetirement(attempt));
    return task;
  }

  Future<void> closeRetirement() async {
    if (_disposed || !_active || stage != AppStage.retirement) return;
    if (_retirementAttempt case final attempt?) {
      await _queryRetirement(attempt);
      await attempt.task;
      if (_disposed ||
          _retirementAttempt != null ||
          stage != AppStage.retirement) {
        return;
      }
    }
    _dispatch(switch (_retirementOrigin) {
      AppStage.storageBlocked => AppEvent.closeBlockedRetirement,
      AppStage.recoveryGuide => AppEvent.closeGuideRetirement,
      _ => AppEvent.closeRetirement,
    });
    _blockAfterCleanup();
    notifyListeners();
    if (stage == AppStage.shell && hasLockedVault) {
      if (_pendingInventory != null) {
        // Foreground observation was deferred while retirement owned the route.
        // Restore presentation only after that observation rechecks the context.
        await _drainInventory();
      } else {
        await _loadPresentationForVerifiedVault();
      }
    }
  }

  Future<void> reviewRecoveryWordExposure() async {
    if (recoveryMessage != AppMessage.recoveryScreenshotExposure &&
        recoveryMessage != AppMessage.phraseScreenshotExposure &&
        phraseMessage != AppMessage.phraseScreenshotExposure) {
      return;
    }
    if (stage == AppStage.phraseView) {
      final navigation = _navigationEpoch;
      await closePhraseView();
      if (_disposed || navigation != _navigationEpoch) return;
    }
    openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
  }

  void openRecoveryGuide({RecoveryTopic topic = RecoveryTopic.deviceFault}) {
    if (!canOpenRecoveryGuide) return;
    if ((stage == AppStage.welcome || stage == AppStage.protection) &&
        topic != RecoveryTopic.phraseExposure) {
      return;
    }
    if (topic == RecoveryTopic.unlockHelp &&
        (stage != AppStage.storageBlocked ||
            storageProblem.kind != VaultProblemKind.authenticationRequired)) {
      return;
    }
    if (requests.hasOwner) {
      unawaited(_retireSigningOwnerThen(() => openRecoveryGuide(topic: topic)));
      return;
    }
    if (stage == AppStage.retirement &&
        _retirementOrigin == AppStage.recoveryGuide) {
      recoveryTopic = topic;
      unlockHelpMessage = null;
      unawaited(closeRetirement());
      return;
    }
    if (stage != AppStage.recoveryGuide) {
      _guideOrigin = stage;
      guideProblem = stage == AppStage.storageBlocked ? storageProblem : null;
    }
    ++_navigationEpoch;
    ++_inventoryEpoch;
    unlockHelpMessage = null;
    recoveryTopic = topic;
    _dispatch(AppEvent.openRecoveryGuide);
    notifyListeners();
  }

  Future<void> _retireSigningOwnerThen(VoidCallback continuation) async {
    final route = _state.stamp;
    final outcome = await requests.closePresentation(terminal: true);
    if (_disposed ||
        outcome != PrivateCloseOutcome.released ||
        _state.stamp != route) {
      return;
    }
    await _drainInventory();
    continuation();
  }

  Future<void> unlockFromHelp() async {
    if (!canOpenRecoveryGuide ||
        stage != AppStage.recoveryGuide ||
        recoveryTopic != RecoveryTopic.unlockHelp ||
        !guideFromStorage) {
      return;
    }
    await closeRecoveryGuide();
    if (stage == AppStage.storageBlocked &&
        storageProblem.kind == VaultProblemKind.authenticationRequired) {
      final navigationEpoch = _navigationEpoch;
      await inspectStorage();
      if (navigationEpoch == _navigationEpoch &&
          (_entryInspectionFailure?.classificationCode ?? _inventoryFailure) ==
              VaultInspectionCode.inspectionCancelled &&
          storageProblem.kind == VaultProblemKind.authenticationRequired &&
          stage == AppStage.storageBlocked &&
          canOpenRecoveryGuide) {
        openRecoveryGuide(topic: RecoveryTopic.unlockHelp);
        unlockHelpMessage = AppMessage.notUnlocked;
        notifyListeners();
      }
    }
  }

  Future<void> closeRecoveryGuide() async {
    if (_disposed || stage != AppStage.recoveryGuide || !_active) return;
    ++_navigationEpoch;
    guideProblem = null;
    if (_guideOrigin == AppStage.storageBlocked ||
        (_guideOrigin == AppStage.retirement &&
            (custodyFault != null ||
                _setupCleanupFault ||
                requests.hasCleanupFault ||
                addresses.hasCleanupFault))) {
      _dispatch(AppEvent.storageFault);
      notifyListeners();
    } else {
      _dispatch(switch (_guideOrigin) {
        AppStage.welcome => AppEvent.backToWelcome,
        AppStage.protection => AppEvent.backToProtection,
        AppStage.retirement => AppEvent.closeRemovalGuide,
        _ => AppEvent.closeRecoveryGuide,
      });
      _blockAfterCleanup();
      notifyListeners();
    }
  }

  void begin() {
    if (busy || stage == AppStage.storageBlocked) return;
    _cancelRestoreEntry();
    _restoreEntryRoute = false;
    retirementMessage = null;
    if (_dispatch(AppEvent.beginSetup)) {
      recoveryMessage = null;
    }
    notifyListeners();
  }

  Future<void> beginRestore() async {
    if (stage != AppStage.welcome || !_canEnterRestore) return;
    retirementMessage = null;
    recoveryMessage = null;
    selectedProfile = null;
    final intent = ++_navigationEpoch;
    _restoreEntryIntent = intent;
    _restoreEntryRoute = true;
    _dispatch(AppEvent.restoreEntry);
    notifyListeners();

    await signer.probe();
    if (!_isLiveRestoreEntry(intent)) return;

    final profile = _preferredSetupProfile;
    selectedProfile = profile;
    notifyListeners();
    if (profile == null) {
      _restoreEntryIntent = null;
      return;
    }
    await _launchRecovery(RecoveryMode.restore, restoreEntryIntent: intent);
  }

  void inspectProtection() {
    if (busy || stage == AppStage.storageBlocked) return;
    selectedProfile = _preferredSetupProfile;
    _dispatch(AppEvent.inspectProtection);
    notifyListeners();
  }

  Future<void> runCapabilityProbe() async {
    if (busy) return;
    await signer.probe();
    if (_disposed) return;
    selectedProfile = _preferredSetupProfile;
    notifyListeners();
  }

  void selectSection(AppSection value) {
    if (busy) return;
    section = value;
    notifyListeners();
  }

  void reportApplicationSettingsFailure() {
    if (_disposed || stage != AppStage.shell) return;
    recoveryMessage = applicationSettingsFailureMessage;
    notifyListeners();
  }

  void dismissRecoveryMessage() {
    if (!recoveryMessageDismissible) return;
    recoveryMessage = null;
    notifyListeners();
  }

  bool get recoveryMessageDismissible =>
      recoveryMessage == AppMessage.setupCompleted ||
      recoveryMessage == AppMessage.appSettingsUnavailable ||
      recoveryMessage == AppMessage.accountQrPresentationFailed ||
      recoveryMessage == AppMessage.remainingRequestsCancelled ||
      recoveryMessage == AppMessage.responseHiddenCheckWallet ||
      recoveryMessage == AppMessage.phraseScreenshotExposure;

  Future<void> setQrAutoClose(bool value) async {
    if (busy || section != AppSection.settings || stage != AppStage.shell) {
      return;
    }
    final lease = _beginOperation(PrivateOperationKind.qrPreference);
    if (lease == null) return;
    try {
      await qrAutoClose.set(value);
    } finally {
      _settleOperation(lease, PrivateCloseOutcome.released);
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> setOneTimeAddressVerification(bool value) async {
    if (busy || section != AppSection.settings || stage != AppStage.shell) {
      return;
    }
    final lease = _beginOperation(PrivateOperationKind.experimentalPreference);
    if (lease == null) return;
    try {
      await oneTimeAddressVerification.set(value);
    } finally {
      _settleOperation(lease, PrivateCloseOutcome.released);
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> goBack() async {
    if (stage == AppStage.welcome &&
        _walletEntryState == WalletEntryState.adding) {
      await closeWalletFull();
      return;
    }
    if (stage == AppStage.walletFull) {
      await closeWalletFull();
      return;
    }
    if (stage == AppStage.protection && _restoreEntryRoute) {
      _cancelRestoreEntry();
      _restoreEntryRoute = false;
      selectedProfile = null;
      _dispatch(AppEvent.cancelRestore);
      notifyListeners();
      return;
    }
    if (stage == AppStage.retirement) {
      await closeRetirement();
      return;
    }
    if (stage == AppStage.recoveryGuide) {
      await closeRecoveryGuide();
      return;
    }
    if (stage == AppStage.phraseView) {
      await closePhraseView();
      return;
    }
    if (stage == AppStage.addressCheck) {
      await closeAddressCheck();
      return;
    }
    if (stage == AppStage.unifiedScan) {
      await closeUnifiedScan();
      return;
    }
    if (stage == AppStage.requestReview) {
      if (requests.phase == RequestPhase.responded &&
          requests.response != null) {
        // Match iOS: system Back cannot silently retire a response QR.
        return;
      } else {
        await closeRequestReview();
      }
      return;
    }
    if (stage == AppStage.accountReveal) {
      await closeAccountReveal();
      return;
    }
    if (busy) return;
    switch (stage) {
      case AppStage.loading:
      case AppStage.walletRemoved:
      case AppStage.walletFull:
      case AppStage.recoveryGuide:
      case AppStage.retirement:
      case AppStage.storageBlocked:
      case AppStage.welcome:
        return;
      case AppStage.checklist:
        _dispatch(AppEvent.backToWelcome);
      case AppStage.protection:
        _dispatch(AppEvent.backToChecklist);
      case AppStage.shell:
        if (!hasLockedVault) _dispatch(AppEvent.backToProtection);
      case AppStage.accountReveal:
      case AppStage.unifiedScan:
      case AppStage.requestReview:
      case AppStage.addressCheck:
      case AppStage.phraseView:
        return;
    }
    notifyListeners();
  }

  void _forwardSignerChange() {
    if (_disposed) return;
    if (_seenSigningReadSerial != requests.protectedReadSerial) {
      _seenSigningReadSerial = requests.protectedReadSerial;
      _pendingInventory ??= (
        reason: _InventoryReason.protectedReadReturn,
        authenticate: false,
      );
    }
    final lease = _privateOwner.current;
    final outcome = switch (lease?.kind) {
      PrivateOperationKind.request => requests.settledOutcome,
      PrivateOperationKind.address => addresses.settledOutcome,
      _ => null,
    };
    if (outcome != null) _settleOperation(lease, outcome);
    if (outcome != null) unified.selectedOperationSettled();
    if (requests.hasOwner || addresses.hasOwner) {
      _consumeSetupCompletedMessage();
    }
    _blockAfterCleanup();
    notifyListeners();
  }

  void _forwardUnifiedChange() {
    if (_disposed) return;
    final lease = _privateOwner.current;
    final outcome = unified.settledOutcome;
    if (lease?.kind == PrivateOperationKind.unifiedScan && outcome != null) {
      final route = _state.stamp;
      _settleOperation(lease, outcome);
      if (outcome == PrivateCloseOutcome.failed) {
        _unifiedScanFailureNotice = null;
        unified.clearTerminalFailure();
        _setupCleanupFault = true;
        recoveryMessage = AppMessage.unifiedScanCleanup;
        _dispatch(AppEvent.storageFault, from: route);
      } else if (outcome == PrivateCloseOutcome.released &&
          stage == AppStage.unifiedScan) {
        _unifiedScanFailureNotice = unified.terminalFailure;
        _dispatch(AppEvent.closeUnifiedScan, from: route);
      }
    }
    _blockAfterCleanup();
    notifyListeners();
  }

  void _clearUnifiedScanFailure() {
    _unifiedScanFailureNotice = null;
    unified.clearTerminalFailure();
  }

  /// Dismisses the completed scan diagnostic shown on Home.
  void dismissUnifiedScanFailure() {
    if (_unifiedScanFailureNotice == null) return;
    _clearUnifiedScanFailure();
    notifyListeners();
  }

  void _forwardAccountNameChange() {
    if (accountNames.busy) _settingsNamePresentation = null;
    if (!_disposed) notifyListeners();
  }

  void _consumeSetupCompletedMessage() {
    if (recoveryMessage == _setupCompletedMessage) recoveryMessage = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _pendingRetirementFrame?.acknowledgeFrame(rendered: false);
    _pendingRetirementFrame = null;
    _restoreEntryIntent = null;
    ++_passphraseEpoch;
    ++_walletContextEpoch;
    final passphraseId = _passphraseId;
    _passphraseId = null;
    if (passphraseId != null) {
      unawaited(_passphrase.cancel(passphraseId).catchError((_) {}));
    }
    _clearEntryCredentialHandoff();
    _clearNativeCredentialWindow();
    _networkCredentialWindow?.close();
    unawaited(_credentialSubscription?.cancel());
    unawaited(_walletSelectionSubscription?.cancel());
    ++_navigationEpoch;
    ++_inventoryEpoch;
    _invalidateAccountName();
    ++_accountEpoch;
    ++_phraseEpoch;
    if (_retirementAttempt case final attempt?) {
      unawaited(
        _retirement
            .cancel(attempt.id)
            .then<void>((_) {}, onError: (Object _) {}),
      );
    }
    final phraseId = _phraseId;
    _phraseId = null;
    if (phraseId != null) {
      unawaited(_phrase.cancel(phraseId).catchError((_) {}));
    }
    unawaited(_privacySubscription?.cancel());
    _accountTimeout?.cancel();
    _accountDisplayDeadline = null;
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
    qrAutoClose.removeListener(_forwardQrPreferenceChange);
    qrAutoClose.dispose();
    oneTimeAddressVerification.removeListener(_forwardAccountNameChange);
    oneTimeAddressVerification.dispose();
    accountAvatars.removeListener(_forwardAccountNameChange);
    accountAvatars.dispose();
    accountNames.removeListener(_forwardAccountNameChange);
    accountNames.dispose();
    requests.removeListener(_forwardSignerChange);
    requests.dispose();
    addresses.removeListener(_forwardSignerChange);
    addresses.dispose();
    unified.removeListener(_forwardUnifiedChange);
    unified.dispose();
    super.dispose();
  }
}
