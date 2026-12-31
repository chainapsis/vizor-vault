import '../features/setup/model/setup_lock_options.dart';
import '../features/settings/state/pin_shuffle_controller.dart';
import '../features/settings/native/app_appearance_client.dart';
import '../features/settings/state/vault_keyboard_preference.dart';
import '../features/settings/state/app_appearance_controller.dart';
import '../core/native/credential_operation_client.dart';
import '../core/native/credential_operation_contract.dart';
import '../features/wallet/state/credential_form_state.dart';
import '../core/design/widgets/review_currency.dart' show FrozenReviewAmount;
import '../features/settings/native/security_log_client.dart';
import '../features/settings/native/security_log_signals.dart';
import '../features/home/state/home_attention.dart';
import '../core/copy/app_messages.dart';
import '../core/wallet/signer_network_client.dart';

import 'dart:async';

import 'package:flutter/widgets.dart';

import '../features/account/native/account_client.dart';
import '../features/wallet/state/account_display_name_controller.dart';
import '../features/wallet/state/wallet_session_projection_owner.dart';
export '../features/wallet/state/wallet_session_projection_owner.dart'
    show WalletEntryState;
import '../features/wallet/native/account_avatar_client.dart';
import '../core/wallet/wallet_selection_controller.dart';
import '../core/wallet/wallet_display_identity.dart';
import '../core/wallet/wallet_display_lookup_client.dart';
import '../features/wallet/state/wallet_display_owner.dart';
import '../features/wallet/state/account_avatar_controller.dart';
import '../features/address_check/native/address_check_client.dart';
import '../features/scanning/native/camera_permission_client.dart';
import '../features/connectivity/state/connection_state_controller.dart';
import '../features/connectivity/native/connection_state_client.dart';
import '../features/connectivity/presentation/device_check_projection.dart';
import '../core/native/native_client.dart';
import '../features/settings/state/settings_presentation.dart';
import '../core/native/native_outcome.dart';
import '../core/native/native_support_diagnostic.dart';
import '../features/settings/native/experimental_setting_client.dart';
import '../core/native/privacy_event_client.dart';
import '../core/native/session_state.dart';
import '../features/settings/native/auto_lock_client.dart';
import '../features/wallet/native/passphrase_client.dart';
import '../features/wallet/state/passphrase_account_route_controller.dart';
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
import 'navigation/settings_navigation.dart';
import '../core/native/private_operation.dart';
import '../features/settings/state/auto_lock_controller.dart';
import '../features/settings/state/experimental_setting_controller.dart';

export '../features/settings/state/settings_presentation.dart'
    show SettingsPresentation;
export 'navigation/app_state.dart' show AppStage;
import '../features/signing/state/request_phase.dart' show RequestPhase;
import 'vault_controller.dart';
import '../core/native/biometric_policy_change.dart';
import '../features/signing/state/shared_request_controller.dart';
import '../features/address_check/state/address_controller.dart';
import '../features/scanning/state/unified_scan_controller.dart';
import '../features/scanning/state/scan_handoff_owner.dart';
import '../core/design/theme/design_tokens.dart';

part 'app_bindings.dart';
part 'app_session.dart';
part 'app_operations.dart';
part 'app_setup.dart';
part 'app_recovery.dart';
part 'app_navigation.dart';
part 'wallet_inventory.dart';
part 'wallet_retirement.dart';
part 'account_reveal.dart';
part 'wallet_settings.dart';
part 'wallet_entry.dart';
part 'wallet_addition.dart';
part 'wallet_context_change.dart';
part 'scan_routes.dart';
part 'wallet_notices.dart';
part 'recovery_guide.dart';

enum AppSection { home, settings }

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
    RecoveryClient? recoveryService,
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
    AppStage initialStage = AppStage.loading,
  }) : securityLog = securityLogService ?? const PlatformSecurityLogClient(),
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
       setupFlow = SetupFlowController(
         recoveryService ??
             PlatformRecoveryClient(credentialOperations: credentialOperations),
       ),
       _waitForHiddenFrame = waitForHiddenFrame ?? Future<void>.value,
       _canWaitForHiddenFrame = waitForHiddenFrame != null,
       _state = AppState(initialStage) {
    _retirement = _WalletRetirement(
      this,
      retirementService ??
          PlatformRetirementClient(credentialOperations: credentialOperations),
      notifyListeners,
    );
    sessionProjection = WalletSessionProjectionOwner(_sessionInputs);
    _accountReveal = _AccountReveal(
      this,
      accountService ??
          PlatformAccountClient(
            credentialOperations: credentialOperations,
            selectedContext: () => _selectedContext,
          ),
      notifyListeners,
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
    _passphrase =
        passphraseService ?? PlatformPassphraseClient(passphraseAccounts);
    passphraseAccounts.addListener(_passphraseAccountChanged);
    _scanHandoff = ScanHandoffOwner(
      requests: requests,
      addresses: addresses,
      acknowledgePresentation: (selection) =>
          unified.acknowledgeSelectedPresentation(selection),
      terminalFailure: () => unified.terminalFailure,
      clearTerminalFailure: () => unified.clearTerminalFailure(),
    );
    unified = UnifiedScanController(
      unifiedScanService ??
          PlatformUnifiedScanClient(selectedContext: () => _selectedContext),
      prepareSelection: _prepareUnifiedSelection,
      waitForHiddenFrame: waitForHiddenFrame ?? Future<void>.value,
      camera: unifiedCameraService,
    )..addListener(_forwardUnifiedChange);
    if (initialStage == AppStage.loading) {
      _inventoryReads.queueInitialEntry();
    }
    displayOwner = WalletDisplayOwner(
      observeContext: _displayInputs,
      lookupClient:
          displayLookupClient ?? const PlatformWalletDisplayLookupClient(),
      nameStore: accountDisplayNameStore,
      avatarStore: accountAvatarStore,
      requestSummary: () => unawaited(_refreshWalletSummary()),
    )..addListener(_forwardDisplayChange);
    _bindListeners(appearanceService, sessionStates);
  }

  void _connectionObservationChanged() => _handleConnectionObservationChanged();
  void _recordHomeConnectionEvents() => _handleRecordHomeConnectionEvents();
  void _forwardSetupFlowChange() => _handleForwardSetupFlowChange();
  void _passphraseAccountChanged() => _handlePassphraseAccountChanged();
  void _publishChange() => notifyListeners();

  final VaultController signer;
  final pinShuffle = PinShuffleController();
  final vaultKeyboard = VaultKeyboardPreference();
  final AutoLockController autoLock;
  final AppAppearanceController appearance;
  final ExperimentalSettingController oneTimeAddressVerification;
  late final WalletSessionProjectionOwner sessionProjection;
  late final WalletDisplayOwner displayOwner;
  AccountDisplayNameController get accountNames => displayOwner.accountNames;
  AccountAvatarController get accountAvatars => displayOwner.accountAvatars;
  late final SharedRequestController requests;
  late final AddressController addresses;
  late final UnifiedScanController unified;
  late final ScanHandoffOwner _scanHandoff;
  final VaultClient _vault;
  WalletEntryState get _walletEntryState => sessionProjection.entryState;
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

  // The choice belongs to this app process. Only the sheet is wallet-scoped.
  Set<ConnectionWarningCause> _ignoredConnectionCauses = const {};

  bool get hasConnectionWarning => _connectionCauses.isNotEmpty;
  bool get ignoredOfflineRisk => _ignoredConnectionCauses.isNotEmpty;
  bool get homeConnectionBlocked => hasConnectionWarning && !ignoredOfflineRisk;

  void ignoreHomeConnectionWarning({required int walletEpoch}) =>
      _ignoreHomeConnectionWarning(walletEpoch: walletEpoch);

  int get _walletEntryEpoch => sessionProjection.walletEpoch;
  bool get showingAdditionIntroduction => _addition.showingAdditionIntroduction;
  bool get preparingAdditionFromWelcome =>
      _addition.preparingAdditionFromWelcome;
  bool get hasWalletAdditionRoute => _addition.hasWalletAdditionRoute;

  RecoveryMode setupMode = RecoveryMode.create;
  final _setupConfirmations = <DeviceCheckId>{};
  bool setupConfirmed(DeviceCheckId id) => _setupConfirmations.contains(id);
  bool setupConfirmationsComplete(Iterable<DeviceCheckId> required) =>
      required.every(setupConfirmed);

  void reconcileSetupConfirmations(Iterable<DeviceCheckId> required) =>
      _reconcileSetupConfirmations(required);

  void toggleSetupConfirmation(DeviceCheckId id) =>
      _toggleSetupConfirmation(id);

  bool _setupIntroductionPending = false;
  bool get setupIntroductionPending => _setupIntroductionPending;
  int? get selectedWalletNumber => sessionProjection.selectedWalletNumber;
  int? get savedWalletCount => sessionProjection.savedWalletCount;
  _PreparationSettingsVisit? _preparationSettingsVisit;

  Future<void> openPreparationSettings(Future<bool> Function() open) =>
      _openPreparationSettings(open);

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

  bool get setupLockInteractive =>
      _active && setupFlow.canEdit && !pinShuffle.busy;
  bool get offersPinShuffle =>
      setupFlow.offersPinShuffle && !hasWalletAdditionRoute;

  Future<void> continueSetupLock() => _continueSetupLock();

  bool get setupLockCanContinue =>
      _active && !pinShuffle.busy && setupFlow.canContinue;
  bool get setupBackupCanAct => _active && setupFlow.canActOnBackup;
  bool get setupFlowCanGoBack => _active && setupFlow.canGoBack;

  late final PassphraseClient _passphrase;
  final passphraseAccounts = PassphraseAccountRouteController();

  SessionState? get _session => sessionProjection.session;
  int get _sessionRevision => sessionProjection.sessionRevision;
  WalletContextIdentity get _walletIdentity => sessionProjection.context;
  WalletContextIdentity? get _selectedContext =>
      sessionProjection.selectedContext;
  WalletContextKind get _walletContext => _walletIdentity.kind;
  bool get closingPassphrasePresentation =>
      _contextChange.closingPassphrasePresentation;
  bool get passphraseBusy => _contextChange.passphraseBusy;
  AppMessage? get passphraseMessage => _contextChange.passphraseMessage;
  set passphraseMessage(AppMessage? value) =>
      _contextChange.passphraseMessage = value;
  late final _guide = _RecoveryGuide(this, notifyListeners);
  late final _notices = _WalletNotices(this, notifyListeners);
  late final _scans = _ScanRoutes(this, notifyListeners);
  late final _entry = _WalletEntry(this, notifyListeners);
  late final _addition = _WalletAddition(this, notifyListeners);
  late final _contextChange = _WalletContextChange(this, notifyListeners);
  late final _WalletRetirement _retirement;
  late final _AccountReveal _accountReveal;
  final Future<void> Function() _waitForHiddenFrame;
  final bool _canWaitForHiddenFrame;
  final Future<bool> Function()? prepareExplicitLock;
  static const _setupCompletedMessage = AppMessage.setupCompleted;
  static const applicationSettingsFailureMessage =
      AppMessage.appSettingsUnavailable;
  StreamSubscription<SessionState>? _sessionSubscription;
  final Set<PrivateOperationLease> _sessionRetiredOwners = {};

  final AppState _state;
  AppStage get stage => _state.stage;

  /// Captures the route and wallet on screen now. A deferred presentation
  /// callback asks it before acting, so it cannot leave a later page.
  bool Function() captureRoute() {
    final route = _state.stamp;
    final wallet = _walletEntryEpoch;
    return () =>
        !_disposed && route == _state.stamp && wallet == _walletEntryEpoch;
  }

  CredentialContext credentialContext(CredentialFlow flow) =>
      _credentialContext(flow);

  bool get _selectionDraining => sessionProjection.selectionDraining;
  bool get _sessionLockFailed => sessionProjection.sessionLockFailed;
  bool get _privacyUnavailable => sessionProjection.privacyUnavailable;
  bool get privacyLockFailure =>
      _sessionLockFailed ||
      _privacyUnavailable ||
      (stage == AppStage.storageBlocked &&
          recoveryMessage == AppMessage.custodyCleanupUncertain);
  bool get preparingExplicitLock => _entry.preparingExplicitLock;

  // Presentation only. Native reports locked before either a PIN or a
  // biometric prompt, while a direct inspection can open without either.
  bool _launchRequiredUnlock = false;
  bool get launchRequiredUnlock => _launchRequiredUnlock;

  void onNativePrivacyCover(PrivacyCover cover) {
    if (_disposed) return;
    if (stage == AppStage.loading && cover.state == PrivacyState.locked) {
      _launchRequiredUnlock = true;
    }
    // Privacy readiness stays on its exact tuple. Session/context and Lock
    // outcomes come exclusively from the preceding Rust sessionState event.
    notifyListeners();
  }

  void onAndroidPrivacyReleased() {
    if (isActive) _inventoryReads.onAndroidPrivacyReleased();
  }

  void onNativeSessionState(SessionState state) => _onNativeSessionState(state);

  /// Public routes follow checked inventory facts; no native render ticket.
  bool get initialPresentationReady =>
      !_disposed &&
      _active &&
      !inventoryBusy &&
      _completedInventorySerial > 0 &&
      switch (stage) {
        AppStage.welcome || AppStage.storageBlocked => true,
        AppStage.shell =>
          displayOwner.homePresentationSettled &&
              (hasViewingContext || homeAccessUnavailable),
        _ => false,
      };
  bool _dispatch(AppEvent event, {AppRouteStamp? from}) =>
      _state.dispatch(event, from: from ?? _state.stamp);
  final _privateOwner = PrivateOperationOwner();
  final _operationPresentations =
      <PrivateOperationLease, _OperationPresentation>{};

  AppSection section = AppSection.home;
  VaultInventory? get inventory => sessionProjection.inventory;
  VaultInspectionCode? get _inventoryFailure =>
      sessionProjection.inventoryFailure;
  WalletEntryInspectionFailure? get _entryInspectionFailure =>
      sessionProjection.entryInspectionFailure;

  bool get requiresInventoryAuthentication =>
      sessionProjection.requiresAuthentication;
  bool _operationIsCurrent(PrivateOperationLease lease) =>
      _privateOwner.owns(lease) && !_sessionRetiredOwners.contains(lease);

  void _forwardAppearanceChange() {
    if (!_disposed) notifyListeners();
  }

  void _forwardAutoLockChange() {
    if (_disposed) return;
    _forwardAccountNameChange();
  }

  bool get networkBusy => _entry.networkBusy;
  bool get canSwitchNetwork => _entry.canSwitchNetwork;
  Future<String?> captureNetworkEdit() => _entry.captureNetworkEdit();
  bool get networkSwitchFailed => _entry.networkSwitchFailed;
  set networkSwitchFailed(bool value) => _entry.networkSwitchFailed = value;
  Future<void> switchNetwork(
    bool testnet, {
    String? session,
    int? presentationEpoch,
  }) => _entry.switchNetwork(
    testnet,
    session: session,
    presentationEpoch: presentationEpoch,
  );

  bool _networkVerified = false;
  RecoveryProfile? selectedProfile;
  AppMessage? get recoveryMessage => _notices.recoveryMessage;
  set recoveryMessage(AppMessage? value) => _notices.recoveryMessage = value;
  HomeAttention? get pendingHomeAttention => _notices.pendingHomeAttention;
  void acknowledgeHomeAttention(HomeAttention shown) =>
      _notices.acknowledgeHomeAttention(shown);

  Object? _setupInterruptionReceipt;
  bool _setupInterruptionAckInFlight = false;

  Object? get setupInterruptionReceipt =>
      stage == AppStage.welcome &&
          recoveryMessage == AppMessage.recoveryInterrupted
      ? _setupInterruptionReceipt
      : null;

  Future<void> acknowledgeSetupInterruption() =>
      _acknowledgeSetupInterruption();

  UnifiedScanFailureNotice? get _unifiedScanFailureNotice =>
      _scanHandoff.failureNotice;
  UnifiedScanFailureNotice? get unifiedScanFailureNotice =>
      _unifiedScanFailureNotice;
  bool get inventoryBusy => sessionProjection.inventoryBusy;
  late final _inventoryReads = _WalletInventory(this, notifyListeners);
  bool get preparingWalletEntry => _inventoryReads.preparingEntry;
  bool get recoveryBusy => _privateOwner.isKind(PrivateOperationKind.recovery);
  // Native dismissal must uncover ground, not the obsolete protection page,
  // while the completed setup's existing inventory proof is still in flight.
  // This is presentation only: admission, cleanup and inventory are unchanged.
  bool get recoveryPresentationCovered =>
      _addition.covering ||
      _inventoryReads.preparingSavedVault ||
      (recoveryBusy && setupFlow.publicFrame == null) ||
      (_expectedCreatedProfile != null &&
          const {AppStage.checklist, AppStage.protection}.contains(stage));
  bool get retirementBusy => _retirement.busy;
  AppMessage? get retirementMessage => _retirement.message;
  set retirementMessage(AppMessage? value) => _retirement.message = value;
  RetirementDiagnostic? get retirementDiagnostic => _retirement.diagnostic;
  bool get accountBusy => _accountReveal.busy;
  bool get accountAcknowledged => _accountReveal.acknowledged;
  set accountAcknowledged(bool value) => _accountReveal.acknowledged = value;
  AccountDisplay? get accountDisplay => _accountReveal.display;
  set accountDisplay(AccountDisplay? value) => _accountReveal.display = value;
  AppMessage? get accountMessage => _accountReveal.message;
  set accountMessage(AppMessage? value) => _accountReveal.message = value;
  bool get accountBiometricPolicyChanged =>
      _accountReveal.biometricPolicyChanged;
  var _navigationEpoch = 0;
  var _privateRouteEpoch = 0;
  int get _completedInventorySerial =>
      sessionProjection.completedObservationSerial;
  bool connectionIntroductionPending = false;
  var _disposed = false;
  var _active = true;
  Completer<void>? _resume;
  RecoveryProfile? _expectedCreatedProfile;
  int _setupCompletionSerial = 0;
  String? get _establishedProfile => sessionProjection.establishedProfile;
  bool get _establishedInventoryFault =>
      sessionProjection.establishedInventoryFault;
  bool _setupCleanupFault = false;
  CustodyFault? _ownCustodyFault;
  _PrivateRead? get _accountRead => _accountReveal.read;
  AppStage get _guideOrigin => _guide._guideOrigin;
  RecoveryTopic get recoveryTopic => _guide.recoveryTopic;
  set recoveryTopic(RecoveryTopic value) => _guide.recoveryTopic = value;
  VaultProblem? get guideProblem => _guide.guideProblem;
  set guideProblem(VaultProblem? value) => _guide.guideProblem = value;
  CustodyFault? get custodyFault =>
      _ownCustodyFault ?? requests.custodyFault ?? addresses.custodyFault;

  /// Exact native reveal ID while its live QR display can be presented.
  String? get accountDisplayId => _accountReveal.displayId;

  bool get hasPassphraseWallet => displayOwner.hasPassphraseWallet;
  Object get walletDisplayContextToken =>
      displayOwner.walletDisplayContextToken;
  bool get hasViewingContext => displayOwner.hasViewingContext;
  bool get hasAccountContextName => displayOwner.hasAccountContextName;
  bool get basePersonaNameFailed => displayOwner.basePersonaNameFailed;
  bool get canManagePassphraseWallet =>
      !busy &&
      !passphraseAccounts.cleanupUncertain &&
      hasLockedVault &&
      stage == AppStage.shell &&
      !addresses.hasOwner &&
      _walletContext != WalletContextKind.unavailable;
  AccountAvatar? get accountAvatar => displayOwner.accountAvatar;
  WalletDisplayIdentity? get walletDisplayIdentity =>
      displayOwner.walletDisplayIdentity;
  String? get returnVaultName => displayOwner.returnVaultName;
  bool get canEditAccountAvatar =>
      !busy &&
      !accountNames.busy &&
      !accountAvatars.saving &&
      stage == AppStage.shell &&
      accountAvatars.canBeginEdit &&
      accountAvatars.allowed;

  Future<void> refreshAccountAvatar() async {
    if (canEditAccountAvatar) await displayOwner.refreshAvatar();
  }

  AccountDisplayName? get settingsAccountNamePresentation =>
      displayOwner.settingsAccountNamePresentation;
  bool get accountPresentationBackgrounded =>
      displayOwner.accountPresentationBackgrounded;
  bool get accountPresentationRefreshing =>
      displayOwner.accountPresentationRefreshing;
  bool get accountNameAvailable => displayOwner.accountNameAvailable;
  AccountDisplayName get accountDisplayName => displayOwner.accountDisplayName;
  bool get hasHomePresentation => displayOwner.hasHomePresentation;
  bool get homeShowsPassphraseBadge => displayOwner.homeShowsPassphraseBadge;
  bool get homeAccessUnavailable => displayOwner.homeAccessUnavailable;
  String? get homeAccountLabel => displayOwner.homeAccountLabel;
  String get homeWalletName => displayOwner.homeWalletName;
  bool get homeAvatarReady => displayOwner.homeAvatarReady;
  AccountAvatar? get homeAvatar => displayOwner.homeAvatar;
  String? get signingAccountLabel => displayOwner.signingAccountLabel;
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

  bool get canOpenRecoveryGuide => _guide.canOpenRecoveryGuide;
  AppStage get supportReturnStage =>
      stage == AppStage.retirement ? _retirement._origin : _guideOrigin;
  bool get guideFromStorage => _guide.guideFromStorage;
  VaultProblem get storageProblem => sessionProjection.storageProblem;

  // Keep the notice through a visit to recovery steps, but never carry it
  // into a newer storage observation or use it for admission.
  int? _storageFullObservation;
  bool get showStorageFull =>
      stage == AppStage.storageBlocked &&
      _storageFullObservation == _completedInventorySerial;

  void presentStorageFull() {
    if (stage != AppStage.storageBlocked || showStorageFull) return;
    _storageFullObservation = _completedInventorySerial;
    notifyListeners();
  }

  bool get busy =>
      walletEntryBusy ||
      _addition.checkingCapacity ||
      networkBusy ||
      autoLock.changing ||
      oneTimeAddressVerification.changing ||
      signer.busy ||
      inventoryBusy ||
      _inventoryReads.authenticating ||
      recoveryBusy ||
      passphraseBusy ||
      accountBusy ||
      retirementBusy ||
      _retirement.pending ||
      requests.busy ||
      requests.hasCleanupFault ||
      addresses.busy ||
      addresses.hasCleanupFault ||
      unified.busy ||
      unified.hasCleanupFault ||
      !_active;
  bool get hasLockedVault => sessionProjection.hasLockedVault;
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

  bool get isActive => !_disposed && _active;

  void setActive(bool active) => _setActive(active);

  Future<void> refreshInventory() => _inventoryReads.refresh();

  Future<void> refreshAccountName() => _refreshAccountName();

  Future<void> inspectStorage() => _entry.inspectStorage();
  bool get failureRetryFailed => _entry.failureRetryFailed;
  bool get failureRetryChecking => _entry.failureRetryChecking;
  bool get canRetryFailure => _entry.canRetryFailure;
  Future<void> retryFailure() => _entry.retryFailure();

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

  late final _walletSettings = _WalletSettings(this, notifyListeners);

  AppMessage? get walletSecurityMessage => _walletSettings.message;
  set walletSecurityMessage(AppMessage? value) =>
      _walletSettings.message = value;
  int get walletSecuritySettingsRevision => _walletSettings.securityRevision;
  bool get canManageWalletSecurity => _walletSettings.canManageSecurity;
  bool get canReadWalletUnlockSettings => _walletSettings.canReadUnlock;
  bool get canReadSecurityLog => _walletSettings.canReadSecurityLog;
  SettingsPresentation? get settingsPresentation =>
      _walletSettings.presentation;

  Future<void> openSettings() => _walletSettings.open();
  Future<VaultUnlockSettings?> readVaultUnlockSettings() =>
      _walletSettings.readUnlock();
  Future<VaultSigningSettings?> readVaultSigningSettings() =>
      _walletSettings.readSigning();

  Future<VaultSigningSettings?> configureVaultSigningSettings(
    VaultSigningPolicy policy, {
    Future<void>? resultPresentation,
  }) => _walletSettings.configureSigning(
    policy,
    resultPresentation: resultPresentation,
  );

  Future<void> changeVaultCredential({Future<void>? resultPresentation}) =>
      _walletSettings.changeCredential(resultPresentation: resultPresentation);

  Future<void> configureVaultBiometrics({
    String? biometricName,
    Future<void>? resultPresentation,
  }) => _walletSettings.configureBiometrics(
    biometricName: biometricName,
    resultPresentation: resultPresentation,
  );

  Future<void> lockWallet() => _entry.lockWallet();

  Future<void> addWallet() => _addition.addWallet();
  void continueAdditionIntroduction() =>
      _addition.continueAdditionIntroduction();
  Future<void> closeWalletFull() => _addition.closeWalletFull();

  Future<void> openPassphraseWallet() => _contextChange.openPassphraseWallet();
  Future<void> closePassphraseWallet() =>
      _contextChange.closePassphraseWallet();
  Future<bool> _loadPresentationForVerifiedVault() =>
      _contextChange.loadPresentationForVerifiedVault();
  Future<void> _refreshContextAfterRefusal() =>
      _contextChange.refreshContextAfterRefusal();
  Future<void> _refreshWalletSummary() => _contextChange.refreshWalletSummary();

  Future<void> launchRecovery(RecoveryMode mode) => _runRecovery(mode);

  bool get leavingReceiveAddressForScan =>
      _accountReveal.leavingForScan || _scans.scanningFromReceiveAddress;
  bool get showingReceiveAddress => _accountReveal.showingReceiveAddress;
  bool get receivePostQuantum => _accountReveal.receivePostQuantum;
  bool get accountPostQuantumKeysAvailable =>
      _accountReveal.accountPostQuantumKeysAvailable;
  bool get waitingForReceiveAddress => _accountReveal.waitingForReceiveAddress;

  /// A finished private page is only waiting for native cleanup. The stage
  /// still blocks new work; the shell already shows where the page returns to.
  bool get returningToShell =>
      _accountReveal.leaving ||
      (stage == AppStage.addressCheck &&
          !addresses.covered &&
          addresses.phase == AddressPhase.closing &&
          addresses.message == null);
  bool get canOpenAccountReveal => _accountReveal.canOpen;

  void openAccountReveal() => _accountReveal.open(receiveAddress: false);
  void openReceiveAddress() => _accountReveal.open(receiveAddress: true);
  void selectReceiveAddress({required bool postQuantum}) =>
      _accountReveal.selectReceiveAddress(postQuantum: postQuantum);
  Future<void> rotateReceiveAddress() => _accountReveal.rotateReceiveAddress();
  Future<void> checkFromReceiveAddress() =>
      _accountReveal.checkFromReceiveAddress();

  bool get nativePresentationCovered =>
      _nativeModalOwnsPresentation ||
      _privateOwner.isKind(PrivateOperationKind.account);

  void onLifecycle(AppLifecycleState state) => _onLifecycle(state);

  PreparedUnifiedSelection _prepareUnifiedSelection(
    UnifiedScanSelection selection,
  ) => _scans._prepareUnifiedSelection(selection);

  Future<void> openUnifiedScan({
    UnifiedScanPurpose purpose = UnifiedScanPurpose.any,
  }) => _scans.openUnifiedScan(purpose: purpose);

  Future<void> closeUnifiedScan({Future<void> Function()? afterHidden}) =>
      _scans.closeUnifiedScan(afterHidden: afterHidden);

  Future<void> openRequestReview() => _scans.openRequestReview();

  Future<void> Function() get retryRequestScan {
    final route = _state.stamp;
    return () => _scans.retryRequestScan(route);
  }

  Future<void> hideRequestResponse({
    bool completedNormally = true,
    Future<void> Function()? afterHidden,
  }) => _scans.hideRequestResponse(
    completedNormally: completedNormally,
    afterHidden: afterHidden,
  );

  Future<void> completeRequestResponse({
    Future<void> Function()? afterHidden,
  }) => _scans.completeRequestResponse(afterHidden: afterHidden);

  Future<void> redisplayRequestResponse() => _scans.redisplayRequestResponse();

  void openAddressCheck() => _scans.openAddressCheck();

  Future<void> closeAddressCheck() => _scans.closeAddressCheck();

  Future<void> closeRequestReview({Future<void> Function()? afterHidden}) =>
      _scans.closeRequestReview(afterHidden: afterHidden);

  void acknowledgeAccount(bool value) => _accountReveal.acknowledge(value);
  Future<void> revealAccount({bool includePostQuantumKeys = false}) =>
      _accountReveal.reveal(includePostQuantumKeys: includePostQuantumKeys);

  Future<void> closeAccountReveal({
    bool returnHome = true,
    AppMessage? message,
  }) => _accountReveal.closeAccountReveal(
    returnHome: returnHome,
    message: message,
  );

  void accountPresentationShown(String id, AccountDisplay display) =>
      _accountReveal.presentationShown(id, display);

  bool get canOpenRetirement => _retirement.canOpen;
  bool get canLaunchRetirement => _retirement.canLaunch;
  bool get canCheckRetirement => _retirement.canCheck;

  void openRetirement() => _retirement.open();
  Future<void> launchRetirement() => _retirement.launch();
  Future<void> checkRetirementAgain() => _retirement.checkAgain();
  Future<void> closeRetirement() => _retirement.close();

  Future<void> reviewRecoveryWordExposure() =>
      _guide.reviewRecoveryWordExposure();

  void openRecoveryGuide({RecoveryTopic topic = RecoveryTopic.deviceFault}) =>
      _guide.openRecoveryGuide(topic: topic);

  Future<void> closeRecoveryGuide() => _guide.closeRecoveryGuide();

  Future<void> begin() => _addition.begin();
  Future<void> beginRestore() => _addition.beginRestore();
  void continueSetupIntroduction() => _addition.continueSetupIntroduction();

  Future<void> inspectProtection() => _inspectProtection();

  Future<void> runCapabilityProbe() => _runCapabilityProbe();

  Future<void> openOfflineUpdate() => _walletSettings.openOfflineUpdate();
  void closeOfflineUpdate() => _walletSettings.closeOfflineUpdate();

  void selectSection(AppSection value) => _selectSection(value);

  void reportApplicationSettingsFailure() {
    if (_disposed || stage != AppStage.shell) return;
    recoveryMessage = applicationSettingsFailureMessage;
    notifyListeners();
  }

  bool get recoveryMessageDismissible => _notices.recoveryMessageDismissible;

  Future<void> setAutoLock(AutoLockDelay value) =>
      _walletSettings.setAutoLock(value);
  Future<void> setOneTimeAddressVerification(bool value) =>
      _walletSettings.setOneTimeAddressVerification(value);

  bool get canLeavePublicProbe =>
      signer.busy &&
      _active &&
      _privateOwner.isIdle &&
      (stage == AppStage.protection || stage == AppStage.checklist);

  Future<void> goBack({bool resetSetup = false}) =>
      _goBack(resetSetup: resetSetup);

  void _forwardSignerChange() => _scans._forwardSignerChange();

  void _forwardUnifiedChange() => _scans._forwardUnifiedChange();

  void _clearUnifiedScanFailure() => _scans._clearUnifiedScanFailure();

  void dismissUnifiedScanFailure() => _scans.dismissUnifiedScanFailure();

  void _forwardAccountNameChange() {
    displayOwner.observeProfileChange();
  }

  void _forwardDisplayChange() {
    if (!_disposed) notifyListeners();
  }

  void _consumeSetupCompletedMessage() {
    if (recoveryMessage == _setupCompletedMessage) recoveryMessage = null;
  }

  @override
  void dispose() {
    _disposeOwners();
    super.dispose();
  }
}
