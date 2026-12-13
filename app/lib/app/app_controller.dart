import '../features/settings/native/app_appearance_client.dart';
import '../features/settings/state/app_appearance_controller.dart';
import '../core/native/credential_operation_client.dart';
import '../core/native/credential_operation_contract.dart';
import '../features/wallet/state/credential_form_state.dart';
import '../core/review/review_format.dart' show formatZat;
import '../features/settings/native/security_log_client.dart';
import '../features/settings/native/security_log_signals.dart';
import '../features/home/state/home_attention.dart';
import '../core/copy/model_copy.dart';
import '../core/copy/app_messages.dart';
import '../core/wallet/signer_network_client.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../features/account/native/account_client.dart';
import '../features/wallet/state/account_display_name_controller.dart';
import '../features/wallet/native/account_avatar_client.dart';
import '../core/wallet/wallet_selection_controller.dart';
import '../core/wallet/wallet_display_identity.dart';
import '../core/wallet/wallet_display_lookup_client.dart';
import '../features/wallet/state/account_avatar_controller.dart';
import '../features/address_check/native/address_check_client.dart';
import '../features/scanning/native/camera_permission_client.dart';
import '../features/connectivity/state/connection_state_controller.dart';
import '../features/connectivity/native/connection_state_client.dart';
import '../features/connectivity/presentation/device_check_projection.dart';
import '../core/native/native_client.dart';
import '../core/native/app_version_client.dart';
import '../core/native/native_outcome.dart';
import '../core/native/native_support_diagnostic.dart';
import '../features/settings/native/experimental_setting_client.dart';
import '../core/native/privacy_event_client.dart';
import '../core/native/session_state.dart';
import '../core/native/word_display_contract.dart';
import '../features/settings/native/auto_lock_client.dart';
import '../core/qr/qr_lifetime.dart';
import '../features/recovery/native/phrase_view_client.dart';
import '../features/wallet/native/passphrase_client.dart';
import '../features/wallet/state/extra_word_route_controller.dart';
import '../features/setup/native/recovery_client.dart';
import '../features/setup/state/setup_flow_controller.dart';
import '../features/wallet/native/retirement_client.dart';
import '../core/native/retirement_diagnostic.dart';
import '../features/signing/native/signing_round_client.dart';
import '../features/scanning/native/unified_scan_client.dart';
import '../features/wallet/native/vault_client.dart';
import '../core/native/custody_fault.dart';
import 'storage/vault_problem.dart';
import 'navigation/app_state.dart';
import '../core/native/private_operation.dart';
import '../features/settings/state/auto_lock_controller.dart';
import '../features/settings/state/experimental_setting_controller.dart';

export 'navigation/app_state.dart' show AppStage;
import '../features/signing/state/request_phase.dart' show RequestPhase;
import 'vault_controller.dart';
import '../core/native/biometric_policy_change.dart';
import '../features/signing/state/shared_request_controller.dart';
import '../features/address_check/state/address_controller.dart';
import '../features/scanning/state/unified_scan_controller.dart';
import '../core/design/theme/design_tokens.dart';

const _recoveryPresentationFailureCodes = {
  'vault_recovery_interrupted',
  'vault_screen_capture_active',
  'vault_screenshot_taken',
  'vault_recovery_screenshot_exposure',
};
const _phrasePresentationFailureCodes = {
  'vault_phrase_interrupted',
  'vault_screen_capture_active',
  'vault_screenshot_taken',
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
  final presentation = Completer<void>();
  void presented() {
    if (!presentation.isCompleted) presentation.complete();
  }

  ProtectedReadReturn readReturn = ProtectedReadReturn.notAttempted;
  bool inventoryObservationRequested = false;
  Future<void>? cleanup;
  int? cleanupEpoch;
  int? cleanupRoute;
}

/// Public result readiness is independent of native operation settlement.
final class _OperationPresentation {
  _OperationPresentation(Future<void>? destination) {
    ready = destination == null
        ? settled.future
        : Future.wait<void>([settled.future, destination]).then((_) {});
  }
  final settled = Completer<void>();
  late final Future<void> ready;
  void complete() {
    if (!settled.isCompleted) settled.complete();
  }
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
          code == 'vault_cancelled' ||
          code == 'vault_inventory_unavailable' ||
          code == 'vault_screen_capture_active' ||
          code == 'vault_screenshot_taken'
      ? code
      : 'vault_inventory_unavailable';

  final String supportCode;
  final VaultInspectionCode? classificationCode;
  final NativeSupportDiagnostic? diagnostic;
}

class _RetirementAttempt {
  _RetirementAttempt(this.id);
  final String id;
  RetirementStatus? receipt;
  bool launchRefused = false;
  bool selectionRetired = false;
  bool backgrounded = false;
  Completer<RetirementStatus>? pending;
  Future<void>? task, cancellation;
}

enum AppSection { home, settings }

enum WalletEntryState { closed, opened, adding }

/// Retains public preparation paint, never a wallet or native setup grant.
final class _PreparationSettingsVisit {
  _PreparationSettingsVisit(this.route);
  final AppRouteStamp route;
  bool returned = false;
  bool selectionRetired = false;
}

enum _InventoryReadOutcome { completed, deferred, stale }

enum _InventoryReason {
  coldEntry,
  protectedReadReturn,
  foreground,
  manualRetry,
}

typedef _InventoryRequest = ({_InventoryReason reason, bool authenticate});

final class _InventoryFlight {
  _InventoryFlight(this.request);
  final _InventoryRequest request;
  final presentation = Completer<void>();
  Timer? presentationDeadline;

  void presented() {
    presentationDeadline?.cancel();
    presentationDeadline = null;
    if (!presentation.isCompleted) presentation.complete();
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
    this._sessionEpoch,
  );

  final AccountDisplayNameClient _delegate;
  final VoidCallback _onMutationFailure;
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

typedef SettingsPresentation = ({
  VaultUnlockSettings? unlock,
  VaultSigningSettings? signing,
  AppVersionMetadata? version,
  String? securityLogSession,
  List<SecurityLogEvent>? securityEvents,
});

typedef _SettingsPresentationKey = ({
  int wallet,
  int security,
  int context,
  String? selection,
});

class AppController extends ChangeNotifier {
  AppController(
    this.signer, {
    this.connections,
    VaultClient? vaultService,
    CredentialOperationRunner? credentialOperations,
    SecurityLogClient? securityLogService,
    SignerNetworkClient? networkService,
    AutoLockClient? autoLockService,
    AppAppearanceClient? appearanceService,
    ExperimentalSettingClient? oneTimeAddressVerificationService,
    ExperimentalSettingClient? pqTransparentSigningService,
    RecoveryClient? recoveryService,
    PhraseViewClient? phraseService,
    PassphraseClient? passphraseService,
    RetirementClient? retirementService,
    AccountClient? accountService,
    AccountDisplayNameClient? accountDisplayNameStore,
    AccountAvatarClient? accountAvatarStore,
    WalletDisplayLookupClient? displayLookupClient,
    SigningRoundClient? sharedSpendService,
    CameraPermissionClient? requestCameraService,
    AddressCheckClient? addressService,
    CameraPermissionClient? addressCameraService,
    UnifiedScanClient? unifiedScanService,
    CameraPermissionClient? unifiedCameraService,
    SessionStateEventClient? sessionStates,
    Future<void> Function()? waitForHiddenFrame,
    this.prepareExplicitLock,
    Duration Function()? accountNow,
    AppStage initialStage = AppStage.loading,
  }) : securityLog = securityLogService ?? const PlatformSecurityLogClient(),
       _displayLookup =
           displayLookupClient ?? const PlatformWalletDisplayLookupClient(),
       _vault =
           vaultService ??
           PlatformVaultClient(credentialOperations: credentialOperations),
       _network =
           networkService ??
           PlatformSignerNetworkClient(
             credentialOperations: credentialOperations,
           ),
       appearance = AppAppearanceController(
         appearanceService ?? PlatformAppAppearanceClient(),
       ),
       autoLock = AutoLockController(
         autoLockService ?? PlatformAutoLockClient(),
       ),
       oneTimeAddressVerification = ExperimentalSettingController(
         oneTimeAddressVerificationService ??
             const PlatformExperimentalSettingClient.oneTimeAddressVerification(),
       ),
       pqTransparentSigning = ExperimentalSettingController(
         pqTransparentSigningService ??
             const PlatformExperimentalSettingClient.pqTransparentSigning(),
       ),
       setupFlow = SetupFlowController(
         recoveryService ??
             PlatformRecoveryClient(credentialOperations: credentialOperations),
       ),
       _phrase =
           phraseService ??
           PlatformPhraseViewClient(credentialOperations: credentialOperations),
       _retirement =
           retirementService ??
           PlatformRetirementClient(credentialOperations: credentialOperations),
       _waitForHiddenFrame = waitForHiddenFrame ?? Future<void>.value,
       _canWaitForHiddenFrame = waitForHiddenFrame != null,
       _accountNow = accountNow ?? _newAccountClock(),
       _state = AppState(initialStage) {
    _account =
        accountService ??
        PlatformAccountClient(
          credentialOperations: credentialOperations,
          selectedContext: () => _selectedContext,
        );
    requests = SharedRequestController(
      sharedSpendService ??
          PlatformSigningRoundClient(
            credentialOperations: credentialOperations,
            selectedContext: () => _selectedContext,
          ),
      camera: requestCameraService,
      waitForHiddenFrame: waitForHiddenFrame ?? Future<void>.value,
    );
    addresses = AddressController(
      addressService ??
          PlatformAddressCheckClient(selectedContext: () => _selectedContext),
      camera: addressCameraService,
      waitForHiddenFrame: waitForHiddenFrame ?? Future<void>.value,
    );
    _passphrase = passphraseService ?? PlatformPassphraseClient(extraWords);
    extraWords.addListener(_extraWordChanged);
    unified = UnifiedScanController(
      unifiedScanService ??
          PlatformUnifiedScanClient(selectedContext: () => _selectedContext),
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
      accountAvatarStore ?? PlatformAccountAvatarClient(),
      canUse: () =>
          !_disposed &&
          _active &&
          hasLockedVault &&
          _walletContext == WalletContextKind.base,
    )..addListener(_forwardAccountNameChange);
    setupFlow.addListener(_forwardSetupFlowChange);
    addListener(_recordHomeConnectionEvents);
    connections?.addListener(_connectionObservationChanged);
    signer.addListener(_forwardSignerChange);
    autoLock.addListener(_forwardAutoLockChange);
    appearance.addListener(_forwardAppearanceChange);
    unawaited(appearance.load());
    oneTimeAddressVerification.addListener(_forwardAccountNameChange);
    pqTransparentSigning.addListener(_forwardAccountNameChange);
    requests.addListener(_forwardSignerChange);
    addresses.addListener(_forwardSignerChange);
    _privacySubscription = _account.privacyRevocations.listen((id) {
      if (!_disposed && stage == AppStage.accountReveal && id == _accountId) {
        unawaited(closeAccountReveal());
      }
    });
    _sessionSubscription = (sessionStates ?? _vault).sessionStates.listen(
      onNativeSessionState,
    );
  }

  final VaultController signer;
  final AutoLockController autoLock;
  final AppAppearanceController appearance;
  final ExperimentalSettingController oneTimeAddressVerification;
  final ExperimentalSettingController pqTransparentSigning;
  late final AccountDisplayNameController accountNames;
  late final AccountAvatarController accountAvatars;
  late final SharedRequestController requests;
  late final AddressController addresses;
  late final UnifiedScanController unified;
  final VaultClient _vault;
  WalletEntryState _walletEntryState = WalletEntryState.closed;
  WalletEntryState get walletEntryState => _walletEntryState;

  /// Ends retained page subtrees as well as model publications at wallet Lock.
  int get walletPresentationEpoch => _walletEntryEpoch;

  final ConnectionStateController? connections;
  final SecurityLogClient securityLog;
  late final SecurityLogSignals _securitySignals = SecurityLogSignals(
    securityLog,
  );

  String? get securityLogSession =>
      !_disposed &&
          _active &&
          stage == AppStage.shell &&
          _walletEntryState == WalletEntryState.opened &&
          hasViewingContext
      ? WalletSelectionController.latest
      : null;

  void _connectionObservationChanged() {
    if (_disposed) return;
    final observation = connections?.observation;
    final observedOffline =
        observation != null &&
        observation.homeBlockingCauses.isEmpty &&
        (observation.networkStatus == NetworkConnectionStatus.notDetected ||
            (observation.wifi == ConnectionSetting.off &&
                observation.bluetooth == ConnectionSetting.off &&
                observation.locationServices == ConnectionSetting.off));
    if (_offlineWarningOverrideEpoch != null && observedOffline) {
      _offlineWarningOverrideEpoch = null;
    }
    notifyListeners();
  }

  void _recordHomeConnectionEvents() {
    final observation = connections?.observation;
    if (_disposed || observation == null) return;
    _securitySignals.observe(
      observation,
      session: _active && hasViewingContext
          ? WalletSelectionController.latest
          : null,
      eligible: stage == AppStage.shell && section == AppSection.home,
      hidden: hasPassphraseWallet,
    );
  }

  int? _offlineWarningOverrideEpoch;

  bool get ignoredOfflineRisk =>
      _offlineWarningOverrideEpoch == walletPresentationEpoch;

  bool get homeConnectionBlocked =>
      !ignoredOfflineRisk &&
      (connections?.observation.homeBlockingCauses.isNotEmpty ?? false);

  void ignoreHomeConnectionWarning({required int walletEpoch}) {
    if (_disposed ||
        !_active ||
        stage != AppStage.shell ||
        !hasViewingContext ||
        walletEpoch != walletPresentationEpoch ||
        !homeConnectionBlocked) {
      return;
    }
    _offlineWarningOverrideEpoch = walletEpoch;
    _securitySignals.ignored(securityLogSession);
    notifyListeners();
  }

  int _walletEntryEpoch = 0;
  bool _additionWelcome = false;
  bool _additionIntroduction = false;
  bool get showingAdditionIntroduction =>
      stage == AppStage.welcome &&
      _additionWelcome &&
      _additionIntroduction &&
      _walletEntryState == WalletEntryState.opened;
  bool _additionTransferInFlight = false;
  bool get preparingAdditionFromWelcome =>
      stage == AppStage.welcome &&
      _additionWelcome &&
      !_additionIntroduction &&
      (_capacityBusy || _additionTransferInFlight);
  bool _additionPresentationCovered = false;
  bool _additionCancelRequested = false;
  int _additionIntentEpoch = 0;
  bool get hasWalletAdditionRoute =>
      _additionWelcome ||
      _additionTransferInFlight ||
      _walletEntryState == WalletEntryState.adding;
  RecoveryMode setupMode = RecoveryMode.create;
  final _setupConfirmations = <DeviceCheckId>{};
  bool setupConfirmed(DeviceCheckId id) => _setupConfirmations.contains(id);
  bool setupConfirmationsComplete(Iterable<DeviceCheckId> required) =>
      required.every(setupConfirmed);

  void reconcileSetupConfirmations(Iterable<DeviceCheckId> required) {
    if (stage != AppStage.checklist && stage != AppStage.protection) return;
    final previous = _setupConfirmations.length;
    _setupConfirmations.retainAll(required);
    if (_setupConfirmations.length != previous) notifyListeners();
  }

  void toggleSetupConfirmation(DeviceCheckId id) {
    if ((stage != AppStage.checklist && stage != AppStage.protection) ||
        _setupIntroductionPending ||
        busy) {
      return;
    }
    if (!_setupConfirmations.add(id)) _setupConfirmations.remove(id);
    notifyListeners();
  }

  bool _setupIntroductionPending = false;
  bool get setupIntroductionPending => _setupIntroductionPending;
  ({int number, int count})? _walletSummary;
  int? get selectedWalletNumber => _walletSummary?.number;
  int? get savedWalletCount => _walletSummary?.count;
  _PreparationSettingsVisit? _preparationSettingsVisit;
  bool get _preservesPreparationSettings =>
      _preparationSettingsVisit?.route == _state.stamp &&
      const {AppStage.checklist, AppStage.protection}.contains(stage) &&
      !_setupIntroductionPending &&
      inventory?.state == VaultState.empty &&
      _privateOwner.isIdle &&
      !hasWalletAdditionRoute &&
      !_setupCleanupFault;

  void _finishPreparationSettingsVisit() {
    final visit = _preparationSettingsVisit;
    if (visit != null &&
        visit.returned &&
        visit.selectionRetired &&
        !_selectionDraining) {
      _preparationSettingsVisit = null;
    }
  }

  Future<void> openPreparationSettings(Future<bool> Function() open) async {
    if (_disposed ||
        !_active ||
        busy ||
        !const {AppStage.checklist, AppStage.protection}.contains(stage)) {
      return;
    }
    final visit =
        !busy &&
            inventory?.state == VaultState.empty &&
            _privateOwner.isIdle &&
            !hasWalletAdditionRoute &&
            !_setupIntroductionPending
        ? _PreparationSettingsVisit(_state.stamp)
        : null;
    _preparationSettingsVisit = visit;
    var opened = false;
    try {
      opened = await open();
    } finally {
      if (!opened && identical(_preparationSettingsVisit, visit)) {
        _preparationSettingsVisit = null;
      }
    }
  }

  bool _capacityBusy = false;
  int _capacityEpoch = 0;
  bool get walletEntryBusy =>
      _privateOwner.isKind(PrivateOperationKind.walletLock) ||
      _privateOwner.isKind(PrivateOperationKind.passcodeChange) ||
      _privateOwner.isKind(PrivateOperationKind.vaultBiometrics) ||
      _privateOwner.isKind(PrivateOperationKind.vaultSigningSettings);
  final SignerNetworkClient _network;
  final SetupFlowController setupFlow;
  bool _recoveryClosing = false;
  bool _setupResetToWelcome = false;
  bool _recoveryCloseDelayed = false;
  Timer? _recoveryCloseTimer;
  bool get recoveryClosing => _recoveryClosing;
  bool get recoveryCloseDelayed => _recoveryCloseDelayed;

  void _forwardSetupFlowChange() {
    if (!_disposed &&
        recoveryBusy &&
        setupFlow.cancelling &&
        _recoveryCloseTimer == null) {
      _recoveryClosing =
          _setupResetToWelcome ||
          const {
            SetupFlowPhase.wordsReady,
            SetupFlowPhase.quizReady,
            SetupFlowPhase.backupConfirmed,
          }.contains(setupFlow.cancellationSource);
      _recoveryCloseTimer = Timer(const Duration(seconds: 3), () {
        if (_disposed) return;
        _recoveryClosing = true;
        _recoveryCloseDelayed = true;
        notifyListeners();
      });
    }
    if (!_disposed) notifyListeners();
  }

  bool get setupLockInteractive => _active && setupFlow.canEdit;
  bool get setupLockCanContinue => _active && setupFlow.canContinue;
  bool get setupBackupCanAct => _active && setupFlow.canActOnBackup;
  bool get setupFlowCanGoBack => _active && setupFlow.canGoBack;

  final PhraseViewClient _phrase;
  late final PassphraseClient _passphrase;
  final extraWords = ExtraWordRouteController();
  void _extraWordChanged() {
    if (extraWords.cleanupUncertain) {
      _setupCleanupFault = true;
      _blockAfterCleanup();
    }
    notifyListeners();
  }

  SessionState? _session;
  int get _sessionRevision => _session?.revision ?? 0;
  WalletContextIdentity get _walletIdentity =>
      _session?.context ?? const WalletContextIdentity.unavailable();
  WalletContextIdentity? get _selectedContext =>
      _walletIdentity.available ? _walletIdentity : null;
  WalletContextKind get _walletContext => _walletIdentity.kind;
  final _sessionChanges = StreamController<SessionState>.broadcast(sync: true);
  WalletContextKind? _homePresentationContext;
  AccountDisplayName? _homePresentationName;
  bool _foregroundPresentationRefresh = false;
  bool _homePresentationRefreshFailed = false;
  bool _closingPassphrasePresentation = false;
  bool get closingPassphrasePresentation =>
      _closingPassphrasePresentation && _active && stage == AppStage.shell;
  bool get passphraseBusy =>
      _privateOwner.isKind(PrivateOperationKind.passphrase) ||
      closingPassphrasePresentation;
  AppMessage? passphraseMessage;
  String? _passphraseId;
  int _passphraseEpoch = 0;
  final RetirementClient _retirement;
  late final AccountClient _account;
  final Future<void> Function() _waitForHiddenFrame;
  final bool _canWaitForHiddenFrame;
  final Future<bool> Function()? prepareExplicitLock;
  final Duration Function() _accountNow;
  static const _accountExpiredMessage = AppMessage.accountQrExpired;
  static const _setupCompletedMessage = AppMessage.setupCompleted;
  static const applicationSettingsFailureMessage =
      AppMessage.appSettingsUnavailable;
  StreamSubscription<String>? _privacySubscription;
  StreamSubscription<SessionState>? _sessionSubscription;
  final Set<PrivateOperationLease> _sessionRetiredOwners = {};

  final AppState _state;
  AppStage get stage => _state.stage;

  CredentialContext credentialContext(CredentialFlow flow) {
    final route = _state.stamp;
    final walletEpoch = _walletEntryEpoch;
    final inventoryEpoch = _inventoryEpoch;
    final entry = flow == CredentialFlow.unlock ? _inventoryFlight : null;
    final lease = _privateOwner.current;
    final selection = WalletSelectionController.latest;
    final number = selectedWalletNumber;
    final review = requests.review;
    final header = review is SharedRoundReviewReady
        ? review.review.isVoting
              ? const CredentialSigningHeader.vote()
              : review.review.totalLeavingZat > 0
              ? CredentialSigningHeader.amount(
                  formatZat(review.review.totalLeavingZat),
                )
              : const CredentialSigningHeader.request()
        : const CredentialSigningHeader.request();
    return CredentialContext(
      flow,
      vault: number == null || !hasViewingContext || homeWalletName.isEmpty
          ? null
          : CredentialVaultLabel(homeWalletName, number),
      signing: flow == CredentialFlow.signing ? header : null,
      resultPresentation: switch (flow) {
        CredentialFlow.unlock => entry?.presentation.future,
        CredentialFlow.account ||
        CredentialFlow.quantumSafeAddress => _accountRead?.presentation.future,
        CredentialFlow.phrase => _phraseRead?.presentation.future,
        CredentialFlow.signing => requests.resultPresentation,
        CredentialFlow.setupCreate ||
        CredentialFlow.setupRestore => setupFlow.resultPresentation,
        CredentialFlow.change ||
        CredentialFlow.biometricRemoval ||
        CredentialFlow.signingPolicy ||
        CredentialFlow.networkSwitch ||
        CredentialFlow.removal => _operationPresentations[lease]?.ready,
      },
      accept: (result) {
        if (_disposed ||
            route != _state.stamp ||
            walletEpoch != _walletEntryEpoch ||
            (flow == CredentialFlow.unlock
                ? inventoryEpoch != _inventoryEpoch
                : lease == null || !_operationIsCurrent(lease)) ||
            (WalletSelectionController.latest != selection &&
                WalletSelectionController.latest != result.selectionSession)) {
          return false;
        }
        if (result.outcome == CredentialOutcome.completed) {
          // One checked native terminal receipt publishes the session together
          // with its result, before the purpose caller can render completion.
          if (result.selectionSession case final session?) {
            WalletSelectionController.observe(session);
          }
          if (result.biometricEnrollmentRetired) {
            walletSecurityMessage = AppMessage.biometricPolicyChangedBiometrics;
          }
          if (entry != null && identical(_inventoryFlight, entry)) {
            // Input and native checking retain their existing native lifetime.
            // Bound only the cleared public paint after a successful result.
            entry.presentationDeadline ??= Timer(
              const Duration(seconds: 15),
              () => _expireEntryPresentation(entry),
            );
          }
        }
        return true;
      },
    );
  }

  void _expireEntryPresentation(_InventoryFlight entry) {
    if (_disposed || !identical(_inventoryFlight, entry)) {
      entry.presented();
      return;
    }
    ++_inventoryEpoch;
    _additionPresentationCovered = false;
    _inventoryFlight = null;
    _pendingInventory = null;
    _inventoryAuthenticationEpoch = null;
    inventoryBusy = false;
    _inventoryRequiresAuthentication = true;
    _walletEntryState = WalletEntryState.closed;
    _entryInspectionFailure = _EntryInspectionFailure.fromNative(
      const NativeFailure('vault_expired'),
    );
    _dispatch(AppEvent.storageFault);
    ++_completedInventorySerial;
    notifyListeners();
    entry.presented();
  }

  bool get _selectionDraining =>
      _session?.selection == SessionSelection.locking;
  bool get _sessionLockFailed => _session?.lockFailed == true;
  bool get _privacyUnavailable => _session?.storageFault == true;
  bool get privacyLockFailure =>
      _sessionLockFailed ||
      _privacyUnavailable ||
      (stage == AppStage.storageBlocked &&
          recoveryMessage == AppMessage.custodyCleanupUncertain);
  bool _explicitLockPresentation = false;

  /// Public input chrome only; the command still needs native admission.
  bool get preparingExplicitLock =>
      _explicitLockPresentation &&
      _active &&
      stage == AppStage.loading &&
      !privacyLockFailure;

  void _showSessionFault() {
    _pendingInventory = null;
    _dispatch(AppEvent.storageFault);
    recoveryMessage = AppMessage.custodyCleanupUncertain;
  }

  void onNativePrivacyCover(PrivacyCover cover) {
    if (_disposed) return;
    // Privacy readiness stays on its exact tuple. Session/context and Lock
    // outcomes come exclusively from the preceding Rust sessionState event.
    notifyListeners();
  }

  void onNativeSessionState(SessionState state) {
    if (_disposed || state.revision <= _sessionRevision) return;
    final previous = _session;
    _session = state;
    _sessionChanges.add(state);
    final command = _privateOwner.current?.kind;
    if (state.selection == SessionSelection.locking ||
        (state.selection == SessionSelection.locked &&
            !_active &&
            command == PrivateOperationKind.retirement)) {
      _retirementAttempt?.selectionRetired = true;
    }
    // An inventory probe can temporarily mask this same context before its
    // reply. Preserve that read's route/diagnostic owner, while native context
    // admission remains unavailable. A real selection/hidden change still retires it.
    final inventoryContextObservation =
        _inventoryFlight != null &&
        previous != null &&
        previous.selection == state.selection &&
        previous.hidden == state.hidden &&
        !state.storageFault &&
        !state.lockFailed &&
        previous.context.available != state.context.available;
    final ownsTransition =
        inventoryContextObservation ||
        const {
          PrivateOperationKind.passphrase,
          PrivateOperationKind.network,
          PrivateOperationKind.walletLock,
          PrivateOperationKind.retirement,
        }.contains(command);
    if (previous != null && previous.context != state.context) {
      _displayIdentity = null;
      _settingsNamePresentation = null;
      // Its cached Security log rows belong to the previous context.
      _settingsPresentation = null;
      accountAvatars.invalidate(preservePresentation: ownsTransition);
      if (!ownsTransition) {
        _returnVaultName = null;
        _invalidateAccountName();
        _clearHomePresentation();
        final owner = _privateOwner.current;
        if (owner != null &&
            const {
              PrivateOperationKind.account,
              PrivateOperationKind.phrase,
              PrivateOperationKind.request,
              PrivateOperationKind.address,
              PrivateOperationKind.unifiedScan,
            }.contains(owner.kind)) {
          _sessionRetiredOwners.add(owner);
        }
        if (stage == AppStage.accountReveal) unawaited(closeAccountReveal());
        if (stage == AppStage.phraseView) unawaited(closePhraseView());
        if (stage == AppStage.requestReview) {
          unawaited(closeRequestReview());
        } else {
          unawaited(requests.close(terminal: true));
        }
        if (stage == AppStage.addressCheck) {
          unawaited(closeAddressCheck());
        } else {
          unawaited(addresses.close());
        }
        if (stage == AppStage.unifiedScan) {
          unawaited(closeUnifiedScan());
        } else {
          unawaited(unified.close());
        }
        // Establishing the first context belongs to its in-flight entry read;
        // it must not queue a second inventory read over Settings readback.
        if (previous.context.available) _foregroundReadPending = true;
      }
    }
    if (state.storageFault || state.lockFailed) {
      _showSessionFault();
    } else if (state.addition &&
        state.selection != SessionSelection.locking &&
        (_additionTransferInFlight ||
            _walletEntryState == WalletEntryState.adding)) {
      if (_walletEntryState != WalletEntryState.adding) {
        _retireWalletPresentation(forAddition: true);
        _walletEntryState = WalletEntryState.adding;
      }
    } else if ((state.selection == SessionSelection.locked ||
            state.selection == SessionSelection.locking) &&
        previous != null &&
        (previous.selection != state.selection ||
            previous.addition != state.addition) &&
        (command != PrivateOperationKind.walletLock ||
            (_additionTransferInFlight &&
                state.selection == SessionSelection.locking)) &&
        _retirementAttempt == null) {
      if (_preservesPreparationSettings) {
        _preparationSettingsVisit!.selectionRetired = true;
        _finishPreparationSettingsVisit();
      } else if (command == PrivateOperationKind.recovery &&
          stage == AppStage.walletFull) {
        // Cleanup revokes the addition before its public refusal can close.
        // Keep that result until Done; it alone may start fresh credential entry.
        _retireWalletPresentation();
      } else {
        final owner = _privateOwner.current;
        if (owner != null) _sessionRetiredOwners.add(owner);
        if (command == PrivateOperationKind.passphrase) {
          ++_passphraseEpoch;
          _passphraseId = null;
          if (extraWords.presented) unawaited(extraWords.cancelAndRelease());
        }
        if (setupFlow.active) unawaited(setupFlow.cancel());
        // Native can publish Lock before the failed credential reply. Keep
        // only the read being closed eligible to report its custody fault.
        final closingRead = switch (command) {
          PrivateOperationKind.phrase => _phraseRead,
          PrivateOperationKind.account => _accountRead,
          _ => null,
        };
        final retiringRoute = _privateRouteEpoch;
        _retireWalletPresentation();
        if (closingRead != null &&
            identical(closingRead.lease, owner) &&
            closingRead.cleanupRoute == retiringRoute) {
          closingRead.cleanupRoute = _privateRouteEpoch;
        }
        if (custodyFault != null) {
          _dispatch(AppEvent.storageFault);
        } else {
          _dispatch(AppEvent.walletEntryClosed);
          _pendingInventory = (
            reason: _InventoryReason.coldEntry,
            authenticate: false,
          );
        }
      }
    }
    _reconcileRetirementAfterSelection();
    _discardClosedSessionRequestNotice();
    notifyListeners();
    if (_active &&
        _pendingInventory != null &&
        !_selectionDraining &&
        !privacyLockFailure) {
      scheduleMicrotask(() {
        if (!_disposed && _active) unawaited(_drainInventory());
      });
    }
  }

  Future<SessionState> _settledSession() async {
    final current = _session;
    if (current != null &&
        (!_selectionDraining || current.lockFailed || current.storageFault)) {
      return current;
    }
    // Bound only this observation; Rust still owns the Lock and its outcome.
    return _sessionChanges.stream
        .where(
          (state) =>
              state.selection != SessionSelection.locking ||
              state.lockFailed ||
              state.storageFault,
        )
        .timeout(
          const Duration(seconds: 120),
          onTimeout: (sink) =>
              sink.addError(const NativeFailure('wallet_lock_unconfirmed')),
        )
        .first;
  }

  void _discardClosedSessionRequestNotice() {
    final state = _session;
    if (state != null &&
        state.selection == SessionSelection.locked &&
        !state.storageFault &&
        !state.lockFailed &&
        requests.hasUnconfirmedResponse &&
        requests.canAcceptVerifiedRetirement) {
      // The exact request drained and native confirmed full selection retirement.
      // A subsequently opened wallet must not inherit the former wallet's notice.
      requests.acceptVerifiedWalletLock();
    }
  }

  /// Public routes follow checked inventory facts; no native render ticket.
  bool get initialPresentationReady =>
      !_disposed &&
      _active &&
      !inventoryBusy &&
      _completedInventorySerial > 0 &&
      switch (stage) {
        AppStage.welcome || AppStage.storageBlocked => true,
        AppStage.shell =>
          _homePresentationSettled &&
              (hasViewingContext || homeAccessUnavailable),
        _ => false,
      };
  bool _dispatch(AppEvent event, {AppRouteStamp? from}) =>
      _state.dispatch(event, from: from ?? _state.stamp);
  final _privateOwner = PrivateOperationOwner();
  final _operationPresentations =
      <PrivateOperationLease, _OperationPresentation>{};
  AppRouteStamp? _scanExitPresentationRoute;

  PrivateOperationLease? _beginOperation(
    PrivateOperationKind kind, {
    Future<void>? resultPresentation,
  }) {
    final lease = _privateOwner.open(kind);
    if (lease != null) {
      _privateOwner.enterNative(lease);
      if (const {
        PrivateOperationKind.passcodeChange,
        PrivateOperationKind.vaultBiometrics,
        PrivateOperationKind.vaultSigningSettings,
        PrivateOperationKind.retirement,
      }.contains(kind)) {
        _operationPresentations[lease] = _OperationPresentation(
          resultPresentation,
        );
      }
    }
    return lease;
  }

  void _settleOperation(
    PrivateOperationLease? lease,
    PrivateCloseOutcome outcome,
  ) {
    if (lease != null) {
      _sessionRetiredOwners.remove(lease);
      _privateOwner.settle(lease, outcome);
      final presentation = _operationPresentations.remove(lease);
      presentation?.complete();
      _discardClosedSessionRequestNotice();
      // An OS sheet can return before its shell operation settles.
      if (_active &&
          (stage == AppStage.loading || stage == AppStage.shell) &&
          _pendingInventory != null) {
        // Settings owns its authoritative readback before the public result
        // settles. An inventory read must not make that readback unavailable.
        unawaited(
          (presentation?.ready ?? Future<void>.value()).then((_) {
            if (!_disposed &&
                _active &&
                (stage == AppStage.loading || stage == AppStage.shell)) {
              return _drainInventory();
            }
          }),
        );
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

  bool _operationIsCurrent(PrivateOperationLease lease) =>
      _privateOwner.owns(lease) && !_sessionRetiredOwners.contains(lease);

  void _forwardAppearanceChange() {
    if (!_disposed) notifyListeners();
  }

  void _forwardAutoLockChange() {
    if (_disposed) return;
    _forwardAccountNameChange();
  }

  bool get networkBusy => _privateOwner.isKind(PrivateOperationKind.network);
  String? _networkOperationId;
  bool networkSwitchFailed = false;

  bool get canSwitchNetwork =>
      _networkVerified &&
      canManageWallet &&
      hasViewingContext &&
      !hasPassphraseWallet &&
      !requests.hasOwner &&
      !unified.hasOwner;

  Future<String?> captureNetworkEdit() =>
      _network is PlatformSignerNetworkClient
      ? WalletSelectionController.capture()
      : Future.value(null);

  /// Selects one process network under the existing native activation owner.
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
    networkSwitchFailed = false;
    _settingsNamePresentation = null;
    ++_inventoryEpoch;
    inventoryBusy = false;
    notifyListeners();
    var committed = false;
    try {
      final selected = await _network.switchTo(target, session: session);
      committed = true;
      if (!_active && !_disposed) await (_resume ??= Completer<void>()).future;
      if (_disposed ||
          !_operationIsCurrent(lease) ||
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
      _setupCleanupFault = false;
      _privateOwner.resetCleanupFailure();
      _clearUnifiedScanFailure();
      recoveryMessage = null;
      phraseMessage = null;
      passphraseMessage = null;
      _coldEntryAttempted = false;
      _networkVerified = true;
      // The network owner still fences actions. Keep this same vault's public
      // presentation until the target inventory/context is observed atomically.
      final observed = await _vault.inventory();
      if (_disposed || !_operationIsCurrent(lease) || route != _state.stamp) {
        return;
      }
      inventory = observed;
      if (observed.state == VaultState.empty) {
        _dispatch(AppEvent.networkEmpty);
      } else if (observed.state == VaultState.locked) {
        _establishedProfile = observed.profile;
        if (_disposed || !_operationIsCurrent(lease) || route != _state.stamp) {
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
      if (!_disposed && _operationIsCurrent(lease)) {
        networkSwitchFailed = failure.code != 'vault_cancelled';
      }
      if (!_disposed &&
          _operationIsCurrent(lease) &&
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
        }
        if (committed || failure is NetworkActivationUncertain) {
          inventory = null;
          _invalidateAccountName();
        }
        _ownCustodyFault = CustodyFault.fromCode(
          failure.code,
          diagnostic: failure.diagnostic,
        );
        _entryInspectionFailure = _EntryInspectionFailure.fromNative(failure);
        _dispatch(AppEvent.storageFault);
      }
    } finally {
      if (_networkOperationId == operation) {
        _networkOperationId = null;
      }
      _settleOperation(lease, PrivateCloseOutcome.released);
      notifyListeners();
    }
    if (!_disposed && hasLockedVault) {
      // A cancelled biometric check can settle before its inactive OS prompt
      // returns. Public metadata reads must wait for the same foreground vault.
      final walletEpoch = _walletEntryEpoch;
      if (!_active) await (_resume ??= Completer<void>()).future;
      if (_disposed || walletEpoch != _walletEntryEpoch || !hasLockedVault) {
        return;
      }
      await _loadPresentationForVerifiedVault();
    }
  }

  bool _networkVerified = false;
  RecoveryProfile? selectedProfile;
  AppMessage? _recoveryMessage;
  Object _recoveryMessageOccurrence = Object();
  Object? _acknowledgedRecoveryAttention;
  Object? _acknowledgedResponseAttention;
  AppMessage? get recoveryMessage => _recoveryMessage;
  set recoveryMessage(AppMessage? value) {
    if (value == _recoveryMessage) return;
    _recoveryMessage = value;
    _recoveryMessageOccurrence = Object();
  }

  /// Mirrors existing notice priority without consuming a custody/result flag.
  HomeAttention? get pendingHomeAttention {
    if (homeAccessUnavailable) return null;
    if (_unifiedScanFailureNotice case final failure?) {
      return HomeAttention(
        kind: HomeAttentionKind.scanFailure,
        occurrence: failure,
        controllerMessage: failure.message,
        supportCode: failure.supportCode,
      );
    }
    final recoveryPending =
        recoveryMessage != null &&
        recoveryMessage != AppMessage.setupCompleted &&
        !identical(_acknowledgedRecoveryAttention, _recoveryMessageOccurrence);
    HomeAttention recovery() => HomeAttention(
      kind: HomeAttentionKind.recovery,
      occurrence: _recoveryMessageOccurrence,
      appMessage: recoveryMessage,
    );
    if (recoveryPending &&
        const {
          AppMessage.accountQrPresentationFailed,
          AppMessage.remainingRequestsCancelled,
          AppMessage.phraseScreenshotExposure,
        }.contains(recoveryMessage)) {
      return recovery();
    }
    final response = requests.unconfirmedAttentionOccurrence;
    if (response != null &&
        !identical(response, _acknowledgedResponseAttention)) {
      return HomeAttention(
        kind: HomeAttentionKind.unconfirmed,
        occurrence: response,
        controllerMessage: requests.unconfirmedResponseMessageForCurrent,
      );
    }
    return recoveryPending ? recovery() : null;
  }

  /// An exact visible sheet was dismissed. A later occurrence remains pending.
  void acknowledgeHomeAttention(HomeAttention shown) {
    if (_disposed) return;
    switch (shown.kind) {
      case HomeAttentionKind.scanFailure:
        if (identical(shown.occurrence, _unifiedScanFailureNotice)) {
          dismissUnifiedScanFailure();
        }
      case HomeAttentionKind.recovery:
        if (!identical(shown.occurrence, _recoveryMessageOccurrence)) return;
        _acknowledgedRecoveryAttention = shown.occurrence;
        if (recoveryMessageDismissible) recoveryMessage = null;
      case HomeAttentionKind.unconfirmed:
        if (!identical(
          shown.occurrence,
          requests.unconfirmedAttentionOccurrence,
        )) {
          return;
        }
        _acknowledgedResponseAttention = shown.occurrence;
    }
    notifyListeners();
  }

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
  bool get preparingWalletEntry =>
      _inventoryFlight?.presentationDeadline != null;
  bool get recoveryBusy => _privateOwner.isKind(PrivateOperationKind.recovery);
  // Native dismissal must uncover ground, not the obsolete protection page,
  // while the completed setup's existing inventory proof is still in flight.
  // This is presentation only: admission, cleanup and inventory are unchanged.
  bool get recoveryPresentationCovered =>
      _additionPresentationCovered ||
      (recoveryBusy && setupFlow.publicFrame == null) ||
      (_expectedCreatedProfile != null &&
          const {AppStage.checklist, AppStage.protection}.contains(stage));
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
  bool get phraseFromStorage => _phraseOrigin == AppStage.storageBlocked;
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
  bool get accountBiometricPolicyChanged =>
      isBiometricPolicyChangeAppMessage(accountMessage);
  String? _accountId;
  int _accountEpoch = 0;
  Timer? _accountTimeout;
  Duration? _accountDisplayDeadline;
  bool get _accountClosing =>
      _privateOwner.isKind(PrivateOperationKind.account) &&
      _privateOwner.current!.phase == PrivateOperationPhase.closing;
  var _navigationEpoch = 0;
  var _privateRouteEpoch = 0;
  var _inventoryEpoch = 0;
  int? _emptyEntryInspectionEpoch;
  var _completedInventorySerial = 0;
  var _accountNameEpoch = 0;
  int? _presentationRefreshEpoch;
  var _accountNameAvailable = false;
  String? _returnVaultName;
  var _homePresentationSettled = false;
  ({AccountDisplayName name, int networkEpoch})? _settingsNamePresentation;
  bool connectionIntroductionPending = false;
  var _disposed = false;
  var _active = true;
  bool _foregroundReadPending = false;
  // A real foreground whose route could not refresh. Only that route's exit
  // drains it; a later transient resume never replays it.
  bool _foregroundReadDeferred = false;
  int _seenSigningReadSerial = 0;
  int _seenBiometricPolicyChangeSerial = 0;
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
  bool get canManagePassphraseWallet =>
      !busy &&
      !extraWords.cleanupUncertain &&
      hasLockedVault &&
      stage == AppStage.shell &&
      !addresses.hasOwner &&
      _walletContext != WalletContextKind.unavailable;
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
          stage == AppStage.shell &&
          hasLockedVault &&
          homeShowsPassphraseBadge
      ? (_returnVaultName?.isNotEmpty == true ? _returnVaultName : null)
      : null;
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
  bool get accountPresentationBackgrounded => _foregroundReadPending;

  /// Display refresh observation only; grants no editing or custody authority.
  bool get accountPresentationRefreshing =>
      !_disposed &&
      _active &&
      stage == AppStage.shell &&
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
      stage == AppStage.shell;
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
  int get setupCompletionSerial => _setupCompletionSerial;
  // Record the origin when entering setup. The selected-wallet count can be
  // read only after an exact viewing session opens.
  bool get setupCompletedFirstWallet => _setupCompletedFirstWallet;
  bool _setupCompletedFirstWallet = false;
  bool _homeIntroductionPending = false;
  bool get homeIntroductionPending => _homeIntroductionPending;
  void acknowledgeHomeIntroduction() {
    if (!_homeIntroductionPending) return;
    _homeIntroductionPending = false;
    notifyListeners();
  }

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
    if (_selectionDraining ||
        _privacyUnavailable ||
        _sessionLockFailed ||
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
      _capacityBusy ||
      networkBusy ||
      autoLock.changing ||
      oneTimeAddressVerification.changing ||
      pqTransparentSigning.changing ||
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
      !_selectionDraining &&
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
      !hasPassphraseWallet &&
      !homeConnectionBlocked &&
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
      (_additionWelcome && _walletEntryState == WalletEntryState.opened) ||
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

  bool get isActive => !_disposed && _active;

  void setActive(bool active) {
    if (_disposed) return;
    _active = active;
    if (!active) {
      ++_capacityEpoch;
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
      _discardClosedSessionRequestNotice();
      // This foreground owns the background observation, even when its route
      // cannot refresh. Do not replay it after a later native prompt resumes.
      final foregroundReadPending = _foregroundReadPending;
      _foregroundReadPending = false;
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
        if (foregroundReadPending) {
          _foregroundReadDeferred = false;
          unawaited(_refreshSessionInventory());
        } else {
          unawaited(_drainInventory());
        }
      } else if (foregroundReadPending) {
        _foregroundReadDeferred = true;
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

  Future<void> inspectStorage() => _selectionDraining || privacyLockFailure
      ? _lockAndEnterWallet()
      : _requestInventory(_InventoryReason.manualRetry, authenticate: true);

  bool _failureRetryInFlight = false;
  bool _failureRetryFailed = false;
  bool get failureRetryFailed => _failureRetryFailed;
  // After confirmed Lock, the existing native-admitted fresh entry owns input.
  // Keep the public checking frame until that entry starts, never over it.
  bool get failureRetryChecking =>
      _failureRetryInFlight && !_inventoryAuthenticating;
  bool get canRetryFailure =>
      !_disposed &&
      _active &&
      privacyLockFailure &&
      !_failureRetryInFlight &&
      !_failureRetryFailed &&
      !walletEntryBusy &&
      !inventoryBusy &&
      _privateOwner.isIdle;

  Future<void> retryFailure() async {
    if (!canRetryFailure) return;
    final previousEntryFailure = _entryInspectionFailure;
    _failureRetryInFlight = true;
    notifyListeners();
    try {
      await inspectStorage();
    } finally {
      if (!_disposed) {
        _failureRetryInFlight = false;
        final entryCancelledThisAttempt =
            !identical(_entryInspectionFailure, previousEntryFailure) &&
            _entryInspectionFailure?.classificationCode ==
                VaultInspectionCode.inspectionCancelled;
        _failureRetryFailed =
            privacyLockFailure ||
            _privacyUnavailable ||
            (stage == AppStage.storageBlocked && !entryCancelledThisAttempt);
        notifyListeners();
      }
    }
  }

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

  AppMessage? walletSecurityMessage;
  int _walletSecuritySettingsRevision = 0;

  int get walletSecuritySettingsRevision => _walletSecuritySettingsRevision;

  bool get canManageWalletSecurity =>
      canManageWallet && section == AppSection.settings && !hasPassphraseWallet;
  bool get canReadWalletUnlockSettings =>
      canManageWallet && section == AppSection.settings;

  /// The open vault's own log, standard or extra-word; both use the same screen.
  bool get canReadSecurityLog =>
      canManageWallet && section == AppSection.settings;

  ({_SettingsPresentationKey key, SettingsPresentation value})?
  _settingsPresentation;
  Object? _settingsNavigation;
  static const _settingsPreparationBudget = Duration(milliseconds: 300);

  _SettingsPresentationKey get _settingsPresentationKey => (
    wallet: walletPresentationEpoch,
    security: walletSecuritySettingsRevision,
    context: _sessionRevision,
    selection: WalletSelectionController.latest,
  );

  SettingsPresentation? get settingsPresentation =>
      !_disposed &&
          _active &&
          hasViewingContext &&
          _settingsPresentation?.key == _settingsPresentationKey
      ? _settingsPresentation?.value
      : null;

  Future<bool> _prepareSettingsPresentation() async {
    if (!canManageWallet) return false;
    if (settingsPresentation != null) return true;
    final key = _settingsPresentationKey;
    final route = _state.stamp;
    final navigation = _navigationEpoch;
    final selectedSection = section;
    final session = securityLogSession;
    Future<T?> read<T>(Future<T> Function() load) async {
      try {
        return await load();
      } catch (_) {
        return null;
      }
    }

    // Read-only local facts settle on the existing screen. They grant no
    // native authorization and are published only for the same presentation.
    final unlock = read(_vault.readUnlockSettings);
    final signing = hasPassphraseWallet
        ? Future<VaultSigningSettings?>.value()
        : read(_vault.readSigningSettings);
    final version = AppVersionClient().read();
    final events = session == null
        ? Future<List<SecurityLogEvent>?>.value()
        : read(() => securityLog.read(session));
    final value = (
      unlock: await unlock,
      signing: await signing,
      version: await version,
      securityLogSession: session,
      securityEvents: await events,
    );
    if (!canManageWallet ||
        key != _settingsPresentationKey ||
        route != _state.stamp ||
        navigation != _navigationEpoch ||
        selectedSection != section) {
      return false;
    }
    _settingsPresentation = (key: key, value: value);
    return true;
  }

  Future<void> openSettings() async {
    if (!canManageWallet || _settingsNavigation != null) return;
    final key = _settingsPresentationKey;
    final route = _state.stamp;
    final navigation = _navigationEpoch;
    final selectedSection = section;
    final token = Object();
    _settingsNavigation = token;
    try {
      var expired = false;
      final prepared = await _prepareSettingsPresentation().timeout(
        _settingsPreparationBudget,
        onTimeout: () {
          expired = true;
          return false;
        },
      );
      if ((prepared || expired) &&
          identical(_settingsNavigation, token) &&
          canManageWallet &&
          key == _settingsPresentationKey &&
          route == _state.stamp &&
          navigation == _navigationEpoch &&
          selectedSection == section) {
        selectSection(AppSection.settings);
      }
    } finally {
      if (identical(_settingsNavigation, token)) _settingsNavigation = null;
    }
  }

  Future<VaultUnlockSettings?> readVaultUnlockSettings() async {
    if (!canReadWalletUnlockSettings) return null;
    _settingsPresentation = null;
    final epoch = walletPresentationEpoch;
    final revision = _walletSecuritySettingsRevision;
    final route = _state.stamp;
    try {
      final settings = await _vault.readUnlockSettings();
      return canReadWalletUnlockSettings &&
              epoch == walletPresentationEpoch &&
              revision == _walletSecuritySettingsRevision &&
              route == _state.stamp
          ? settings
          : null;
    } on NativeFailure {
      return null;
    }
  }

  Future<VaultSigningSettings?> readVaultSigningSettings() async {
    if (!canManageWalletSecurity) return null;
    _settingsPresentation = null;
    final epoch = walletPresentationEpoch;
    final revision = _walletSecuritySettingsRevision;
    final route = _state.stamp;
    try {
      final settings = await _vault.readSigningSettings();
      return canManageWalletSecurity &&
              epoch == walletPresentationEpoch &&
              revision == _walletSecuritySettingsRevision &&
              route == _state.stamp
          ? settings
          : null;
    } on NativeFailure {
      return null;
    }
  }

  Future<VaultSigningSettings?> configureVaultSigningSettings(
    VaultSigningPolicy policy, {
    Future<void>? resultPresentation,
  }) async {
    if (!canManageWalletSecurity) return null;
    final lease = _beginOperation(
      PrivateOperationKind.vaultSigningSettings,
      resultPresentation: resultPresentation,
    );
    if (lease == null) return null;
    final epoch = walletPresentationEpoch;
    final route = _state.stamp;
    final revision = ++_walletSecuritySettingsRevision;
    walletSecurityMessage = null;
    notifyListeners();
    bool ownsCurrent() =>
        !_disposed &&
        _operationIsCurrent(lease) &&
        epoch == walletPresentationEpoch &&
        revision == _walletSecuritySettingsRevision &&
        route == _state.stamp;
    bool isCurrent() => _active && ownsCurrent();
    var outcome = PrivateCloseOutcome.released;
    var reload = false;
    try {
      await _vault.configureSigningSettings(policy);
      reload = isCurrent();
    } on NativeFailure catch (failure) {
      final info = NativeFailureInfo(failure);
      if (info.scope != NativeFaultScope.operation || !info.terminal) {
        outcome = PrivateCloseOutcome.failed;
        if (isCurrent()) {
          _ownCustodyFault = CustodyFault.fromCode(
            failure.code,
            diagnostic: failure.diagnostic,
          );
          _entryInspectionFailure = _EntryInspectionFailure.fromNative(failure);
          _dispatch(AppEvent.storageFault, from: route);
        }
      } else if (ownsCurrent()) {
        if (!info.cancelled) {
          walletSecurityMessage = AppMessage.vaultBiometricsChangeFailed;
          rethrow;
        }
        reload = true;
      }
    } finally {
      _settleOperation(lease, outcome);
      if (!_disposed) notifyListeners();
    }
    return reload &&
            epoch == walletPresentationEpoch &&
            revision == _walletSecuritySettingsRevision &&
            route == _state.stamp
        ? readVaultSigningSettings()
        : null;
  }

  Future<void> changeVaultCredential({Future<void>? resultPresentation}) =>
      _configureWalletSecurity(resultPresentation: resultPresentation);

  Future<void> configureVaultBiometrics({
    String? biometricName,
    Future<void>? resultPresentation,
  }) => _configureWalletSecurity(
    biometrics: true,
    biometricName: biometricName,
    resultPresentation: resultPresentation,
  );

  Future<void> _configureWalletSecurity({
    bool biometrics = false,
    String? biometricName,
    Future<void>? resultPresentation,
  }) async {
    if (!canManageWalletSecurity) return;
    final lease = _beginOperation(
      biometrics
          ? PrivateOperationKind.vaultBiometrics
          : PrivateOperationKind.passcodeChange,
      resultPresentation: resultPresentation,
    );
    if (lease == null) return;
    final operationId = biometrics ? null : newPrivateOperationId();
    ++_walletSecuritySettingsRevision;
    final route = _state.stamp;
    walletSecurityMessage = null;
    notifyListeners();
    bool isCurrent() =>
        !_disposed && _operationIsCurrent(lease) && route == _state.stamp;
    var outcome = PrivateCloseOutcome.released;
    try {
      if (operationId == null) {
        await _vault.configureBiometrics();
      } else {
        PasscodeChangeOutcome change;
        try {
          change = await _vault.changePasscode(operationId);
        } on NativeFailure catch (failure) {
          if (NativeFailureInfo(failure).terminal) rethrow;
          change = await _vault.cancelPasscodeChange(operationId);
        }
        if (isCurrent() && change == PasscodeChangeOutcome.changed) {
          walletSecurityMessage ??= AppMessage.vaultCredentialChanged;
          unawaited(_refreshWalletSummary());
        }
      }
    } on NativeFailure catch (failure) {
      final info = NativeFailureInfo(failure);
      if (info.scope != NativeFaultScope.operation || !info.terminal) {
        outcome = PrivateCloseOutcome.failed;
        if (isCurrent()) {
          _ownCustodyFault = CustodyFault.fromCode(
            failure.code,
            diagnostic: failure.diagnostic,
          );
          _entryInspectionFailure = _EntryInspectionFailure.fromNative(failure);
          _dispatch(AppEvent.storageFault, from: route);
        }
      } else if (isCurrent() && !info.cancelled) {
        walletSecurityMessage = biometrics
            ? biometricChangeFailedAppMessage(biometricName)
            : AppMessage.vaultCredentialChangeFailed;
      }
    } finally {
      _settleOperation(lease, outcome);
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> lockWallet() => _lockAndEnterWallet(publicAction: true);
  Future<void> addWallet() async {
    if (!canManageWallet) return;
    _consumeSetupCompletedMessage();
    _additionWelcome = true;
    _additionIntroduction = true;
    section = AppSection.home;
    _dispatch(AppEvent.walletSetup);
    notifyListeners();
  }

  void continueAdditionIntroduction() {
    if (!showingAdditionIntroduction || busy) return;
    _additionIntroduction = false;
    notifyListeners();
  }

  void _backFromOpenAdditionWelcome() {
    _additionIntroduction = false;
    _additionWelcome = false;
    section = AppSection.settings;
    _dispatch(AppEvent.walletSetupReturned);
    notifyListeners();
  }

  Future<void> closeWalletFull() async {
    if (_disposed ||
        !_active ||
        (busy &&
            !(_walletEntryState == WalletEntryState.adding &&
                _privateOwner.isIdle)) ||
        (stage != AppStage.walletFull &&
            !(stage == AppStage.welcome && hasWalletAdditionRoute))) {
      return;
    }
    if (stage == AppStage.welcome &&
        _additionWelcome &&
        _walletEntryState == WalletEntryState.opened) {
      _backFromOpenAdditionWelcome();
      return;
    }
    if (_additionWelcome && _walletEntryState == WalletEntryState.opened) {
      _additionWelcome = false;
      section = AppSection.settings;
      _dispatch(AppEvent.walletSetupReturned);
      notifyListeners();
      return;
    }
    if (_walletEntryState == WalletEntryState.adding) {
      await _lockAndEnterWallet();
      return;
    }
    _walletEntryState = WalletEntryState.closed;
    _dispatch(AppEvent.walletEntryClosed);
    _pendingInventory = (
      reason: _InventoryReason.coldEntry,
      authenticate: false,
    );
    await _drainInventory();
  }

  /// Drops display caches and publication epochs, without editing stored metadata
  /// or abandoning native owners that still have to drain.
  void _retireWalletPresentation({bool forAddition = false}) {
    _explicitLockPresentation = false;
    _closingPassphrasePresentation = false;
    _settingsPresentation = null;
    _settingsNavigation = null;
    _preparationSettingsVisit = null;
    _walletSummary = null;
    _displayIdentity = null;
    _additionWelcome = false;
    if (!forAddition) {
      ++_additionIntentEpoch;
      _additionTransferInFlight = false;
      _additionPresentationCovered = false;
      _additionCancelRequested = false;
    }
    _walletEntryState = WalletEntryState.closed;
    _emptyEntryInspectionEpoch = null;
    ++_walletEntryEpoch;
    ++_inventoryEpoch;
    ++_navigationEpoch;
    ++_privateRouteEpoch;
    _pendingInventory = null;
    _inventoryAuthenticationEpoch = null;
    inventoryBusy = false;
    _coldEntryAttempted = false;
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
    networkSwitchFailed = false;
    retirementMessage = null;
    walletSecurityMessage = null;
    recoveryMessage = null;
    _clearUnifiedScanFailure();
    section = AppSection.home;
  }

  Future<void> _lockAndEnterWallet({bool publicAction = false}) async {
    if (!_selectionDraining &&
        !privacyLockFailure &&
        !hasWalletAdditionRoute &&
        !canManageWallet) {
      return;
    }
    if (_disposed || !_active || walletEntryBusy || !_privateOwner.isIdle) {
      return;
    }
    final lease = _beginOperation(PrivateOperationKind.walletLock);
    if (lease == null) return;
    _retireWalletPresentation();
    _explicitLockPresentation = true;
    _dispatch(AppEvent.walletEntryClosed);
    final epoch = _walletEntryEpoch;
    notifyListeners();
    // The frame optimization is optional and bounded from retirement, not
    // from eventual native admission. Cleanup and OS protection never wait on it.
    final painted = publicAction && prepareExplicitLock != null
        ? Future<bool>.sync(prepareExplicitLock!)
              .timeout(
                const Duration(milliseconds: 100),
                onTimeout: () => false,
              )
              .catchError((Object _) => false)
        : Future<bool>.value(false);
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
      final sessionBeforeLock = _sessionRevision;
      try {
        final publicFramePainted = await painted;
        await _vault.lockWallet(
          publicFramePainted:
              publicFramePainted &&
              preparingExplicitLock &&
              epoch == _walletEntryEpoch,
        );
      } on NativeFailure catch (failure) {
        final completedNativeLock =
            _session?.selection == SessionSelection.locked &&
            _sessionRevision > sessionBeforeLock;
        if (failure.code != 'vault_busy' ||
            (!_selectionDraining && !completedNativeLock)) {
          rethrow;
        }
        await _settledSession();
      }
      if (_session?.selection != SessionSelection.locked ||
          _privacyUnavailable ||
          _sessionLockFailed) {
        throw const NativeFailure('wallet_lock_unconfirmed');
      }
      locked = true;
      if (_disposed || epoch != _walletEntryEpoch) return;
      _emptyEntryInspectionEpoch = epoch;
      if (!_active) return;
      requests.acceptVerifiedWalletLock();
      await _vault.verifyNetwork();
      if (_disposed || !_active || epoch != _walletEntryEpoch) return;
      inventory = null;
      _dispatch(AppEvent.walletEntryClosed);
      _pendingInventory = (
        reason: _InventoryReason.coldEntry,
        authenticate: false,
      );
    } catch (_) {
      if (!_disposed && epoch == _walletEntryEpoch) {
        // This is failed command presentation. Rust's snapshot still owns
        // whether a fence/fault exists; Retry sends a fresh native command.
        if (!locked) {
          _pendingInventory = null;
        }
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

  Future<bool> _beginSetupAddition() async {
    if (_walletEntryState == WalletEntryState.adding) return true;
    if (!_additionWelcome) return true; // Initial empty-store setup.
    if (_disposed ||
        !_active ||
        _walletEntryState != WalletEntryState.opened ||
        !_privateOwner.isIdle) {
      return false;
    }
    final lease = _beginOperation(PrivateOperationKind.walletLock);
    if (lease == null) return false;
    final intent = ++_additionIntentEpoch;
    _additionTransferInFlight = true;
    _additionPresentationCovered = true;
    _additionCancelRequested = false;
    notifyListeners();
    bool current() =>
        !_disposed &&
        intent == _additionIntentEpoch &&
        !_privacyUnavailable &&
        !_sessionLockFailed &&
        _privateOwner.owns(lease);
    try {
      await requests.close(terminal: true);
      await addresses.close();
      await unified.close();
      if (!current()) return false;
      if (!_active) throw const NativeFailure('vault_inactive');
      if (requests.hasCleanupFault ||
          addresses.hasCleanupFault ||
          unified.hasCleanupFault) {
        throw const NativeFailure('wallet_lock_unconfirmed');
      }
      var publicFramePainted = false;
      if (_canWaitForHiddenFrame) {
        try {
          publicFramePainted =
              await (() async {
                // The first frame removes any entrance fade and makes the same
                // opaque Welcome inert. The second completes its painted frame.
                await _waitForHiddenFrame();
                await _waitForHiddenFrame();
                return true;
              })().timeout(
                const Duration(milliseconds: 100),
                onTimeout: () => false,
              );
        } catch (_) {
          publicFramePainted = false;
        }
        if (!current()) return false;
        if (!_active) throw const NativeFailure('vault_inactive');
        publicFramePainted = publicFramePainted && preparingAdditionFromWelcome;
      }
      // Only the opaque public Welcome paint is retained.
      // The hint never grants authority or releases an existing native cover.
      final result = await _vault.beginWalletAddition(
        publicFramePainted: publicFramePainted,
      );
      if (!current()) return false;
      if (!_active) throw const NativeFailure('vault_inactive');
      if (result == WalletAdditionResult.full) {
        // Native rechecks capacity before issuing/locking. A retirement here
        // would contradict its ACK and must never resurrect a retired wallet.
        if (_walletEntryState != WalletEntryState.opened || !_additionWelcome) {
          throw const NativeFailure('wallet_lock_unconfirmed');
        }
        _additionTransferInFlight = false;
        _additionPresentationCovered = false;
        if (_additionCancelRequested) {
          _additionCancelRequested = false;
          _additionWelcome = false;
          section = AppSection.settings;
          _dispatch(AppEvent.walletSetupReturned);
        } else {
          _dispatch(AppEvent.walletCapacityReached);
        }
        return false;
      }
      if (_walletEntryState != WalletEntryState.adding) {
        _retireWalletPresentation(forAddition: true);
        _walletEntryState = WalletEntryState.adding;
      }
      requests.acceptVerifiedWalletLock();
      return !_additionCancelRequested;
    } catch (_) {
      if (current()) {
        await _revokeFailedSetupAddition();
      }
      return false;
    } finally {
      final cancelled = current() && _additionCancelRequested;
      _settleOperation(lease, PrivateCloseOutcome.released);
      if (cancelled) {
        await _lockAndEnterWallet();
      }
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _revokeFailedSetupAddition() async {
    // The transfer may have succeeded before its result became unavailable.
    // Revoke the native one-use authority now, under the existing operation,
    // rather than relying on a later Flutter lifecycle or retry to issue Lock.
    try {
      await _vault.lockWallet();
    } catch (_) {
      // The snapshot retains the actual fence/fault; show the uncertain reply.
    }
    if (_disposed) return;
    _retireWalletPresentation();
    // An unconfirmed addition cleanup has the same retry owner as failed Lock.
    _inventoryRequiresAuthentication = true;
    recoveryMessage = AppMessage.custodyCleanupUncertain;
    _dispatch(AppEvent.storageFault);
    if (!_active) {
      _pendingInventory = (
        reason: _InventoryReason.coldEntry,
        authenticate: false,
      );
    }
  }

  void _setupAdditionRouteReady() {
    _additionTransferInFlight = false;
    _additionPresentationCovered = false;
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

  bool get _inventoryDrainReady =>
      !(_disposed ||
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
          addresses.hasCleanupFault) &&
      !(_selectionDraining || _privacyUnavailable || _sessionLockFailed);

  Future<void> _drainInventory({bool routeExit = false}) async {
    // A deferred foreground read starts only from a restored Home/Settings
    // surface; from another origin it would replace that origin.
    if (routeExit &&
        _foregroundReadDeferred &&
        stage == AppStage.shell &&
        _inventoryDrainReady) {
      _pendingInventory ??= (
        reason: _InventoryReason.foreground,
        authenticate: false,
      );
    }
    if (_pendingInventory == null || !_inventoryDrainReady) return;
    final request = _pendingInventory!;
    _pendingInventory = null;
    final flight = _InventoryFlight(request);
    _inventoryFlight = flight;
    late final _InventoryReadOutcome outcome;
    try {
      outcome = await _readInventory(authenticate: request.authenticate);
    } finally {
      final retained =
          identical(_inventoryFlight, flight) &&
          flight.presentationDeadline != null;
      if (identical(_inventoryFlight, flight)) _inventoryFlight = null;
      flight.presented();
      if (retained && !_disposed) notifyListeners();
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
        if (observed?.state == VaultState.empty &&
            _emptyEntryInspectionEpoch == _walletEntryEpoch) {
          // A completed Lock may retain its native cover after an interrupted
          // release. EMPTY still needs an exact native inspect/Welcome handoff.
          await enter();
        } else if (observed?.state == VaultState.locked &&
            custodyFault == null &&
            (_walletEntryState != WalletEntryState.opened ||
                _expectedCreatedProfile != null) &&
            (_walletEntryState != WalletEntryState.adding ||
                _expectedCreatedProfile != null)) {
          if (!_coldEntryAttempted || _expectedCreatedProfile != null) {
            await enter();
          } else {
            caughtFailure = const NativeFailure('vault_cancelled');
            failureCode = VaultInspectionCode.inspectionCancelled;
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
      _inventoryAuthenticationEpoch = null;
    }
    if (_disposed || !_active || epoch != _inventoryEpoch) {
      if (entryRequested && !_disposed && _active && !inventoryBusy) {
        unawaited(refreshInventory());
      }
      return _InventoryReadOutcome.stale;
    }
    inventoryBusy = false;
    // A saved setup must not remain under its ground cover after a deferred
    // proof. Use the existing storage problem and deliberate retry below;
    // other deferred observations still wait for a real owner/lifecycle event.
    final setupProofPending =
        _expectedCreatedProfile != null &&
        const {AppStage.checklist, AppStage.protection}.contains(route.stage);
    // A completed PIN presentation refusal has an actionable entry result,
    // even if there is no new foreground event to trigger an observation.
    final inactivePasscodeRefusal =
        entryRequested &&
        settledFailure?.code == 'vault_inactive' &&
        failureDiagnostic?.phase == 'inventory' &&
        failureDiagnostic?.reason == 'inactive';
    if (settledFailure != null &&
        NativeFailureInfo(settledFailure).deferred &&
        !setupProofPending &&
        !inactivePasscodeRefusal) {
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
    if (_privacyUnavailable) {
      // A completed read cannot publish Welcome/Home while native still
      // reports unavailable. The initial unknown has now become a real fault.
      if (settledFailure case final CustodyFault fault) {
        _ownCustodyFault ??= fault;
      }
      _showSessionFault();
      ++_completedInventorySerial;
      notifyListeners();
      return _InventoryReadOutcome.completed;
    }
    if (entryRequested && settledFailure == null) {
      _emptyEntryInspectionEpoch = null;
    }
    if (openedProof && settledFailure == null) {
      _walletEntryState = WalletEntryState.opened;
      passphraseMessage = null;
      accountMessage = null;
      phraseMessage = null;
    } else if (entryRequested) {
      _walletEntryState = WalletEntryState.closed;
      ++_walletEntryEpoch;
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
          VaultInspectionCode.inspectionCancelled,
          VaultInspectionCode.inspectionDenied,
          VaultInspectionCode.inspectionExpired,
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
        _homeIntroductionPending = _setupCompletedFirstWallet;
        connectionIntroductionPending = true;
        section = AppSection.home;
        _dispatch(AppEvent.inventoryReady);
        recoveryMessage = null;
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
    // Any successful authoritative read after the deferral has observed the
    // post-background state; no later route exit may repeat it.
    if (settledFailure == null) _foregroundReadDeferred = false;
    ++_completedInventorySerial;
    notifyListeners();
    return _InventoryReadOutcome.completed;
  }

  Future<bool> _loadPresentationForVerifiedVault() async {
    if (hasPassphraseWallet) {
      final context = _walletIdentity;
      if (walletDisplayIdentity == null &&
          !await _refreshWalletDisplayIdentity(attempts: 2)) {
        if (!_disposed && _active && context == _walletIdentity) {
          final lease = _beginOperation(PrivateOperationKind.passphrase);
          if (lease != null) {
            try {
              await _closeUnnamedHiddenContext(context);
            } catch (_) {
              // Failed native cleanup blocks custody below; never paint it.
            } finally {
              _settleOperation(lease, PrivateCloseOutcome.released);
              _blockAfterCleanup();
            }
          }
        }
        if (!_disposed &&
            _active &&
            hasLockedVault &&
            _walletContext == WalletContextKind.base) {
          return _loadPresentationForVerifiedVault();
        }
        return false;
      }
      if (_disposed || !_active || context != _walletIdentity) return false;
      unawaited(_refreshWalletSummary(refreshDisplay: false));
      // This account has its own native derived identity and name. Never read
      // the base profile store from this viewing session.
      _settingsNamePresentation = null;
      _accountNameAvailable = false;
      _homePresentationSettled = true;
      return true;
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
        stage != AppStage.shell ||
        !hasLockedVault) {
      return false;
    }
    _accountNameAvailable = loaded && !accountNames.busy;
    _homePresentationSettled = true;
    var projectionReady = true;
    if (accountNames.value.isDefault && walletDisplayIdentity == null) {
      final context = _walletIdentity;
      final presentation = walletPresentationEpoch;
      _basePersonaFailure = null;
      notifyListeners();
      projectionReady = await _refreshWalletDisplayIdentity(attempts: 2);
      if (_disposed ||
          !_active ||
          epoch != _accountNameEpoch ||
          context != _walletIdentity ||
          presentation != walletPresentationEpoch) {
        return false;
      }
      if (!projectionReady) {
        _basePersonaFailure = (epoch: presentation, context: context);
      }
      if (projectionReady && _homePresentationRefreshFailed) {
        _completeHomePresentationRefresh();
      }
      unawaited(_refreshWalletSummary(refreshDisplay: false));
    } else {
      // An optional ID/avatar lookup must not hide a confirmed saved alias.
      unawaited(
        _refreshWalletSummary(refreshDisplay: !accountNames.value.isDefault),
      );
    }
    notifyListeners();
    return loaded && !accountNames.busy && projectionReady;
  }

  void _invalidateAccountName({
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
        networkEpoch: signerNetworkState.epoch,
      );
    }
    accountAvatars.invalidate(preservePresentation: preserveAvatarPresentation);
    if (!preserveHomePresentation) {
      _returnVaultName = null;
      _clearHomePresentation();
      _homePresentationSettled = false;
    }
    ++_accountNameEpoch;
    _accountNameAvailable = false;
    if (notify && !_disposed) notifyListeners();
  }

  void _retainHomePresentationForForegroundRefresh() {
    if (stage != AppStage.shell || !hasLockedVault || !hasViewingContext) {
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

  void _completeHomePresentationRefresh() {
    if (!hasViewingContext || stage != AppStage.shell || !hasLockedVault) {
      _clearHomePresentation();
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
    // A missing write ACK revokes edit/read admission, not the last confirmed
    // same-wallet Home paint. A fresh read settles the actual stored result.
    _invalidateAccountName(
      notify: true,
      preserveHomePresentation: true,
      preserveAvatarPresentation: true,
    );
  }

  Future<void> _refreshContextAfterRefusal() async {
    // The result's preceding snapshot has already revoked the old echo.
    _clearHomePresentation();
    if (!_disposed) notifyListeners();
  }

  Future<void> openPassphraseWallet() => _changePassphraseWallet(close: false);

  Future<void> closePassphraseWallet() => _changePassphraseWallet(close: true);

  void _expirePassphrasePresentation(int epoch, PrivateOperationLease lease) {
    if (_disposed || epoch != _passphraseEpoch) return;
    // Native closure already completed. Retire only its unadopted public
    // successor; a late status/name/inventory read cannot publish over Retry.
    ++_passphraseEpoch;
    _passphraseId = null;
    final flight = _inventoryFlight;
    _inventoryFlight = null;
    flight?.presented();
    _retireWalletPresentation();
    _settleOperation(lease, PrivateCloseOutcome.released);
    _inventoryRequiresAuthentication = true;
    _entryInspectionFailure = _EntryInspectionFailure.fromNative(
      const NativeFailure('vault_expired'),
    );
    _dispatch(AppEvent.storageFault);
    ++_completedInventorySerial;
    extraWords.release();
    notifyListeners();
  }

  Future<void> _changePassphraseWallet({required bool close}) async {
    if (!canManagePassphraseWallet ||
        close != hasPassphraseWallet ||
        (!close && homeConnectionBlocked)) {
      return;
    }
    if (requests.hasOwner) {
      await requests.close(terminal: true);
      if (!canManagePassphraseWallet ||
          close != hasPassphraseWallet ||
          (!close && homeConnectionBlocked)) {
        return;
      }
    }
    final lease = _beginOperation(PrivateOperationKind.passphrase);
    if (lease == null) return;
    if (close) {
      _retainHomePresentationForForegroundRefresh();
      _closingPassphrasePresentation = true;
    }
    if (!close) {
      _returnVaultName = homeWalletName;
    }
    final epoch = ++_passphraseEpoch;
    ++_accountNameEpoch;
    final id = newPrivateOperationId();
    _passphraseId = id;
    var readReturn = ProtectedReadReturn.notAttempted;
    Timer? presentationDeadline;

    _settingsNamePresentation = null;
    // The native result may return to this same base selection. Retain only
    // its confirmed paint; `allowed` hides it while the context is unavailable
    // or hidden, and selection retirement still clears it unconditionally.
    accountAvatars.invalidate(preservePresentation: true);
    passphraseMessage = null;
    _newPrivateRoute();
    notifyListeners();
    try {
      if (_disposed || epoch != _passphraseEpoch || !_active) return;
      var opened = false;
      if (close) {
        await _passphrase.close(id);
        if (!_disposed && epoch == _passphraseEpoch) {
          presentationDeadline = Timer(
            const Duration(seconds: 15),
            () => _expirePassphrasePresentation(epoch, lease),
          );
        }
      } else {
        final result = await NativeOutcome.capture(
          () => _passphrase.launch(id),
          operation: NativeOperation.passphrase,
        );
        readReturn = result.protectedReadReturn;
        opened = result.valueOrThrow == PassphraseOutcome.opened;
        if (!_disposed && epoch == _passphraseEpoch) {
          presentationDeadline = Timer(
            const Duration(seconds: 15),
            () => _expirePassphrasePresentation(epoch, lease),
          );
        }
      }
      if (_disposed ||
          epoch != _passphraseEpoch ||
          !_operationIsCurrent(lease)) {
        return;
      }
      final identity = _walletIdentity;
      final selected = identity.kind;
      if (_disposed || epoch != _passphraseEpoch) return;
      if (selected == WalletContextKind.unavailable ||
          (!close && opened && selected != WalletContextKind.passphrase) ||
          (!close && !opened && selected != WalletContextKind.base) ||
          (close && selected != WalletContextKind.base)) {
        throw const NativeFailure('invalid_passphrase_result');
      }
      if (selected == WalletContextKind.passphrase &&
          walletDisplayIdentity == null &&
          !await _refreshWalletDisplayIdentity(attempts: 2)) {
        if (_disposed ||
            !_active ||
            epoch != _passphraseEpoch ||
            identity != _walletIdentity ||
            !_operationIsCurrent(lease)) {
          return;
        }
        await _closeUnnamedHiddenContext(identity);
        throw const NativeFailure('vault_unavailable');
      }
      if (selected != WalletContextKind.passphrase) _returnVaultName = null;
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
      if (_disposed ||
          epoch != _passphraseEpoch ||
          !_operationIsCurrent(lease)) {
        return;
      }
      passphraseMessage = switch (failure.code) {
        'vault_cancelled' || 'vault_denied' =>
          failure.diagnostic == null ? null : AppMessage.walletChangeFailed,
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
      if (_disposed ||
          epoch != _passphraseEpoch ||
          !_operationIsCurrent(lease)) {
        return;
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
          if (stage == AppStage.shell &&
              (readReturn.requiresObservation || close)) {
            // Known terminal close failures still reconcile the selected
            // context. Bound that public paint too, without timing native close.
            if (close || extraWords.presented) {
              presentationDeadline ??= Timer(
                const Duration(seconds: 15),
                () => _expirePassphrasePresentation(epoch, lease),
              );
            }
            await _requestInventory(_InventoryReason.protectedReadReturn);
          }
          _closingPassphrasePresentation = false;
          extraWords.release();
          if (!_disposed) notifyListeners();
        }
      }
      presentationDeadline?.cancel();
      // A native selection transition may retire this command's paint before
      // its exact terminal reply arrives. That reply still releases its lease.
      if (!_disposed && epoch != _passphraseEpoch) {
        _settleOperation(lease, PrivateCloseOutcome.released);
      }
    }
  }

  Future<void> launchRecovery(RecoveryMode mode) async {
    if (!canAttemptRecovery) return;
    _setupResetToWelcome = false;
    try {
      await _launchRecovery(mode);
    } finally {
      _recoveryCloseTimer?.cancel();
      _recoveryCloseTimer = null;
      _recoveryClosing = false;
      _recoveryCloseDelayed = false;
      _setupResetToWelcome = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<void> _launchRecovery(RecoveryMode mode) async {
    final profile = selectedProfile!;
    final lease = _beginOperation(PrivateOperationKind.recovery);
    if (lease == null) return;
    _newPrivateRoute();
    final firstWalletSetup = !hasWalletAdditionRoute;
    final attemptEpoch = _navigationEpoch;
    _invalidateAccountName();

    recoveryMessage = null;
    notifyListeners();
    RecoveryOutcome? outcome;
    NativeFailure? presentationFailure;
    try {
      if (_disposed || !_active) return;
      outcome = await setupFlow.run(mode, profile);
      final closedWithoutSaving =
          outcome == RecoveryOutcome.cancelled ||
          outcome == RecoveryOutcome.cancelledAfterBackupExhaustion;
      // A full-screen native presenter can hide the Flutter host while owning
      // its foreground checks. Preserve its exact, drained no-save result;
      // an operation retired by actual background cannot publish setup completion.
      if (_disposed ||
          !_privateOwner.owns(lease) ||
          (!closedWithoutSaving && !_operationIsCurrent(lease))) {
        outcome = null;
        return;
      }
      if (outcome == RecoveryOutcome.completed) {
        _expectedCreatedProfile = profile;
        _setupCompletedFirstWallet = firstWalletSetup;
      } else if (outcome == RecoveryOutcome.capacityReached) {
        recoveryMessage = null;
        _dispatch(AppEvent.walletCapacityReached);
      } else if (outcome == RecoveryOutcome.cancelledAfterBackupExhaustion) {
        recoveryMessage = null;
      } else {
        recoveryMessage = null;
      }
    } on NativeFailure catch (failure) {
      if (_recoveryPresentationFailureCodes.contains(failure.code)) {
        presentationFailure = failure;
      }
      if (failure.code == 'vault_storage' || setupFlow.cleanupUncertain) {
        _setupCleanupFault = true;
      }
      if (!_disposed) {
        recoveryMessage = switch (failure.code) {
          'vault_expired' => AppMessage.setupExpired,
          'vault_denied' => AppMessage.setupIncomplete,
          'vault_inactive' => AppMessage.setupInterrupted,
          'vault_recovery_interrupted' => AppMessage.recoveryInterrupted,
          'vault_screen_capture_active' =>
            AppMessage.recoveryScreenCaptureActive,
          'vault_screenshot_taken' => AppMessage.recoveryScreenshotTaken,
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
      final completedInventoryBeforeReturn = _completedInventorySerial;
      final cancelledAdditionWelcome =
          !_disposed &&
          _active &&
          attemptEpoch == _navigationEpoch &&
          _walletEntryState == WalletEntryState.adding &&
          outcome == RecoveryOutcome.cancelled &&
          presentationFailure == null &&
          !setupFlow.cleanupUncertain &&
          !_setupCleanupFault &&
          custodyFault == null;
      if (!_disposed &&
          _walletEntryState == WalletEntryState.adding &&
          outcome != RecoveryOutcome.completed &&
          !cancelledAdditionWelcome) {
        _walletEntryState = WalletEntryState.closed;
        // A failed restore must revoke addition even if its native failure
        // arrives without a preceding session-fault event. Keep this operation
        // until Lock confirms retirement; inventory cannot race its cleanup.
        try {
          await _vault.lockWallet();
          if (_session?.selection != SessionSelection.locked ||
              _privacyUnavailable ||
              _sessionLockFailed) {
            _setupCleanupFault = true;
          }
        } catch (_) {
          _setupCleanupFault = true;
        }
        if (stage != AppStage.walletFull) _dispatch(AppEvent.walletEntryClosed);
      }
      _settleOperation(
        lease,
        setupFlow.cleanupUncertain || _setupCleanupFault
            ? PrivateCloseOutcome.failed
            : PrivateCloseOutcome.released,
      );
      if (cancelledAdditionWelcome) {
        // Native drained this attempt and issued a fresh keyless ticket.
        // Dart retains only navigation, never that ticket or an old claim.
        _additionWelcome = true;
        _additionIntroduction = false;
        _inventoryRequiresAuthentication = true;
        _pendingInventory = null;
        recoveryMessage = null;
        _dispatch(
          stage == AppStage.protection
              ? AppEvent.setupCancelled
              : AppEvent.walletSetup,
        );
        notifyListeners();
      }
      if (!_disposed && !cancelledAdditionWelcome) {
        if (setupFlow.cleanupUncertain ||
            _setupCleanupFault ||
            _privacyUnavailable) {
          // An unconfirmed owner may still hold native storage. Keep custody
          // blocked without queuing another read behind that same owner.
          _pendingInventory = null;
          _dispatch(AppEvent.storageFault);
        } else {
          await _requestInventory(_InventoryReason.protectedReadReturn);
        }
        if (!_active && !setupFlow.cleanupUncertain) {
          final waiting = _beginOperation(PrivateOperationKind.recovery);
          _resume ??= Completer<void>();
          await _resume!.future;
          _settleOperation(waiting, PrivateCloseOutcome.released);
          if (!_disposed) {
            await _requestInventory(_InventoryReason.protectedReadReturn);
          }
        }
      }
      if (!_disposed && !cancelledAdditionWelcome) {
        final sameAttempt = attemptEpoch == _navigationEpoch;
        if (mode == RecoveryMode.create &&
            outcome == RecoveryOutcome.cancelled &&
            _setupResetToWelcome &&
            sameAttempt &&
            !setupFlow.cleanupUncertain &&
            !_setupCleanupFault &&
            custodyFault == null &&
            _inventoryFailure == null &&
            _canSetUpObservedStore) {
          selectedProfile = null;
          recoveryMessage = null;
          _dispatch(AppEvent.setupCancelled);
        } else if (((mode == RecoveryMode.restore &&
                    (outcome == RecoveryOutcome.cancelled ||
                        presentationFailure != null)) ||
                outcome == RecoveryOutcome.cancelledAfterBackupExhaustion) &&
            sameAttempt) {
          if (!_setupCleanupFault &&
              custodyFault == null &&
              _inventoryFailure == null &&
              _canSetUpObservedStore) {
            if (outcome == RecoveryOutcome.cancelledAfterBackupExhaustion ||
                presentationFailure != null ||
                _setupResetToWelcome) {
              selectedProfile = null;
              if (outcome == RecoveryOutcome.cancelledAfterBackupExhaustion) {
                recoveryMessage = null;
              }
              _dispatch(AppEvent.setupCancelled);
            }
            // A cancelled Import keeps its readiness result. Cleanup must still
            // prove that setup is permitted before that screen is safe.
          } else {
            _dispatch(AppEvent.storageFault);
          }
        } else if (sameAttempt &&
            mode == RecoveryMode.create &&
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
      setupFlow.resultPresented();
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
    _phraseRead = null;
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

  /// Releases cleared credential paint after the route adopts its word owner.
  /// The opaque id has no read or native presentation authority.
  void phraseWordsPublished(String id) {
    final read = _phraseRead;
    if (!_disposed &&
        _active &&
        stage == AppStage.phraseView &&
        read?.id == id &&
        _phraseId == id &&
        _operationIsCurrent(read!.lease)) {
      read.presented();
    }
  }

  Future<void> launchPhraseView({
    Future<PhraseOutcome> Function(
      String,
      Future<void> Function(),
      bool Function(),
    )?
    viewAuthorized,
  }) async {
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
      var outcome = result.valueOrThrow;
      if (outcome == PhraseOutcome.readAuthorized) {
        if (viewAuthorized == null) {
          throw const NativeFailure('phrase_unavailable');
        }
        if (_disposed ||
            !_active ||
            epoch != _phraseEpoch ||
            !_operationIsCurrent(lease)) {
          return;
        }
        final wordSelection = WalletSelectionController.latest;
        // Ownership survives a covered wait. The word surface separately
        // requires active foreground before borrowing or publishing words.
        outcome = await viewAuthorized(
          id,
          () => _phrase.cancel(id),
          () =>
              WalletSelectionController.latest == wordSelection &&
              !_disposed &&
              epoch == _phraseEpoch &&
              _operationIsCurrent(lease) &&
              stage == AppStage.phraseView,
        );
      }
      if (_disposed || epoch != _phraseEpoch || !_operationIsCurrent(lease)) {
        return;
      }
      _phraseAttemptFailure = null;
      closedNormally = true;
    } on NativeFailure catch (failure) {
      if (_disposed || epoch != _phraseEpoch) {
        if (failure is CustodyFault) {
          await _latePrivateFault(read, failure, phrase: true);
        }
        return;
      }
      if (failure is WordDisplayTerminationFailure &&
          failure.cleanupUncertain) {
        _setupCleanupFault = true;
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
      phraseMessage = failure.code == 'vault_recovery_screenshot_exposure'
          ? AppMessage.phraseScreenshotExposure
          : _setupCleanupFault
          ? AppMessage.custodyCleanupUncertain
          : switch (NativeFailureInfo(failure).kind) {
              // Deliberate native Cancel returns PhraseOutcome.cancelled.
              // An error with this code still retains its failure diagnostic.
              NativeFailureKind.cancelled => AppMessage.phraseIncompleteActive,
              NativeFailureKind.denied => AppMessage.phraseIncompleteActive,
              NativeFailureKind.expired => AppMessage.phraseExpired,
              _ => switch (failure.code) {
                'vault_phrase_interrupted' => AppMessage.phraseInterrupted,
                'vault_screen_capture_active' =>
                  AppMessage.recoveryScreenCaptureActive,
                'vault_screenshot_taken' => AppMessage.phraseScreenshotTaken,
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
          if (!closedNormally &&
              read.readReturn == ProtectedReadReturn.returned) {
            await _observePhraseRead(read);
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
      } else if (!_disposed &&
          identical(_phraseRead, read) &&
          read.cleanup != null &&
          read.cleanupEpoch == _phraseEpoch &&
          read.cleanupRoute == _privateRouteEpoch) {
        // Background can close the route before its original read replies.
        // Observe that exact drained read without reopening its presentation.
        await read.cleanup;
        if (!_disposed &&
            identical(_phraseRead, read) &&
            read.cleanupEpoch == _phraseEpoch &&
            read.cleanupRoute == _privateRouteEpoch) {
          await _observePhraseRead(read);
        }
      }
      read.presented();
    }
  }

  Future<void> _observePhraseRead(_PrivateRead read) async {
    if (!read.readReturn.requiresObservation ||
        read.inventoryObservationRequested) {
      return;
    }
    read.inventoryObservationRequested = true;
    await _requestInventory(_InventoryReason.protectedReadReturn);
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
    // A terminal native reply clears _phraseId before this route closes. Keep
    // its exact completed read so the restored Settings surface gets a fresh
    // presentation read after lifecycle concealment invalidated its caches.
    final read = id == null || _phraseRead?.id == id ? _phraseRead : null;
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
        // A passive read on the storage-problem origin must not become a
        // startup retry that routes to Home. Observe while still on the phrase
        // route, then restore that origin through its existing route fence.
        if (_phraseOrigin == AppStage.storageBlocked && read != null) {
          await _observePhraseRead(read);
          if (_disposed || epoch != _phraseEpoch) {
            done.complete();
            return;
          }
        }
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
      if (!_disposed && epoch == _phraseEpoch && read != null) {
        await _observePhraseRead(read);
      }
      if (!_disposed && epoch == _phraseEpoch && _foregroundReadDeferred) {
        await _drainInventory(routeExit: true);
      }
      read?.presented();
      done.complete();
    }());
    return done.future;
  }

  bool _showReceiveAddress = false;
  bool _receiveAddressOpening = false;
  bool _receiveQuantumSafe = false;
  bool get showingReceiveAddress => _showReceiveAddress;

  /// My address shows the Quantum-Safe address instead of the shielded one.
  bool get receiveQuantumSafe => _showReceiveAddress && _receiveQuantumSafe;

  /// Quantum-Safe signing works only on Testnet and only while it is on.
  bool get quantumSafeReceiveAvailable =>
      _showReceiveAddress && _quantumSafeAvailable;

  /// Connect Vizor Wallet offers the account QR with Quantum storage keys
  /// beside the shielded-only one, under the same conditions.
  bool get accountQuantumStorageAvailable =>
      !_showReceiveAddress && _quantumSafeAvailable;

  bool get _quantumSafeAvailable =>
      kSignerNetwork == 'testnet' &&
      pqTransparentSigning.available &&
      pqTransparentSigning.enabled;
  bool get waitingForReceiveAddress =>
      stage == AppStage.accountReveal &&
      _showReceiveAddress &&
      _receiveAddressOpening &&
      accountBusy;

  bool get canOpenAccountReveal =>
      !homeConnectionBlocked &&
      !busy &&
      hasLockedVault &&
      hasAccountContextName &&
      stage == AppStage.shell &&
      !_setupCleanupFault;

  void openAccountReveal() => _openAccountRoute(receiveAddress: false);

  void openReceiveAddress() => _openAccountRoute(receiveAddress: true);

  void _openAccountRoute({required bool receiveAddress}) {
    if (!canOpenAccountReveal) return;
    if (requests.hasOwner) {
      unawaited(
        _retireSigningOwnerThen(
          () => _openAccountRoute(receiveAddress: receiveAddress),
        ),
      );
      return;
    }
    _newPrivateRoute();
    _showReceiveAddress = receiveAddress;
    _receiveAddressOpening = receiveAddress;
    _receiveQuantumSafe = false;
    if (kSignerNetwork == 'testnet') unawaited(pqTransparentSigning.load());
    accountAcknowledged = false;
    accountMessage = null;
    _dispatch(AppEvent.openAccount);
    notifyListeners();
    if (receiveAddress) unawaited(revealAccount());
  }

  /// Switches My address between the shielded and Quantum-Safe addresses. Only
  /// one private display may exist, so the current one closes first. The
  /// Quantum-Safe address waits under its seal until the user asks for it.
  Future<void> selectReceiveAddress({required bool quantumSafe}) async {
    if (!_showReceiveAddress ||
        _receiveQuantumSafe == quantumSafe ||
        (quantumSafe && !quantumSafeReceiveAvailable) ||
        busy ||
        homeConnectionBlocked) {
      return;
    }
    final route = _state.stamp;
    _receiveQuantumSafe = quantumSafe;
    notifyListeners();
    if (accountDisplay != null) await closeAccountReveal(returnHome: false);
    if (_state.stamp == route && !quantumSafe) await revealAccount();
  }

  Future<void> rotateReceiveAddress() async {
    if (!_showReceiveAddress ||
        _receiveQuantumSafe ||
        accountDisplay == null ||
        busy ||
        homeConnectionBlocked) {
      return;
    }
    final route = _state.stamp;
    await closeAccountReveal(returnHome: false);
    if (_state.stamp == route) await revealAccount();
  }

  Future<void> checkFromReceiveAddress() async {
    if (!_showReceiveAddress ||
        stage != AppStage.accountReveal ||
        homeConnectionBlocked) {
      return;
    }
    final wallet = _sessionRevision;
    await closeAccountReveal();
    if (wallet == _sessionRevision && _active && stage == AppStage.shell) {
      await openUnifiedScan(purpose: UnifiedScanPurpose.address);
    }
  }

  bool get _cameraPermissionOwnsPresentation =>
      PlatformPrivacyEventClient.instance.hasCameraPermissionTicket &&
      _privateOwner.current != null &&
      _privateOwner.current!.phase != PrivateOperationPhase.closing &&
      (unified.phase == UnifiedScanPhase.permission ||
          requests.phase == RequestPhase.permission ||
          addresses.phase == AddressPhase.permission);

  // Vault entry uses Flutter input. Its pending native result cannot turn a
  // real hidden/paused transition into a temporary native-modal cover.
  bool get _nativeModalOwnsPresentation =>
      // Native wallet-selection retirement remains authoritative for actual
      // background/lock. A full-screen native controller can hide or pause its
      // Flutter host without surrendering the operation it is presenting.
      _cameraPermissionOwnsPresentation ||
      (recoveryBusy && setupFlow.nativeCovered) ||
      const {
        PrivateOperationKind.phrase,
        PrivateOperationKind.passphrase,
        PrivateOperationKind.retirement,
        PrivateOperationKind.passcodeChange,
        PrivateOperationKind.vaultBiometrics,
        PrivateOperationKind.vaultSigningSettings,
      }.contains(_privateOwner.current?.kind);

  /// Conceals transient Flutter feedback while an existing native presenter owns
  /// the screen. This is presentation state only, not admission or custody.
  bool get nativePresentationCovered =>
      _nativeModalOwnsPresentation ||
      _privateOwner.isKind(PrivateOperationKind.account);

  void onLifecycle(AppLifecycleState state) {
    if (state == AppLifecycleState.detached ||
        (state != AppLifecycleState.resumed &&
            _preparationSettingsVisit?.returned == true)) {
      _preparationSettingsVisit = null;
    }
    final cameraPermissionCover = _cameraPermissionOwnsPresentation;
    autoLock.onLifecycle(state);
    unified.onLifecycle(state, preservePermissionPrompt: cameraPermissionCover);
    requests.onLifecycle(
      state,
      preservePermissionPrompt: cameraPermissionCover,
    );
    addresses.onLifecycle(
      state,
      preservePermissionPrompt: cameraPermissionCover,
    );
    final secretRoute =
        stage == AppStage.phraseView || stage == AppStage.accountReveal;
    final actualBackground =
        const {
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.detached,
        }.contains(state) &&
        (state == AppLifecycleState.detached ||
            ((!_nativeModalOwnsPresentation || secretRoute) &&
                !cameraPermissionCover &&
                !_preservesPreparationSettings));
    if (actualBackground) {
      _retirementAttempt?.backgrounded = true;
      if (stage == AppStage.phraseView) unawaited(closePhraseView());
      if (stage == AppStage.accountReveal) unawaited(closeAccountReveal());
    }
    if (actualBackground) {
      // Host visibility is presentation only. It cannot close a hidden context
      // or predict whether an OS prompt is actual background.
      _retainHomePresentationForForegroundRefresh();
      _invalidateAccountName(
        preserveHomePresentation: true,
        preserveAvatarPresentation: true,
      );
      _displayIdentity = null;
      _foregroundReadPending = true;
    }
    setActive(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed && _preservesPreparationSettings) {
      _preparationSettingsVisit!.returned = true;
      _finishPreparationSettingsVisit();
    }
    if (state == AppLifecycleState.resumed) {
      _reconcileRetirementAfterSelection(resumed: true);
    }
    if (const {
          AppLifecycleState.hidden,
          AppLifecycleState.paused,
          AppLifecycleState.detached,
        }.contains(state) &&
        stage == AppStage.requestReview &&
        !cameraPermissionCover) {
      // Close the retired request route even while Rust retains the base
      // selection during grace. Exact request cleanup still owns the exit.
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
    if (homeConnectionBlocked ||
        busy ||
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
    _clearUnifiedScanFailure();
    _newPrivateRoute();
    _dispatch(AppEvent.openUnifiedScan);
    notifyListeners();
    await unified.start(purpose: purpose);
  }

  Future<void> _awaitPresentationExit(
    Future<void> Function() afterHidden,
  ) async {
    try {
      await afterHidden().timeout(VaultMotion.scanCardExit);
    } catch (_) {
      // Native close, hidden acknowledgement and owner settlement succeeded
      // before this presentation-only hook. A failed/disposed/muted animation
      // must not strand the retired operation or change its native outcome.
    }
  }

  Future<void> closeUnifiedScan({Future<void> Function()? afterHidden}) async {
    if (stage != AppStage.unifiedScan) return;
    final route = _state.stamp;
    if (afterHidden != null) _scanExitPresentationRoute = route;
    try {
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
        // Presentation only: native hidden ACK and lease settlement are done.
        if (afterHidden != null) {
          await _awaitPresentationExit(afterHidden);
          if (_disposed || epoch != _navigationEpoch) return;
        }
        _dispatch(AppEvent.closeUnifiedScan, from: route);
      }
      notifyListeners();
      if (_foregroundReadDeferred) await _drainInventory(routeExit: true);
    } finally {
      if (_scanExitPresentationRoute == route) {
        _scanExitPresentationRoute = null;
      }
    }
  }

  Future<void> openRequestReview() async {
    if (homeConnectionBlocked ||
        busy ||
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

  Future<void> hideRequestResponse({
    bool completedNormally = true,
    Future<void> Function()? afterHidden,
  }) async {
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
      if (afterHidden != null) {
        await _awaitPresentationExit(afterHidden);
        if (_disposed || epoch != _navigationEpoch) return;
      }
      _dispatch(AppEvent.closeRequest, from: route);
    }
    notifyListeners();
    await _drainInventory(routeExit: true);
  }

  Future<void> completeRequestResponse({
    Future<void> Function()? afterHidden,
  }) async {
    if (!requests.responseHasNextRound) {
      await hideRequestResponse(afterHidden: afterHidden);
      return;
    }
    if (_disposed || stage != AppStage.requestReview) return;
    final route = _state.stamp;
    final operationId = requests.operationId;
    await requests.hideResponse(completedNormally: true);
    bool isCurrent() =>
        !_disposed &&
        _state.stamp == route &&
        stage == AppStage.requestReview &&
        !requests.hasCleanupFault &&
        requests.hasOwner &&
        requests.operationId == operationId;
    while (isCurrent() && !_active) {
      await (_resume ??= Completer<void>()).future;
    }
    if (!isCurrent()) return;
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
    if (homeConnectionBlocked ||
        busy ||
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
    await _drainInventory(routeExit: true);
  }

  Future<void> closeRequestReview({
    Future<void> Function()? afterHidden,
  }) async {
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
      if (afterHidden != null) {
        await _awaitPresentationExit(afterHidden);
        if (_disposed || epoch != _navigationEpoch) return;
      }
      _dispatch(AppEvent.closeRequest, from: route);
    }
    notifyListeners();
    await _drainInventory(routeExit: true);
  }

  void acknowledgeAccount(bool value) {
    if (busy ||
        accountBiometricPolicyChanged ||
        stage != AppStage.accountReveal ||
        accountDisplay != null) {
      return;
    }
    accountAcknowledged = value;
    notifyListeners();
  }

  /// Shows the account QR, or My address. [quantumStorage] asks for the account
  /// QR with Quantum storage keys, which only Connect Vizor Wallet offers.
  Future<void> revealAccount({bool quantumStorage = false}) async {
    if (busy ||
        accountBiometricPolicyChanged ||
        !hasLockedVault ||
        !hasAccountContextName ||
        (quantumStorage && !accountQuantumStorageAvailable) ||
        (!accountAcknowledged && !_showReceiveAddress) ||
        (_showReceiveAddress && homeConnectionBlocked) ||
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
    final entryRoute = _state.stamp;
    final read = _PrivateRead(id, lease);
    _accountRead = read;
    _accountId = id;
    final quantumSafeReveal =
        quantumStorage || (_showReceiveAddress && _receiveQuantumSafe);

    accountMessage = null;
    _consumeSetupCompletedMessage();
    notifyListeners();
    try {
      if (_disposed || epoch != _accountEpoch || !_active) return;
      final account = _account;
      final quantumSafe = _showReceiveAddress && _receiveQuantumSafe;
      final result = await NativeOutcome.capture(() {
        if (quantumStorage) {
          if (account is QuantumStorageAccountClient) {
            return account.revealQuantumSafeAccount(id);
          }
          throw const NativeFailure('account_unavailable');
        }
        if (!_showReceiveAddress) return account.reveal(id);
        if (quantumSafe) {
          if (account is QuantumSafeAddressAccountClient) {
            return account.revealQuantumSafeAddress(id);
          }
          throw const NativeFailure('account_unavailable');
        }
        if (account is ReceiveAddressAccountClient) {
          return account.revealReceiveAddress(id);
        }
        throw const NativeFailure('account_unavailable');
      }, operation: NativeOperation.account);
      final display = result.valueOrThrow;
      if (_showReceiveAddress != (display.receiveAddress != null) ||
          display.quantumSafe != quantumSafe ||
          display.carriesQuantumStorage != quantumStorage ||
          quantumSafe != (_showReceiveAddress && _receiveQuantumSafe)) {
        display.close();
        throw const NativeFailure('invalid_account_display');
      }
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
      if (_showReceiveAddress) _receiveAddressOpening = false;
      _accountDisplayDeadline = deadline;
    } on NativeFailure catch (failure) {
      if (!_disposed && epoch == _accountEpoch) {
        if (const {
          'vault_cancelled',
          'vault_inactive',
          'vault_context_changed',
        }.contains(failure.code)) {
          await _refreshContextAfterRefusal();
          if (_disposed || epoch != _accountEpoch) return;
        }
        if (NativeFailureInfo(failure).deferred) {
          accountMessage = null;
          return;
        }
        if (failure is CustodyFault) _ownCustodyFault ??= failure;
        if (failure.code == 'vault_storage') _setupCleanupFault = true;
        final policyChange = BiometricPolicyChange.fromCode(failure.code);
        if (policyChange != null) {
          ++_walletSecuritySettingsRevision;
        }
        accountMessage = policyChange != null
            ? biometricPolicyChangeAppMessage(policyChange)
            : switch (failure.code) {
                'vault_expired' => _accountExpiredMessage,
                // A Quantum-Safe reveal refused for its setting, its read or the
                // selection is unavailable now, not a sign of damaged custody.
                'vault_unavailable' || 'vault_denied' when quantumSafeReveal =>
                  AppMessage.accountRevealActive,
                'vault_denied' || 'vault_cancelled' =>
                  failure.diagnostic == null
                      ? null
                      : AppMessage.accountRevealStorage,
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
          if (!_disposed && _state.stamp == entryRoute && _showReceiveAddress) {
            _receiveAddressOpening = false;
            notifyListeners();
          }
        } else {
          notifyListeners();
        }
      }
      read.presented();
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
        if (_foregroundReadDeferred) await _drainInventory(routeExit: true);
      }
      read?.presented();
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
    _invalidateAccountName(
      preserveHomePresentation: true,
      preserveAvatarPresentation: true,
    );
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
        // A typed admission refusal can leave no native attempt. Only an
        // exact absent query may release that refusal; unknown replies retain
        // their existing unconfirmed-removal recovery path.
        attempt.launchRefused =
            error is NativeFailure && error.code == 'vault_busy';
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
    if (_disposed) return;
    if (attempt.receipt != null && attempt.receipt != status) {
      _setupCleanupFault = true;
      _showSessionFault();
      notifyListeners();
      throw const NativeFailure('vault_storage');
    }
    if (!identical(_retirementAttempt, attempt)) return;
    if (status == RetirementStatus.absent && !attempt.launchRefused) {
      throw const NativeFailure('retirement_unconfirmed');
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

  void _reconcileRetirementAfterSelection({bool resumed = false}) {
    final attempt = _retirementAttempt;
    if (_disposed ||
        !_active ||
        attempt == null ||
        (!attempt.selectionRetired && !attempt.backgrounded) ||
        attempt.cancellation != null ||
        (!resumed && attempt.task != null)) {
      return;
    }
    // An unconfirmed launch can release its Dart lease while the native exact
    // receipt remains outstanding. Reattach its consumer before querying;
    // recording a later receipt alone cannot restart the completed task.
    if (resumed) attempt.backgrounded = false;
    if (attempt.task == null) unawaited(_awaitRetirement(attempt));
    if (attempt.receipt == null) unawaited(_queryRetirement(attempt));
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
      if (status == RetirementStatus.cancelled ||
          (status == RetirementStatus.absent && attempt.launchRefused)) {
        _retirementAttempt = null;
        if (attempt.selectionRetired) {
          // Keep the public cancellation result until Keep. Native context stays
          // retired, and only leaving this result may begin a fresh entry.
          _retireWalletPresentation();
          _pendingInventory = (
            reason: _InventoryReason.coldEntry,
            authenticate: false,
          );
        }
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
    if (attempt.selectionRetired) {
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
      final task = attempt.task ?? _awaitRetirement(attempt);
      await _queryRetirement(attempt);
      await task;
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
    if (stage == AppStage.shell &&
        (_pendingInventory != null || _foregroundReadDeferred)) {
      await _drainInventory(routeExit: true);
    } else if (stage == AppStage.shell && hasLockedVault) {
      await _loadPresentationForVerifiedVault();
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
    if (requests.hasOwner) {
      unawaited(_retireSigningOwnerThen(() => openRecoveryGuide(topic: topic)));
      return;
    }
    if (stage == AppStage.retirement &&
        _retirementOrigin == AppStage.recoveryGuide) {
      recoveryTopic = topic;
      unawaited(closeRetirement());
      return;
    }
    if (stage != AppStage.recoveryGuide) {
      _guideOrigin = stage;
      guideProblem = stage == AppStage.storageBlocked ? storageProblem : null;
    }
    ++_navigationEpoch;
    ++_inventoryEpoch;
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
    if (stage == AppStage.shell && hasLockedVault) {
      if (_pendingInventory != null || _foregroundReadDeferred) {
        await _drainInventory(routeExit: true);
      } else {
        await _loadPresentationForVerifiedVault();
      }
    }
  }

  Future<void> begin() async {
    if (busy || stage != AppStage.welcome) return;
    retirementMessage = null;
    setupMode = RecoveryMode.create;
    _setupConfirmations.clear();
    final available = await _checkSetupCapacity();
    if (!available || !await _beginSetupAddition()) return;
    if (_dispatch(AppEvent.beginSetup)) {
      _setupIntroductionPending = !hasWalletAdditionRoute;
      recoveryMessage = null;
    }
    _setupAdditionRouteReady();
    notifyListeners();
  }

  Future<void> beginRestore() async {
    if (stage != AppStage.welcome || !_canEnterRestore) return;
    retirementMessage = null;
    recoveryMessage = null;
    selectedProfile = null;
    setupMode = RecoveryMode.restore;
    _setupConfirmations.clear();
    final available = await _checkSetupCapacity();
    if (!available ||
        stage != AppStage.welcome ||
        !_canEnterRestore ||
        !await _beginSetupAddition()) {
      return;
    }
    ++_navigationEpoch;
    _setupIntroductionPending = !hasWalletAdditionRoute;
    _dispatch(AppEvent.restoreEntry);
    _setupAdditionRouteReady();
    notifyListeners();
  }

  void continueSetupIntroduction() {
    if (_disposed ||
        !_active ||
        busy ||
        stage != AppStage.checklist ||
        !_setupIntroductionPending) {
      return;
    }
    _setupIntroductionPending = false;
    notifyListeners();
  }

  Future<void> _closeUnnamedHiddenContext(WalletContextIdentity context) async {
    if (_disposed || !_active || context != _walletIdentity) return;
    try {
      await _passphrase.close(newPrivateOperationId());
      if (!_disposed && _active && hasPassphraseWallet) {
        throw const NativeFailure('vault_storage');
      }
      _returnVaultName = null;
      passphraseMessage = AppMessage.passphraseUnavailable;
    } catch (_) {
      _setupCleanupFault = true;
      rethrow;
    }
  }

  final WalletDisplayLookupClient _displayLookup;

  Future<bool> _refreshWalletDisplayIdentity({int attempts = 1}) async {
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

  Future<void> _refreshWalletSummary({bool refreshDisplay = true}) async {
    final epoch = walletPresentationEpoch;
    final context = _walletIdentity;
    final previousSession = WalletSelectionController.latest;
    if (context.kind == WalletContextKind.unavailable) return;
    // Optional ID/avatar retries must not delay the independent vault count.
    if (refreshDisplay) unawaited(_refreshWalletDisplayIdentity(attempts: 2));
    if (_disposed || !_active || context != _walletIdentity) return;
    try {
      final session = await WalletSelectionController.capture();
      final summary = await WalletSelectionController.readSummary(session);
      if (!_disposed &&
          _active &&
          hasLockedVault &&
          epoch == walletPresentationEpoch &&
          context == _walletIdentity &&
          session == WalletSelectionController.latest &&
          (_walletSummary != summary || previousSession != session)) {
        _walletSummary = summary;
        notifyListeners();
      }
    } catch (_) {
      // An unread summary never invents an ordinal or enables setup.
    }
  }

  Future<bool> _checkSetupCapacity() async {
    if (_disposed || !_active || _capacityBusy || stage != AppStage.welcome) {
      return false;
    }
    final route = _state.stamp;
    final epoch = ++_capacityEpoch;
    _capacityBusy = true;
    notifyListeners();
    bool? full;
    Object? failure;
    try {
      full = await _vault.capacityReached();
    } catch (error) {
      failure = error;
    } finally {
      // Only one capacity read can be in flight. Lifecycle invalidates its
      // publication epoch, but the returning owner must still release busy.
      if (!_disposed && _capacityBusy) {
        _capacityBusy = false;
        notifyListeners();
      }
    }
    final current =
        !_disposed &&
        _active &&
        epoch == _capacityEpoch &&
        _state.stamp == route &&
        stage == AppStage.welcome;
    if (!current) return false;
    if (failure != null) {
      if (_walletEntryState == WalletEntryState.adding) {
        final lease = _beginOperation(PrivateOperationKind.walletLock);
        if (lease == null) return false;
        try {
          await _revokeFailedSetupAddition();
        } finally {
          _settleOperation(lease, PrivateCloseOutcome.released);
        }
      } else if (failure is NativeFailure &&
          NativeFailureInfo(failure).deferred) {
        // No transfer happened: temporary non-admission leaves the same open
        // selection on Welcome, so a deliberate button press may retry.
        return false;
      } else {
        _additionWelcome = false;
        _dispatch(AppEvent.storageFault, from: route);
      }
      notifyListeners();
      return false;
    }
    if (full == true) {
      if (_walletEntryState == WalletEntryState.adding) {
        await closeWalletFull();
      } else {
        _dispatch(AppEvent.walletCapacityReached, from: route);
      }
      notifyListeners();
      return false;
    }
    return full == false;
  }

  Future<void> inspectProtection() async {
    if (busy || stage == AppStage.storageBlocked) return;
    if (!_dispatch(AppEvent.inspectProtection)) return;
    selectedProfile = _preferredSetupProfile;
    notifyListeners();
    await runCapabilityProbe();
  }

  Future<void> runCapabilityProbe() async {
    if (busy) return;
    await signer.probe();
    if (_disposed) return;
    selectedProfile = _preferredSetupProfile;
    notifyListeners();
  }

  Future<void> openOfflineUpdate() async {
    if (!canManageWallet || section != AppSection.settings) return;
    final key = _settingsPresentationKey;
    final route = _state.stamp;
    final navigation = _navigationEpoch;
    var expired = false;
    final prepared = await _prepareSettingsPresentation().timeout(
      _settingsPreparationBudget,
      onTimeout: () {
        expired = true;
        return false;
      },
    );
    if (!prepared && !expired) return;
    if (!canManageWallet ||
        section != AppSection.settings ||
        key != _settingsPresentationKey ||
        route != _state.stamp ||
        navigation != _navigationEpoch) {
      return;
    }
    _dispatch(AppEvent.openOfflineUpdate);
    notifyListeners();
  }

  void closeOfflineUpdate() {
    if (!_active || stage != AppStage.offlineUpdate) return;
    _dispatch(AppEvent.closeOfflineUpdate);
    notifyListeners();
  }

  void selectSection(AppSection value) {
    if (busy) return;
    if (value == AppSection.home) _settingsNavigation = null;
    section = value;
    notifyListeners();
  }

  void reportApplicationSettingsFailure() {
    if (_disposed || stage != AppStage.shell) return;
    recoveryMessage = applicationSettingsFailureMessage;
    notifyListeners();
  }

  bool get recoveryMessageDismissible =>
      recoveryMessage == AppMessage.setupCompleted ||
      recoveryMessage == AppMessage.appSettingsUnavailable ||
      recoveryMessage == AppMessage.accountQrPresentationFailed ||
      recoveryMessage == AppMessage.remainingRequestsCancelled ||
      recoveryMessage == AppMessage.phraseScreenshotExposure;

  Future<void> setAutoLock(AutoLockDelay value) async {
    if (!_active ||
        busy ||
        section != AppSection.settings ||
        stage != AppStage.shell) {
      return;
    }
    await autoLock.set(value);
  }

  Future<void> setOneTimeAddressVerification(bool value) =>
      _setExperimental(oneTimeAddressVerification, value);

  Future<void> setPqTransparentSigning(bool value) =>
      _setExperimental(pqTransparentSigning, value);

  Future<void> _setExperimental(
    ExperimentalSettingController setting,
    bool value,
  ) async {
    if (busy || section != AppSection.settings || stage != AppStage.shell) {
      return;
    }
    final lease = _beginOperation(PrivateOperationKind.experimentalPreference);
    if (lease == null) return;
    try {
      await setting.set(value);
    } finally {
      _settleOperation(lease, PrivateCloseOutcome.released);
      if (!_disposed) notifyListeners();
    }
  }

  bool get canLeavePublicProbe =>
      signer.busy &&
      _active &&
      _privateOwner.isIdle &&
      (stage == AppStage.protection || stage == AppStage.checklist);

  Future<void> goBack({bool resetSetup = false}) async {
    if (setupFlow.active) {
      if (setupFlow.saving) return;
      if (resetSetup) _setupResetToWelcome = true;
      await setupFlow.cancel();
      return;
    }
    _preparationSettingsVisit = null;
    if (stage == AppStage.welcome &&
        _additionWelcome &&
        _capacityBusy &&
        _walletEntryState == WalletEntryState.opened) {
      ++_capacityEpoch;
      _backFromOpenAdditionWelcome();
      return;
    }
    if (_additionTransferInFlight) {
      _additionCancelRequested = true;
      return;
    }
    if (stage == AppStage.welcome && hasWalletAdditionRoute) {
      await closeWalletFull();
      return;
    }
    if (stage == AppStage.walletFull) {
      await closeWalletFull();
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
    // A pending public probe cannot trap Prepare/How-to navigation. Native
    // recovery still owns a private lease and keeps the ordinary busy guard.
    if (busy && !canLeavePublicProbe) return;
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
        if (_setupIntroductionPending || hasWalletAdditionRoute) {
          _setupIntroductionPending = false;
          _dispatch(AppEvent.backToWelcome);
        } else {
          _setupIntroductionPending = true;
        }
      case AppStage.protection:
        _dispatch(AppEvent.backToChecklist);
      case AppStage.offlineUpdate:
        closeOfflineUpdate();
        return;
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
    if (_seenBiometricPolicyChangeSerial !=
        requests.biometricPolicyChangeSerial) {
      _seenBiometricPolicyChangeSerial = requests.biometricPolicyChangeSerial;
      ++_walletSecuritySettingsRevision;
    }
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
        if (const {
          'cancelled',
          'inactive',
          'unavailable',
        }.contains(unified.terminalFailure?.supportCode)) {
          unawaited(_refreshContextAfterRefusal());
        }
        if (_scanExitPresentationRoute != route) {
          _dispatch(AppEvent.closeUnifiedScan, from: route);
        }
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
    _displayIdentity = null;
    _recoveryCloseTimer?.cancel();
    _inventoryFlight?.presented();
    _phraseRead?.presented();
    _accountRead?.presented();
    for (final presentation in _operationPresentations.values) {
      presentation.complete();
    }
    _operationPresentations.clear();
    _settingsPresentation = null;
    _settingsNavigation = null;
    setupFlow.removeListener(_forwardSetupFlowChange);
    setupFlow.dispose();
    ++_passphraseEpoch;
    final passphraseId = _passphraseId;
    _passphraseId = null;
    if (passphraseId != null && !extraWords.presented) {
      unawaited(_passphrase.cancel(passphraseId).catchError((_) {}));
    }
    extraWords.removeListener(_extraWordChanged);
    extraWords.dispose();
    unawaited(_sessionSubscription?.cancel());
    unawaited(_sessionChanges.close());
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
    removeListener(_recordHomeConnectionEvents);
    connections?.removeListener(_connectionObservationChanged);
    signer.removeListener(_forwardSignerChange);
    appearance.removeListener(_forwardAppearanceChange);
    appearance.dispose();
    autoLock.removeListener(_forwardAutoLockChange);
    autoLock.dispose();
    oneTimeAddressVerification.removeListener(_forwardAccountNameChange);
    oneTimeAddressVerification.dispose();
    pqTransparentSigning.removeListener(_forwardAccountNameChange);
    pqTransparentSigning.dispose();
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
