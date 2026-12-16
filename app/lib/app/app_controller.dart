import '../features/settings/native/app_appearance_client.dart';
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
import '../core/native/word_display_contract.dart';
import '../features/settings/native/auto_lock_client.dart';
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

part 'wallet_inventory.dart';
part 'wallet_retirement.dart';
part 'account_reveal.dart';
part 'wallet_settings.dart';
part 'wallet_entry.dart';
part 'wallet_addition.dart';
part 'wallet_context_change.dart';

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

enum AppSection { home, settings }

/// Retains public preparation paint, never a wallet or native setup grant.
final class _PreparationSettingsVisit {
  _PreparationSettingsVisit(this.route);
  final AppRouteStamp route;
  bool returned = false;
  bool selectionRetired = false;
}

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
       _phrase =
           phraseService ??
           PlatformPhraseViewClient(credentialOperations: credentialOperations),
       _waitForHiddenFrame = waitForHiddenFrame ?? Future<void>.value,
       _canWaitForHiddenFrame = waitForHiddenFrame != null,
       _state = AppState(initialStage) {
    _retirement = _WalletRetirement(
      this,
      retirementService ??
          PlatformRetirementClient(credentialOperations: credentialOperations),
      notifyListeners,
    );
    sessionProjection = WalletSessionProjectionOwner(
      () => WalletSessionProjectionInputs(
        active: _active,
        disposed: _disposed,
        networkVerified: _networkVerified,
        retirementPending: _retirement.pending,
        setupCleanupFault: _setupCleanupFault,
        setupProofPending: _expectedCreatedProfile != null,
        custodyFault: custodyFault,
        requestCleanupFault: requests.hasCleanupFault,
        addressCleanupFault: addresses.hasCleanupFault,
        unifiedCleanupFault: unified.hasCleanupFault,
        retirementDiagnostic: _retirement.diagnostic,
        phraseFailure: _phraseAttemptFailure,
      ),
    );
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
    _passphrase = passphraseService ?? PlatformPassphraseClient(extraWords);
    extraWords.addListener(_extraWordChanged);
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
      _inventoryReads.queueColdEntry();
    }
    displayOwner = WalletDisplayOwner(
      observeContext: () => WalletDisplayInputs(
        walletEpoch: walletPresentationEpoch,
        context: _walletIdentity,
        networkEpoch: signerNetworkState.epoch,
        active: _active,
        locked: hasLockedVault,
        shell: stage == AppStage.shell,
        disposed: _disposed,
        backgrounded: _inventoryReads.foregroundPending,
        settingsPaintBlocked:
            inventoryBusy ||
            networkBusy ||
            passphraseBusy ||
            recoveryBusy ||
            _retirement.pending ||
            custodyFault != null ||
            _setupCleanupFault ||
            _establishedInventoryFault,
      ),
      lookupClient:
          displayLookupClient ?? const PlatformWalletDisplayLookupClient(),
      nameStore: accountDisplayNameStore,
      avatarStore: accountAvatarStore,
      requestSummary: () => unawaited(_refreshWalletSummary()),
    )..addListener(_forwardDisplayChange);
    setupFlow.addListener(_forwardSetupFlowChange);
    addListener(_recordHomeConnectionEvents);
    connections?.addListener(_connectionObservationChanged);
    signer.addListener(_forwardSignerChange);
    autoLock.addListener(_forwardAutoLockChange);
    appearance.addListener(_forwardAppearanceChange);
    unawaited(appearance.load());
    oneTimeAddressVerification.addListener(_forwardAccountNameChange);
    requests.addListener(_forwardSignerChange);
    addresses.addListener(_forwardSignerChange);
    _accountReveal.listenForRevocation();
    _sessionSubscription = (sessionStates ?? _vault).sessionStates.listen(
      onNativeSessionState,
    );
  }

  final VaultController signer;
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
  int? get selectedWalletNumber => sessionProjection.selectedWalletNumber;
  int? get savedWalletCount => sessionProjection.savedWalletCount;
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

  CredentialContext credentialContext(CredentialFlow flow) {
    final route = _state.stamp;
    final walletEpoch = _walletEntryEpoch;
    final inventoryEpoch = sessionProjection.inventoryEpoch;
    final entry = flow == CredentialFlow.unlock
        ? _inventoryReads.entryPresentation
        : null;
    final lease = _privateOwner.current;
    final selection = WalletSelectionController.latest;
    final number = selectedWalletNumber;
    final review = requests.review;
    final header = review is SharedRoundReviewReady
        ? review.review.isVoting
              ? const CredentialSigningHeader.vote()
              : review.review.totalLeavingZat > 0
              ? CredentialSigningHeader.amount(
                  review.review.network.amount(review.review.totalLeavingZat),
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
        CredentialFlow.unlock => entry?.ready,
        CredentialFlow.account => _accountRead?.presentation.future,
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
                ? inventoryEpoch != sessionProjection.inventoryEpoch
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
          entry?.retain();
        }
        return true;
      },
    );
  }

  bool get _selectionDraining => sessionProjection.selectionDraining;
  bool get _sessionLockFailed => sessionProjection.sessionLockFailed;
  bool get _privacyUnavailable => sessionProjection.privacyUnavailable;
  bool get privacyLockFailure =>
      _sessionLockFailed ||
      _privacyUnavailable ||
      (stage == AppStage.storageBlocked &&
          recoveryMessage == AppMessage.custodyCleanupUncertain);
  bool get preparingExplicitLock => _entry.preparingExplicitLock;

  void _showSessionFault() {
    _inventoryReads.clearPending();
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
    final change = sessionProjection.adoptSession(state);
    if (change == null) return;
    final previous = change.previous;
    final command = _privateOwner.current?.kind;
    if (state.selection == SessionSelection.locking ||
        (state.selection == SessionSelection.locked &&
            !_active &&
            command == PrivateOperationKind.retirement)) {
      _retirement.selectionRetired();
    }
    // An inventory probe can temporarily mask this same context before its
    // reply. Preserve that read's route/diagnostic owner, while native context
    // admission remains unavailable. A real selection/hidden change still retires it.
    final inventoryContextObservation =
        _inventoryReads.inFlight &&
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
      displayOwner.discardIdentity();
      displayOwner.discardSettingsName();
      // Its cached Security log rows belong to the previous context.
      _walletSettings.discardPresentation();
      accountAvatars.invalidate(preservePresentation: ownsTransition);
      if (!ownsTransition) {
        displayOwner.clearReturnTarget();
        displayOwner.invalidate();
        displayOwner.clearHomePresentation();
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
        if (previous.context.available) _inventoryReads.requestOnResume();
      }
    }
    if (state.storageFault || state.lockFailed) {
      _showSessionFault();
    } else if (state.addition &&
        state.selection != SessionSelection.locking &&
        (_addition.transferring ||
            _walletEntryState == WalletEntryState.adding)) {
      if (_walletEntryState != WalletEntryState.adding) {
        _retireWalletPresentation(forAddition: true);
        sessionProjection.recordAddition();
      }
    } else if ((state.selection == SessionSelection.locked ||
            state.selection == SessionSelection.locking) &&
        previous != null &&
        (previous.selection != state.selection ||
            previous.addition != state.addition) &&
        (command != PrivateOperationKind.walletLock ||
            (_addition.transferring &&
                state.selection == SessionSelection.locking)) &&
        !_retirement.pending) {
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
          _contextChange.retire();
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
          _inventoryReads.queueColdEntry();
        }
      }
    }
    _retirement.reconcile();
    _discardClosedSessionRequestNotice();
    notifyListeners();
    if (_active &&
        _inventoryReads.hasPending &&
        !_selectionDraining &&
        !privacyLockFailure) {
      scheduleMicrotask(() {
        if (!_disposed && _active) unawaited(_inventoryReads.drain());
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
    return sessionProjection.sessionChanges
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
          displayOwner.homePresentationSettled &&
              (hasViewingContext || homeAccessUnavailable),
        _ => false,
      };
  bool _dispatch(AppEvent event, {AppRouteStamp? from}) =>
      _state.dispatch(event, from: from ?? _state.stamp);
  final _privateOwner = PrivateOperationOwner();
  final _operationPresentations =
      <PrivateOperationLease, _OperationPresentation>{};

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
          _inventoryReads.hasPending) {
        // Settings owns its authoritative readback before the public result
        // settles. An inventory read must not make that readback unavailable.
        unawaited(
          (presentation?.ready ?? Future<void>.value()).then((_) {
            if (!_disposed &&
                _active &&
                (stage == AppStage.loading || stage == AppStage.shell)) {
              return _inventoryReads.drain();
            }
          }),
        );
      }
    }
  }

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
      (recoveryBusy && setupFlow.publicFrame == null) ||
      (_expectedCreatedProfile != null &&
          const {AppStage.checklist, AppStage.protection}.contains(stage));
  bool get phraseBusy =>
      _privateOwner.isKind(PrivateOperationKind.phrase) &&
      _privateOwner.current!.phase != PrivateOperationPhase.opening;
  bool phraseAcknowledged = false;
  AppMessage? phraseMessage;
  NativeFailure? _phraseAttemptFailure;
  bool get retirementBusy => _retirement.busy;
  AppMessage? get retirementMessage => _retirement.message;
  set retirementMessage(AppMessage? value) => _retirement.message = value;
  RetirementDiagnostic? get retirementDiagnostic => _retirement.diagnostic;
  AppStage _phraseOrigin = AppStage.shell;
  bool get phraseFromStorage => _phraseOrigin == AppStage.storageBlocked;
  String? _phraseId;
  int _phraseEpoch = 0;
  bool get _phraseClosing =>
      _privateOwner.isKind(PrivateOperationKind.phrase) &&
      _privateOwner.current!.phase == PrivateOperationPhase.closing;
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
  int _seenSigningReadSerial = 0;
  int _seenBiometricPolicyChangeSerial = 0;
  Completer<void>? _resume;
  RecoveryProfile? _expectedCreatedProfile;
  int _setupCompletionSerial = 0;
  String? get _establishedProfile => sessionProjection.establishedProfile;
  bool get _establishedInventoryFault =>
      sessionProjection.establishedInventoryFault;
  bool _setupCleanupFault = false;
  CustodyFault? _ownCustodyFault;
  _PrivateRead? get _accountRead => _accountReveal.read;
  _PrivateRead? _phraseRead;
  Future<void>? _phraseCleanup;
  AppStage _guideOrigin = AppStage.storageBlocked;
  RecoveryTopic recoveryTopic = RecoveryTopic.deviceFault;
  VaultProblem? guideProblem;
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
      !extraWords.cleanupUncertain &&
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

  bool get _privateWork =>
      _inventoryReads.authenticating ||
      !_privateOwner.isIdle ||
      _retirement.pending ||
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
  VaultProblem get storageProblem => sessionProjection.storageProblem;

  void _newPrivateRoute() {
    ++_navigationEpoch;
    ++_privateRouteEpoch;
    _phraseAttemptFailure = null;
    sessionProjection.clearInventoryDiagnostic();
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
      sessionProjection.invalidateObservation();
      displayOwner.invalidate();
      sessionProjection.finishObservationBusy();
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
        read.cleanupEpoch == (phrase ? _phraseEpoch : _accountReveal.epoch) &&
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
      _addition.checkingCapacity ||
      networkBusy ||
      autoLock.changing ||
      oneTimeAddressVerification.changing ||
      signer.busy ||
      inventoryBusy ||
      _inventoryReads.authenticating ||
      recoveryBusy ||
      phraseBusy ||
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
  bool get canViewRecoveryWords =>
      !hasPassphraseWallet &&
      !homeConnectionBlocked &&
      _walletEntryState == WalletEntryState.opened &&
      _networkVerified &&
      !busy &&
      !_setupCleanupFault &&
      custodyFault == null &&
      inventory?.recoveryEligible == true &&
      !_retirement.pending &&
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
      (_addition.welcome && _walletEntryState == WalletEntryState.opened) ||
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
      _addition.invalidateCapacity();
      _inventoryReads.pause();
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
      _inventoryReads.resume();
    }
    notifyListeners();
  }

  Future<void> refreshInventory() => _inventoryReads.refresh();

  Future<void> refreshAccountName() async {
    if (_disposed || !_active || stage != AppStage.shell || !hasLockedVault) {
      displayOwner.invalidate(notify: true);
      return;
    }
    if (accountNames.busy) return;
    await _loadPresentationForVerifiedVault();
  }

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

  /// Drops display caches and publication epochs, without editing stored metadata
  /// or abandoning native owners that still have to drain.
  void _retireWalletPresentation({bool forAddition = false}) {
    _entry.clearLockPresentation();
    _contextChange.clearClosing();
    _walletSettings.resetPresentation();
    _preparationSettingsVisit = null;
    sessionProjection.discardSummary();
    displayOwner.discardIdentity();
    _addition.retire(forAddition: forAddition);
    sessionProjection.recordEntryClosed();
    _inventoryReads.clearEmptyInspection();
    sessionProjection.retireEntry();
    sessionProjection.invalidateObservation();
    ++_navigationEpoch;
    ++_privateRouteEpoch;
    _inventoryReads.retireObservation();
    sessionProjection.clearEstablishedObservation();
    _expectedCreatedProfile = null;
    sessionProjection.clearEstablishedMismatch();
    displayOwner.retire();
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

  Future<void> openPassphraseWallet() => _contextChange.openPassphraseWallet();
  Future<void> closePassphraseWallet() =>
      _contextChange.closePassphraseWallet();
  Future<bool> _loadPresentationForVerifiedVault() =>
      _contextChange.loadPresentationForVerifiedVault();
  Future<void> _refreshContextAfterRefusal() =>
      _contextChange.refreshContextAfterRefusal();
  Future<void> _refreshWalletSummary() => _contextChange.refreshWalletSummary();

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
    displayOwner.invalidate();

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
        sessionProjection.recordEntryClosed();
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
        _addition.returnToWelcome();
        sessionProjection.requireAuthentication();
        _inventoryReads.clearPending();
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
          _inventoryReads.clearPending();
          _dispatch(AppEvent.storageFault);
        } else {
          await _inventoryReads.afterProtectedRead();
        }
        if (!_active && !setupFlow.cleanupUncertain) {
          final waiting = _beginOperation(PrivateOperationKind.recovery);
          _resume ??= Completer<void>();
          await _resume!.future;
          _settleOperation(waiting, PrivateCloseOutcome.released);
          if (!_disposed) {
            await _inventoryReads.afterProtectedRead();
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
    await _inventoryReads.afterProtectedRead();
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
      if (!_disposed &&
          epoch == _phraseEpoch &&
          _inventoryReads.foregroundDeferred) {
        await _inventoryReads.drain(routeExit: true);
      }
      read?.presented();
      done.complete();
    }());
    return done.future;
  }

  bool get showingReceiveAddress => _accountReveal.showingReceiveAddress;
  bool get receiveQuantumSafe => _accountReveal.receiveQuantumSafe;
  bool get quantumSafeReceiveAvailable =>
      _accountReveal.quantumSafeReceiveAvailable;
  bool get accountQuantumStorageAvailable =>
      _accountReveal.accountQuantumStorageAvailable;
  bool get waitingForReceiveAddress => _accountReveal.waitingForReceiveAddress;
  bool get canOpenAccountReveal => _accountReveal.canOpen;

  void openAccountReveal() => _accountReveal.open(receiveAddress: false);
  void openReceiveAddress() => _accountReveal.open(receiveAddress: true);
  Future<void> selectReceiveAddress({required bool quantumSafe}) =>
      _accountReveal.selectReceiveAddress(quantumSafe: quantumSafe);
  Future<void> rotateReceiveAddress() => _accountReveal.rotateReceiveAddress();
  Future<void> checkFromReceiveAddress() =>
      _accountReveal.checkFromReceiveAddress();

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
      _retirement.backgrounded();
      if (stage == AppStage.phraseView) unawaited(closePhraseView());
      if (stage == AppStage.accountReveal) unawaited(closeAccountReveal());
    }
    if (actualBackground) {
      // Host visibility is presentation only. It cannot close a hidden context
      // or predict whether an OS prompt is actual background.
      displayOwner.retainHomePresentationForForegroundRefresh();
      displayOwner.invalidate(
        preserveHomePresentation: true,
        preserveAvatarPresentation: true,
      );
      displayOwner.discardIdentity();
      _inventoryReads.requestOnResume();
    }
    setActive(state == AppLifecycleState.resumed);
    if (state == AppLifecycleState.resumed && _preservesPreparationSettings) {
      _preparationSettingsVisit!.returned = true;
      _finishPreparationSettingsVisit();
    }
    if (state == AppLifecycleState.resumed) {
      _retirement.reconcile(resumed: true);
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

    return _scanHandoff.prepareSelection(
      selection,
      transfer: (kind) => transfer(switch (kind) {
        PrivateOperationKind.request => AppEvent.selectUnifiedRequest,
        PrivateOperationKind.address => AppEvent.selectUnifiedAddress,
        _ => throw const NativeFailure('invalid_unified_scan_selection'),
      }, kind),
      onCommitted: notifyListeners,
    );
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
    await _scanHandoff.closeUnified(
      route: route,
      closePresentation: unified.closePresentation,
      afterHidden: afterHidden,
      awaitExit: _awaitPresentationExit,
      beginClose: () {
        final lease = _privateOwner.current;
        if (lease != null) _privateOwner.close(lease);
        final epoch = ++_navigationEpoch;
        return ScanCloseAttempt(
          settle: (outcome) {
            if (_privateOwner.owns(lease)) _settleOperation(lease, outcome);
          },
          isCurrent: () => !_disposed && epoch == _navigationEpoch,
          failed: () {
            _setupCleanupFault = true;
            recoveryMessage = AppMessage.unifiedScanCleanup;
            _dispatch(AppEvent.storageFault);
          },
          closeRoute: () => _dispatch(AppEvent.closeUnifiedScan, from: route),
          publish: notifyListeners,
          drain: () async {
            if (_inventoryReads.foregroundDeferred) {
              await _inventoryReads.drain(routeExit: true);
            }
          },
        );
      },
    );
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
    await _inventoryReads.drain(routeExit: true);
  }

  Future<void> completeRequestResponse({
    Future<void> Function()? afterHidden,
  }) => hideRequestResponse(afterHidden: afterHidden);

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
    await _scanHandoff.closeAddress(
      beginClose: () {
        final lease = _privateOwner.current;
        if (lease != null) _privateOwner.close(lease);
        final epoch = ++_navigationEpoch;
        return ScanCloseAttempt(
          settle: (outcome) {
            _settleOperation(lease, outcome);
          },
          isCurrent: () => !_disposed && epoch == _navigationEpoch,
          failed: () {
            _setupCleanupFault |= addresses.hasCleanupFault;
            recoveryMessage = AppMessage.addressCleanup;
            _dispatch(AppEvent.storageFault);
          },
          closeRoute: () => _dispatch(AppEvent.closeAddress, from: route),
          publish: notifyListeners,
          drain: () => _inventoryReads.drain(routeExit: true),
        );
      },
    );
  }

  Future<void> closeRequestReview({
    Future<void> Function()? afterHidden,
  }) async {
    if (stage != AppStage.requestReview) return;
    final route = _state.stamp;
    await _scanHandoff.closeRequest(
      afterHidden: afterHidden,
      awaitExit: _awaitPresentationExit,
      beginClose: () {
        final lease = _privateOwner.current;
        if (lease != null) _privateOwner.close(lease);
        final epoch = ++_navigationEpoch;
        return ScanCloseAttempt(
          settle: (outcome) {
            _settleOperation(lease, outcome);
          },
          isCurrent: () => !_disposed && epoch == _navigationEpoch,
          failed: () {
            _setupCleanupFault |= requests.hasCleanupFault;
            recoveryMessage = AppMessage.sharedRequestCleanup;
            _dispatch(AppEvent.storageFault);
          },
          closeRoute: () => _dispatch(AppEvent.closeRequest, from: route),
          publish: notifyListeners,
          drain: () => _inventoryReads.drain(routeExit: true),
        );
      },
    );
  }

  void acknowledgeAccount(bool value) => _accountReveal.acknowledge(value);
  Future<void> revealAccount({bool quantumStorage = false}) =>
      _accountReveal.reveal(quantumStorage: quantumStorage);

  Future<void> closeAccountReveal({
    bool returnHome = true,
    AppMessage? message,
  }) {
    if (_accountReveal.closing) {
      return _accountReveal.joinClose(returnHome: returnHome, message: message);
    }
    if (stage != AppStage.accountReveal && !_accountReveal.hasOperation) {
      return Future<void>.value();
    }
    final lease = _privateOwner.isKind(PrivateOperationKind.account)
        ? _privateOwner.current
        : null;
    if (lease != null) _privateOwner.close(lease);
    final route = _state.stamp;
    final (:done, :epoch, :id, :read) = _accountReveal.beginClose(
      returnHome: returnHome,
      message: message,
    );

    if (!_disposed) notifyListeners();
    unawaited(() async {
      try {
        if (id != null) {
          await _waitForHiddenFrame();
          await _accountReveal.cancel(id);
        }
      } catch (_) {
        _setupCleanupFault = true;
      }
      _settleOperation(lease, PrivateCloseOutcome.released);
      if (!_disposed && epoch == _accountReveal.epoch) {
        if (_accountReveal.returnHomeAfterCleanup) {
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
        if (_inventoryReads.foregroundDeferred) {
          await _inventoryReads.drain(routeExit: true);
        }
      }
      read?.presented();
      done.complete();
    }());
    return done.future;
  }

  void accountPresentationShown(String id, AccountDisplay display) =>
      _accountReveal.presentationShown(id, display);

  bool get canOpenRetirement => _retirement.canOpen;
  bool get canLaunchRetirement => _retirement.canLaunch;
  bool get canCheckRetirement => _retirement.canCheck;

  void openRetirement() => _retirement.open();
  Future<void> launchRetirement() => _retirement.launch();
  Future<void> checkRetirementAgain() => _retirement.checkAgain();
  Future<void> closeRetirement() => _retirement.close();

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
    if (stage == AppStage.retirement && _retirement.fromRecoveryGuide) {
      recoveryTopic = topic;
      unawaited(closeRetirement());
      return;
    }
    if (stage != AppStage.recoveryGuide) {
      _guideOrigin = stage;
      guideProblem = stage == AppStage.storageBlocked ? storageProblem : null;
    }
    ++_navigationEpoch;
    sessionProjection.invalidateObservation();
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
    await _inventoryReads.drain();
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
      if (_inventoryReads.hasPending || _inventoryReads.foregroundDeferred) {
        await _inventoryReads.drain(routeExit: true);
      } else {
        await _loadPresentationForVerifiedVault();
      }
    }
  }

  Future<void> begin() => _addition.begin();
  Future<void> beginRestore() => _addition.beginRestore();
  void continueSetupIntroduction() => _addition.continueSetupIntroduction();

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

  Future<void> openOfflineUpdate() => _walletSettings.openOfflineUpdate();
  void closeOfflineUpdate() => _walletSettings.closeOfflineUpdate();

  void selectSection(AppSection value) {
    if (busy) return;
    if (value == AppSection.home) _walletSettings.cancelNavigation();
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

  Future<void> setAutoLock(AutoLockDelay value) =>
      _walletSettings.setAutoLock(value);
  Future<void> setOneTimeAddressVerification(bool value) =>
      _walletSettings.setOneTimeAddressVerification(value);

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
    if (_addition.cancelPending()) return;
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
      _walletSettings.advanceSecurityRevision();
    }
    if (_seenSigningReadSerial != requests.protectedReadSerial) {
      _seenSigningReadSerial = requests.protectedReadSerial;
      _inventoryReads.queueProtectedReadReturn();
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
      final settlement = _scanHandoff.observeSettlement(
        outcome,
        onScanRoute: stage == AppStage.unifiedScan,
      );
      if (settlement == ScanSettlement.cleanupFailed) {
        _setupCleanupFault = true;
        recoveryMessage = AppMessage.unifiedScanCleanup;
        _dispatch(AppEvent.storageFault, from: route);
      } else if (settlement == ScanSettlement.released ||
          settlement == ScanSettlement.contextRefused) {
        if (settlement == ScanSettlement.contextRefused) {
          unawaited(_refreshContextAfterRefusal());
        }
        if (!_scanHandoff.suppressesAutomaticExit(route)) {
          _dispatch(AppEvent.closeUnifiedScan, from: route);
        }
      }
    }
    _blockAfterCleanup();
    notifyListeners();
  }

  void _clearUnifiedScanFailure() {
    _scanHandoff.clearFailure();
  }

  /// Dismisses the completed scan diagnostic shown on Home.
  void dismissUnifiedScanFailure() {
    if (_unifiedScanFailureNotice == null) return;
    _clearUnifiedScanFailure();
    notifyListeners();
  }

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
    _disposed = true;
    displayOwner.discardIdentity();
    _recoveryCloseTimer?.cancel();
    _inventoryReads.dispose();
    _phraseRead?.presented();
    _accountRead?.presented();
    for (final presentation in _operationPresentations.values) {
      presentation.complete();
    }
    _operationPresentations.clear();
    _walletSettings.resetPresentation();
    setupFlow.removeListener(_forwardSetupFlowChange);
    setupFlow.dispose();
    _contextChange.dispose();
    extraWords.removeListener(_extraWordChanged);
    extraWords.dispose();
    unawaited(_sessionSubscription?.cancel());
    sessionProjection.dispose();
    ++_navigationEpoch;
    sessionProjection.invalidateObservation();
    displayOwner.invalidate();
    _accountReveal.invalidate();
    ++_phraseEpoch;
    _retirement.dispose();
    final phraseId = _phraseId;
    _phraseId = null;
    if (phraseId != null) {
      unawaited(_phrase.cancel(phraseId).catchError((_) {}));
    }
    _accountReveal.dispose();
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
    displayOwner.removeListener(_forwardDisplayChange);
    displayOwner.dispose();
    requests.removeListener(_forwardSignerChange);
    requests.dispose();
    addresses.removeListener(_forwardSignerChange);
    addresses.dispose();
    unified.removeListener(_forwardUnifiedChange);
    unified.dispose();
    super.dispose();
  }
}
