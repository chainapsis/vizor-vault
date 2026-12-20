import '../core/design/widgets/vault_button.dart';
import '../features/home/state/home_attention.dart';
import '../features/connectivity/widgets/home_connection_warning.dart';
import '../core/copy/screen_copy.dart';
import '../core/copy/shell_copy.dart';
import '../core/copy/app_copy.dart';
import '../core/copy/app_messages.dart';
import '../core/copy/controller_copy.dart';
import '../core/copy/controller_messages.dart';
import '../core/copy/model_copy.dart';

import 'dart:async';

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';

import '../core/design/widgets/vault_text_link.dart';
import '../core/design/widgets/vault_window_layout.dart';

import '../features/setup/screens/how_it_works_screen.dart';
import '../features/setup/screens/setup_lock_screen.dart';
import '../features/setup/screens/setup_backup_screens.dart';
import '../features/setup/screens/recovery_input_screen.dart';

import 'package:flutter/services.dart' show SystemUiOverlayStyle;

import '../core/native/native_client.dart';
import '../features/setup/native/recovery_client.dart';
import '../core/wallet/signer_network_client.dart';
import '../features/account/screens/account_screen.dart';
import '../features/settings/screens/offline_update_screen.dart';
import '../features/account/screens/receive_address_screen.dart';
import '../features/wallet/native/vault_client.dart' show VaultInspectionCode;
import '../features/wallet/screens/account_avatar_picker.dart';
import '../core/design/widgets/vault_identity.dart';
import '../features/wallet/screens/wallet_entry_public_screen.dart';
import '../features/wallet/screens/extra_word_screen.dart';
import '../features/wallet/state/extra_word_route_controller.dart';
import '../features/address_check/screens/address_screen.dart';
import '../features/address_check/state/address_controller.dart'
    show AddressPhase;
import 'app_controller.dart';
import '../features/connectivity/state/connection_state_controller.dart';
import '../features/home/widgets/home_presentation.dart';
import '../features/home/screens/home_content.dart';
import '../features/home/screens/home_status_content.dart';
import '../features/home/widgets/padlock_preload.dart';
import '../features/setup/screens/setup_screens.dart';
import '../features/settings/screens/settings_screen.dart';
export '../features/settings/screens/settings_screen.dart' show SettingsScreen;
import '../features/scanning/widgets/qr_camera.dart';
import '../features/signing/state/request_phase.dart';
import '../features/signing/screens/request_refusal_presentation.dart';
import '../core/native/widgets/scan_presentation_commit.dart';
import '../core/design/motion/scan_card_transition.dart';
import '../features/signing/screens/shared_request_screen.dart';
import '../features/scanning/widgets/shared_scan_layout.dart';
import '../features/scanning/screens/unified_scan_screen.dart';
import '../features/recovery/screens/phrase_screen.dart';
import '../features/recovery/screens/word_display_screen.dart';
import '../features/recovery/screens/quiz_display_screen.dart';
import '../core/native/word_display_contract.dart';
import '../features/recovery/screens/recovery_guide.dart';
import '../features/wallet/screens/retirement_screen.dart';
import '../features/wallet/screens/wallet_outcome_screens.dart';
import 'storage/vault_problem.dart';
import 'storage/vault_problem_details.dart';
import '../features/setup/screens/welcome_screen.dart';
import '../core/design/theme/design_tokens.dart';
import '../core/design/widgets/vault_components.dart';
import '../core/design/widgets/vault_result.dart';
import '../core/design/motion/vault_motion.dart';
import '../core/design/widgets/task_components.dart';
import 'navigation/vault_entry_transition.dart';
import '../core/design/accessibility/vault_semantic_ids.dart';
import '../core/design/accessibility/vault_identified_semantics.dart';
import '../core/design/widgets/vault_icon.dart';
import '../core/design/widgets/vault_toast.dart';
import 'vault_toast_presenter.dart';
import '../core/design/theme/tokens.dart';

part 'storage_screen.dart';
part 'home_shell_screen.dart';

/// All wallet-owned routes live below this boundary. Replacing its Navigator
/// disposes sheets, dialogs and pushed pages in the first locked frame, without
/// asking a saving PopScope to authorize departure or retaining an exit animation.
class ProductShell extends StatelessWidget {
  const ProductShell({
    super.key,
    required this.controller,
    this.cameraBuilder,
    this.connectionState,
    this.wordClient,
    this.applicationSettingsService = const PlatformApplicationSettingsClient(),
  });
  final AppController controller;
  final CameraBuilder? cameraBuilder;
  final ConnectionStateController? connectionState;
  final WordDisplayClient? wordClient;
  final ApplicationSettingsClient applicationSettingsService;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final epoch = controller.walletPresentationEpoch;
      return VaultIdentityScope(
        name: controller.homeWalletName,
        shortId: controller.walletDisplayIdentity?.shortId,
        child: VaultToastHost(
          key: ValueKey(epoch),
          enabled:
              controller.hasLockedVault &&
              controller.hasViewingContext &&
              (controller.stage == AppStage.shell ||
                  controller.stage == AppStage.retirement ||
                  (controller.stage == AppStage.accountReveal &&
                      controller.accountDisplay == null)),
          nativeCovered: controller.nativePresentationCovered,
          contextToken: (controller.section, controller.stage),
          child: VaultToastPresenter(
            controller: controller,
            child: _WalletRouteBoundary(
              allowApplicationBack:
                  controller.stage == AppStage.welcome &&
                  !controller.hasWalletAdditionRoute,
              child: _ProductShellPage(
                controller: controller,
                cameraBuilder: cameraBuilder,
                connectionState: connectionState,
                wordClient: wordClient,
                applicationSettingsService: applicationSettingsService,
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _WalletRouteBoundary extends StatefulWidget {
  const _WalletRouteBoundary({
    required this.child,
    required this.allowApplicationBack,
  });
  final bool allowApplicationBack;
  final Widget child;
  @override
  State<_WalletRouteBoundary> createState() => _WalletRouteBoundaryState();
}

class _WalletRouteBoundaryState extends State<_WalletRouteBoundary> {
  final _navigator = GlobalKey<NavigatorState>();
  @override
  Widget build(BuildContext context) => PopScope(
    canPop: widget.allowApplicationBack,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) unawaited(_navigator.currentState?.maybePop());
    },
    child: Navigator(
      key: _navigator,
      observers: [?VaultToastHost.observerOf(context)],
      onGenerateRoute: (_) => PageRouteBuilder<void>(
        allowSnapshotting: false,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
        pageBuilder: (_, _, _) => widget.child,
      ),
    ),
  );
}

class _ProductShellPage extends StatefulWidget {
  const _ProductShellPage({
    required this.controller,
    this.cameraBuilder,
    this.connectionState,
    this.wordClient,
    this.applicationSettingsService = const PlatformApplicationSettingsClient(),
  });

  final AppController controller;
  final CameraBuilder? cameraBuilder;
  final ConnectionStateController? connectionState;
  final WordDisplayClient? wordClient;
  final ApplicationSettingsClient applicationSettingsService;

  @override
  State<_ProductShellPage> createState() => _ProductShellPageState();
}

class _ProductShellPageState extends State<_ProductShellPage> {
  final _homeKey = GlobalKey();
  // The public origin moves below phrase preparation without remounting it.
  // This key is still disposed by the wallet-owned route boundary.
  final _publicShellKey = GlobalKey();
  // Reparent only the public frame; display owners remain purpose scoped.
  final _setupWordSurfaceKey = GlobalKey();
  final _phraseWordSurfaceKey = GlobalKey();
  final _scanCardKey = GlobalKey<ScanCardTransitionState>();
  bool _closingScan = false;
  final _responseExitKey = GlobalKey<ScanCardTransitionState>();
  final _responsePlateKey = GlobalKey();
  Rect? _responseExitPlateBounds;
  bool _closingResponse = false;
  bool _backRunning = false;
  BuildContext? _setupExitPromptContext;
  SetupFlowSnapshot? _setupExitFrame;
  bool Function()? _restoreHasProgress;
  bool _settingsHasEntered = false;
  late int _seenSetupSerial;
  int _entrySerial = 0;
  bool _showHomeIntroduction = false;
  AppController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _seenSetupSerial = controller.setupCompletionSerial;
    _showHomeIntroduction = controller.homeIntroductionPending;
    controller.addListener(_observeSetup);
    _preloadHome();
  }

  void _preloadHome() {
    if (controller.stage == AppStage.protection) {
      PadlockPreload.start(after: PadlockPreload.afterEntrance);
    }
  }

  @override
  void didUpdateWidget(covariant _ProductShellPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, controller)) {
      oldWidget.controller.removeListener(_observeSetup);
      _seenSetupSerial = controller.setupCompletionSerial;
      _entrySerial = 0;
      _settingsHasEntered = false;
      _showHomeIntroduction = controller.homeIntroductionPending;
      controller.addListener(_observeSetup);
    }
  }

  void _observeSetup() {
    _preloadHome();
    if (_setupExitFrame != null &&
        !identical(_setupExitFrame, controller.setupFlow.publicFrame)) {
      final prompt = _setupExitPromptContext;
      _setupExitFrame = null;
      _setupExitPromptContext = null;
      if (prompt != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (prompt.mounted && ModalRoute.of(prompt)?.isCurrent == true) {
            Navigator.of(prompt).pop(false);
          }
        });
      }
    }
    if (controller.stage != AppStage.shell && _entrySerial != 0) {
      setState(() => _entrySerial = 0);
    }
    if (controller.setupCompletionSerial != _seenSetupSerial) {
      _seenSetupSerial = controller.setupCompletionSerial;
      if (controller.stage == AppStage.shell) {
        setState(() {
          _showHomeIntroduction = controller.setupCompletedFirstWallet;
          _entrySerial = _showHomeIntroduction ? 0 : _seenSetupSerial;
        });
      }
    }
  }

  @override
  void dispose() {
    controller.removeListener(_observeSetup);
    super.dispose();
  }

  void _begin(RecoveryMode mode) {
    if (mode == RecoveryMode.restore) {
      unawaited(controller.beginRestore());
    } else {
      unawaited(controller.begin());
    }
  }

  /// The exhausted backup page offers only Show my words, so Android Back
  /// matches the absent iOS Back control there.
  bool get _setupBackAvailable =>
      controller.setupFlowCanGoBack &&
      controller.setupFlow.publicFrame?.phase != SetupFlowPhase.backupExhausted;

  Future<void> _goBack() async {
    if (_backRunning || (controller.setupFlow.active && !_setupBackAvailable)) {
      return;
    }
    _backRunning = true;
    try {
      final frame = controller.setupFlow.publicFrame;
      final confirmsSetup =
          frame != null &&
          switch (frame.phase) {
            SetupFlowPhase.wordsReady ||
            SetupFlowPhase.quizReady ||
            SetupFlowPhase.backupConfirmed => true,
            SetupFlowPhase.restoreInput => _restoreHasProgress?.call() == true,
            _ => false,
          };
      if (confirmsSetup && !await _confirmSetupExit(frame)) return;
      _retireWords?.call();
      await _performBack(resetSetup: confirmsSetup);
    } finally {
      _backRunning = false;
    }
  }

  Future<bool> _confirmSetupExit(SetupFlowSnapshot frame) async {
    _setupExitFrame = frame;
    final restore = frame.phase == SetupFlowPhase.restoreInput;
    try {
      final discard = await showVaultDetailsSheet<bool>(
        context,
        title: restore ? 'Discard what you entered?' : 'Discard this setup?',
        closeLabel: 'Keep going',
        child: Builder(
          builder: (promptContext) {
            _setupExitPromptContext = promptContext;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  restore
                      ? "You'll need to enter your words again. Your written backup is still good."
                      : "The 24 words you were shown won't open a vault. You'll get new ones next time.",
                ),
                const SizedBox(height: 24),
                VaultButton(
                  label: 'Keep going',
                  identifier: 'vault.setup.discard.keep',
                  onPressed: () => Navigator.of(promptContext).pop(false),
                ),
                const SizedBox(height: VaultSpace.xs),
                VaultIdentifiedSemantics(
                  identifier: 'vault.setup.discard.confirm',
                  child: VaultTextLink(
                    onPressed: () => Navigator.of(promptContext).pop(true),
                    child: Text(restore ? 'Discard' : 'Discard setup'),
                  ),
                ),
              ],
            );
          },
        ),
      );
      return mounted &&
          discard == true &&
          identical(controller.setupFlow.publicFrame, frame) &&
          controller.setupFlowCanGoBack;
    } finally {
      _setupExitFrame = null;
      _setupExitPromptContext = null;
    }
  }

  VoidCallback _registerRestoreProgress(bool Function() hasProgress) {
    _restoreHasProgress = hasProgress;
    return () {
      if (identical(_restoreHasProgress, hasProgress)) {
        _restoreHasProgress = null;
      }
    };
  }

  VoidCallback? _retireWords;
  VoidCallback _registerWordRetirement(VoidCallback retire) {
    _retireWords = retire;
    return () {
      if (identical(_retireWords, retire)) _retireWords = null;
    };
  }

  Future<void> _performBack({bool resetSetup = false}) async {
    if (controller.extraWords.presented) {
      if (controller.extraWords.phase == ExtraWordPhase.checking) return;
      await controller.extraWords.cancel();
      return;
    }
    if (controller.setupFlow.active) {
      await controller.goBack(resetSetup: resetSetup);
      return;
    }
    if (_closingScan || _closingResponse) return;
    if (controller.stage == AppStage.retirement && controller.retirementBusy) {
      return;
    }
    if (controller.stage == AppStage.unifiedScan) {
      await _closeUnifiedScan();
      return;
    }
    if (const {
          AppStage.shell,
          AppStage.welcome,
          AppStage.storageBlocked,
        }.contains(controller.stage) &&
        controller.section != AppSection.home) {
      if (controller.busy || controller.accountNames.busy) return;
      FocusManager.instance.primaryFocus?.unfocus();
      controller.selectSection(AppSection.home);
      return;
    }
    if (controller.stage == AppStage.requestReview) {
      if (controller.requests.phase == RequestPhase.responded &&
          controller.requests.response != null) {
        return;
      }
      await _requestRequestExit(_closeRequestReview);
      return;
    }
    await controller.goBack();
  }

  Future<void> _closeUnifiedScan() async {
    if (_closingScan) return;
    setState(() => _closingScan = true);
    try {
      await controller.closeUnifiedScan(afterHidden: _closeScanCard);
    } finally {
      if (mounted) setState(() => _closingScan = false);
    }
  }

  Future<void> _closeRequestReview() async {
    if (_closingScan) return;
    final scanning = _pageIdentity == 'shared-scan';
    if (scanning) setState(() => _closingScan = true);
    try {
      await controller.closeRequestReview(
        afterHidden: scanning ? _closeScanCard : null,
      );
    } finally {
      if (mounted && scanning) setState(() => _closingScan = false);
    }
  }

  Future<void> _completeResponse() async {
    if (_closingResponse) return;
    if (controller.requests.response == null) return;
    setState(() {
      _responseExitPlateBounds = _visibleResponsePlateBounds();
      _closingResponse = true;
    });
    try {
      await controller.completeRequestResponse(
        afterHidden: () async {
          // Commit the concealed surface before animating even when the
          // acknowledgement arrived within the same Flutter frame.
          if (_responseExitKey.currentState == null) {
            await WidgetsBinding.instance.endOfFrame;
          }
          if (mounted) await _responseExitKey.currentState?.close();
        },
      );
    } finally {
      if (mounted) {
        setState(() {
          _closingResponse = false;
          _responseExitPlateBounds = null;
        });
      }
    }
  }

  Rect? _visibleResponsePlateBounds() {
    final plate = _responsePlateKey.currentContext?.findRenderObject();
    final page = context.findRenderObject();
    if (plate is! RenderBox || !plate.hasSize || page is! RenderBox) {
      return null;
    }
    final viewport = RenderAbstractViewport.maybeOf(plate);
    if (viewport == null) return null;
    final shown =
        plate.localToGlobal(Offset.zero, ancestor: viewport) & plate.size;
    if (shown.intersect(viewport.paintBounds) != shown) return null;
    return plate.localToGlobal(Offset.zero, ancestor: page) & plate.size;
  }

  Future<void> _closeScanCard() =>
      _scanCardKey.currentState?.close() ?? Future<void>.value();

  Future<bool> _requestRequestExit(Future<void> Function() directExit) async {
    await directExit();
    return true;
  }

  Future<void> _openRequestVaultSettings() async {
    final exitAccepted = await _requestRequestExit(
      controller.closeRequestReview,
    );
    if (!exitAccepted || !mounted || controller.stage != AppStage.shell) return;
    unawaited(controller.openSettings());
  }

  Future<void> _openRequestApplicationSettings() async {
    final exitAccepted = await _requestRequestExit(
      controller.closeRequestReview,
    );
    if (!exitAccepted || !mounted || controller.stage != AppStage.shell) return;
    try {
      await widget.applicationSettingsService.open();
    } on NativeFailure {
      controller.reportApplicationSettingsFailure();
    }
  }

  Future<void> _openUnifiedApplicationSettings() async {
    if (controller.stage != AppStage.unifiedScan) return;
    try {
      await widget.applicationSettingsService.open();
    } on NativeFailure {
      controller.unified.reportApplicationSettingsFailure();
    }
  }

  // Selection transfers ownership before the verdict. Keep the scanner mounted
  // while the address controller verifies, without retaining its camera.
  bool get _checkingAddress =>
      !controller.addresses.covered &&
      controller.addresses.phase == AddressPhase.verifying;

  Object get _pageIdentity {
    if (controller.extraWords.presented) return 'extra-word';
    if (controller.recoveryClosing) return (AppStage.welcome, false);
    if (controller.waitingForReceiveAddress || controller.returningToShell) {
      return AppStage.shell;
    }
    final frame = controller.setupFlow.publicFrame;
    if (frame != null) {
      if (frame.phase == SetupFlowPhase.lockChoice) {
        return ('setup-lock', frame.id, frame.generation);
      }
      return ('setup-flow', frame);
    }
    return switch (controller.stage) {
      AppStage.welcome => (
        AppStage.welcome,
        controller.showingAdditionIntroduction,
      ),
      AppStage.checklist => (
        AppStage.checklist,
        controller.setupIntroductionPending,
      ),
      AppStage.unifiedScan => 'shared-scan',
      AppStage.addressCheck when _checkingAddress => 'shared-scan',
      AppStage.requestReview when _closingResponse => 'response-exit',
      AppStage.requestReview
          when _closingScan ||
              controller.requests.showsUnifiedScanPresentation =>
        'shared-scan',
      _ => controller.stage,
    };
  }

  bool get _ordinaryPage =>
      controller.waitingForReceiveAddress ||
      controller.returningToShell ||
      (controller.stage == AppStage.accountReveal &&
          controller.showingReceiveAddress) ||
      const {
        AppStage.welcome,
        AppStage.checklist,
        AppStage.protection,
        AppStage.shell,
        AppStage.recoveryGuide,
        AppStage.retirement,
        AppStage.requestReview,
        AppStage.walletFull,
        AppStage.offlineUpdate,
        AppStage.storageBlocked,
      }.contains(controller.stage);

  bool get _allowsIosEdgeBack => controller.extraWords.presented
      ? controller.extraWords.inputEnabled
      : controller.setupFlow.publicFrame != null
      ? _setupBackAvailable
      : switch (controller.stage) {
          AppStage.retirement => !controller.retirementBusy,
          AppStage.welcome => controller.hasWalletAdditionRoute,
          AppStage.checklist || AppStage.protection =>
            !controller.busy || controller.canLeavePublicProbe,
          AppStage.shell =>
            controller.section == AppSection.settings &&
                !controller.busy &&
                !controller.accountNames.busy,
          AppStage.walletFull ||
          AppStage.offlineUpdate ||
          AppStage.recoveryGuide ||
          AppStage.phraseView ||
          AppStage.accountReveal ||
          AppStage.addressCheck ||
          AppStage.unifiedScan => true,
          AppStage.requestReview =>
            controller.requests.phase != RequestPhase.responded ||
                controller.requests.response == null,
          _ => false,
        };

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    // Screens without an app bar would otherwise keep the light status icons
    // that Home and Welcome request for their dark ground.
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value:
          theme.appBarTheme.systemOverlayStyle ??
          (theme.brightness == Brightness.dark
              ? SystemUiOverlayStyle.light
              : SystemUiOverlayStyle.dark),
      child: ScanCardBackdrop(
        transitionKey: _scanCardKey,
        builder: (context) => HomeScreen(
          key: _homeKey,
          controller: controller,
          connectionState: widget.connectionState,
        ),
        child: _buildShell(context),
      ),
    );
  }

  Widget _setupPublicFrame(SetupFlowSnapshot frame, {bool inert = false}) {
    final flow = controller.setupFlow;
    final back = controller.setupFlowCanGoBack || inert
        ? () => unawaited(_goBack())
        : null;
    VoidCallback? action(SetupBackupAction value) =>
        controller.setupBackupCanAct
        ? () => unawaited(flow.continueBackup(value))
        : null;
    final (identifier, screen) = switch (frame.phase) {
      SetupFlowPhase.lockChoice => (
        VaultSemanticIds.screenSetupLock,
        SetupLockScreen(
          method: flow.method,
          useBiometrics: flow.useBiometrics,
          biometricName: frame.biometricName!,
          biometricAvailability: frame.biometricAvailability!,
          onMethodChanged: flow.selectMethod,
          onUseBiometricsChanged: flow.selectBiometrics,
          shuffle: controller.offersPinShuffle
              ? flow.shuffleChoice ?? controller.pinShuffle.enabled
              : null,
          onShuffleChanged: flow.selectShuffle,
          shuffleError: controller.pinShuffle.error,
          onShuffleRetry: () => unawaited(controller.pinShuffle.load()),
          onContinue: () => unawaited(controller.continueSetupLock()),
          onBack: () => unawaited(_goBack()),
        ),
      ),
      SetupFlowPhase.backupIntroduction => (
        VaultSemanticIds.screenSetupBackupIntroduction,
        SetupBackupIntroductionScreen(
          surfaceKey: _setupWordSurfaceKey,
          onShowWords: action(SetupBackupAction.revealWords),
          onBack: back,
        ),
      ),
      SetupFlowPhase.restoreInput => (
        'vault.recovery.input.screen',
        RecoveryInputScreen(
          key: ValueKey((frame.id, frame.generation, frame.revision)),
          flow: flow,
          frame: frame,
          onBack: back,
          registerRetirement: _registerWordRetirement,
          registerProgress: _registerRestoreProgress,
        ),
      ),
      SetupFlowPhase.backupExhausted => (
        VaultSemanticIds.screenSetupBackupExhausted,
        SetupBackupExhaustedScreen(
          onShowWords: action(SetupBackupAction.showWordsAgain),
        ),
      ),
      SetupFlowPhase.wordsReady => (
        'vault.wordDisplay.setup',
        SetupWordDisplayScreen(
          surfaceKey: _setupWordSurfaceKey,
          key: ValueKey((frame.id, frame.generation, frame.revision)),
          client: widget.wordClient!,
          registerWordRetirement: _registerWordRetirement,
          flow: flow,
          frame: frame,
          onBack: back,
        ),
      ),
      SetupFlowPhase.quizReady => (
        'vault.quizDisplay.setup',
        SetupQuizDisplayScreen(
          key: ValueKey((frame.id, frame.generation, frame.revision)),
          client: widget.wordClient!,
          registerWordRetirement: _registerWordRetirement,
          flow: flow,
          frame: frame,
          onBack: back,
        ),
      ),
      SetupFlowPhase.backupConfirmed || SetupFlowPhase.saving => (
        VaultSemanticIds.screenSetupBackupConfirmed,
        SetupBackupConfirmedScreen(
          saving: frame.phase == SetupFlowPhase.saving,
          onSave: action(SetupBackupAction.save),
          onBack: back,
        ),
      ),
      _ => throw StateError('Not a public setup frame'),
    };
    if (frame.phase == SetupFlowPhase.lockChoice) {
      // Native admission keeps the same public paint. Gate interaction at the
      // screen boundary instead of making its controls look disabled.
      final blocked = inert || !controller.setupLockInteractive;
      return ExcludeSemantics(
        excluding: blocked,
        child: ExcludeFocus(
          excluding: blocked,
          child: IgnorePointer(ignoring: blocked, child: screen),
        ),
      );
    }
    return Semantics(identifier: identifier, child: screen);
  }

  Widget _mainShell({bool phraseGround = false}) => VaultEntryTransition(
    key: _publicShellKey,
    completionSerial: _entrySerial,
    child: MainShell(
      homeKey: _homeKey,
      controller: controller,
      connectionState: widget.connectionState,
      revealSettings: !_settingsHasEntered,
      onSettingsEntered: () => _settingsHasEntered = true,
      onSettingsBack: phraseGround
          ? () => unawaited(controller.closePhraseView())
          : null,
      settingsBackIdentifier: phraseGround
          ? VaultSemanticIds.phraseClose
          : VaultSemanticIds.actionBack,
      firstRun: _showHomeIntroduction,
      onDismissIntroduction: () {
        controller.acknowledgeHomeIntroduction();
        setState(() => _showHomeIntroduction = false);
      },
    ),
  );

  Widget _setupGround() {
    final last = controller.setupFlow.lastPublicFrame;
    final Widget ground;
    if (last != null && controller.stage != AppStage.welcome) {
      ground = _setupPublicFrame(last, inert: true);
    } else if (controller.stage == AppStage.welcome) {
      return _welcome(inert: true);
    } else {
      return _preparation(inert: true);
    }
    return ExcludeSemantics(
      child: ExcludeFocus(child: IgnorePointer(child: ground)),
    );
  }

  Widget _phraseGround() {
    if (!controller.phraseFromStorage &&
        controller.section == AppSection.settings) {
      return _mainShell(phraseGround: true);
    }
    // Keep the originating public pixels, with only the read's cancellation
    // action available until its first authorized word payload is adopted.
    return Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(
          child: ExcludeFocus(
            child: IgnorePointer(
              child: controller.phraseFromStorage
                  ? StorageScreen(controller: controller)
                  : _mainShell(),
            ),
          ),
        ),
        Positioned(
          top: 0,
          right: 0,
          child: SafeArea(
            bottom: false,
            minimum: const EdgeInsets.only(top: 2),
            child: VaultCloseButton(
              onPressed: () => unawaited(controller.closePhraseView()),
              label: ScreenCopy.close,
              identifier: VaultSemanticIds.phraseClose,
            ),
          ),
        ),
      ],
    );
  }

  Widget _welcome({bool inert = false, bool resetPending = false}) {
    inert = inert || controller.preparingAdditionFromWelcome;
    return ScanPresentationCommit(
      binding: controller.setupInterruptionReceipt,
      onRendered: controller.acknowledgeSetupInterruption,
      child: ExcludeSemantics(
        excluding: inert,
        child: ExcludeFocus(
          excluding: inert,
          child: IgnorePointer(
            ignoring: inert,
            child: WelcomeScreen(
              onBack: !resetPending && controller.hasWalletAdditionRoute
                  ? () => unawaited(_goBack())
                  : null,
              onCreate: !resetPending && controller.busy && !inert
                  ? null
                  : () => _begin(RecoveryMode.create),
              onRestore: !resetPending && controller.busy && !inert
                  ? null
                  : () => _begin(RecoveryMode.restore),
              resetDelayed: resetPending && controller.recoveryCloseDelayed,
              resetPending: resetPending,
              notice: resetPending || controller.hasWalletAdditionRoute
                  ? null
                  : AppCopy.optional(
                      controller.recoveryMessage ??
                          controller.retirementMessage,
                    ),
              onReviewExposure:
                  controller.recoveryMessage ==
                          AppMessage.recoveryScreenshotExposure &&
                      controller.canOpenRecoveryGuide
                  ? () => unawaited(controller.reviewRecoveryWordExposure())
                  : null,
            ),
          ),
        ),
      ),
    );
  }

  Widget _preparation({bool inert = false}) => ExcludeSemantics(
    excluding: inert,
    child: ExcludeFocus(
      excluding: inert,
      child: IgnorePointer(
        ignoring: inert,
        child: SetupPreparationScreen(
          controller: controller,
          connections: widget.connectionState ?? controller.connections,
          checking: controller.stage == AppStage.protection,
        ),
      ),
    ),
  );

  String? get _scanConnectionStatus {
    if (!controller.hasConnectionWarning) return null;
    return controller.ignoredOfflineRisk
        ? ScreenCopy.onlineIgnored
        : ScreenCopy.connectedToNetwork;
  }

  Widget _buildShell(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => PopScope(
      canPop:
          controller.stage == AppStage.welcome &&
          !controller.hasWalletAdditionRoute,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_goBack());
      },
      child: VaultIosEdgeBack(
        enabled: _allowsIosEdgeBack,
        onBack: () => unawaited(_goBack()),
        child: VaultPageTransition(
          key: ValueKey((controller.walletPresentationEpoch, _entrySerial)),
          identity: _pageIdentity,
          fadePage:
              controller.stage != AppStage.checklist &&
              controller.stage != AppStage.protection &&
              !controller.showingAdditionIntroduction &&
              !(controller.section == AppSection.settings &&
                  (controller.stage == AppStage.shell ||
                      controller.returningToShell ||
                      controller.stage == AppStage.offlineUpdate)),
          // Home follows the opened-store proof. Remove the setup page
          // before the native cover is released.
          instant:
              !controller.extraWords.presented &&
              ((controller.hasWalletAdditionRoute &&
                      controller.stage == AppStage.welcome &&
                      !controller.showingAdditionIntroduction) ||
                  controller.stage == AppStage.phraseView ||
                  controller.setupFlow.active ||
                  (controller.stage == AppStage.shell &&
                      (_entrySerial != 0 || _showHomeIntroduction)) ||
                  _pageIdentity == 'shared-scan' ||
                  _pageIdentity == 'response-exit' ||
                  (controller.stage == AppStage.requestReview &&
                      (controller.requests.phase == RequestPhase.permission ||
                          isScanPermissionNotice(
                            controller.requests.message?.code,
                          )))),
          animate:
              _ordinaryPage &&
              _entrySerial == 0 &&
              !(controller.stage == AppStage.requestReview &&
                  controller.requests.phase == RequestPhase.responded),
          child: switch (controller.stage) {
            _ when controller.extraWords.presented => ExtraWordScreen(
              controller: controller.extraWords,
            ),
            _ when controller.recoveryClosing => _welcome(resetPending: true),
            _ when controller.setupFlow.publicFrame != null =>
              _setupPublicFrame(controller.setupFlow.publicFrame!),
            _ when controller.recoveryPresentationCovered => _setupGround(),
            _ when controller.preparingWalletEntry =>
              const WalletEntryPublicScreen(
                state: WalletEntryPublicState.waiting,
              ),
            AppStage.loading ||
            AppStage.storageBlocked => StorageScreen(controller: controller),
            AppStage.welcome when controller.showingAdditionIntroduction =>
              HowItWorksScreen(
                another: true,
                onBack: () => unawaited(_goBack()),
                onContinue: controller.busy
                    ? null
                    : controller.continueAdditionIntroduction,
              ),
            AppStage.welcome => _welcome(),
            AppStage.checklist when controller.setupIntroductionPending =>
              HowItWorksScreen(
                another: controller.hasWalletAdditionRoute,
                onBack: () => unawaited(_goBack()),
                onContinue: controller.busy
                    ? null
                    : controller.continueSetupIntroduction,
              ),
            AppStage.checklist || AppStage.protection => _preparation(),
            AppStage.offlineUpdate => OfflineUpdateScreen(
              onDone: controller.closeOfflineUpdate,
            ),
            _ when controller.returningToShell => _mainShell(),
            AppStage.accountReveal when controller.waitingForReceiveAddress =>
              _mainShell(),
            AppStage.accountReveal =>
              controller.showingReceiveAddress
                  ? ReceiveAddressScreen(controller: controller)
                  : AccountScreen(controller: controller),
            AppStage.phraseView => PhraseScreen(
              surfaceKey: _phraseWordSurfaceKey,
              controller: controller,
              accountName: controller.accountDisplayName,
              preparing: _phraseGround(),
              wordClient: widget.wordClient,
              registerWordRetirement: _registerWordRetirement,
            ),
            AppStage.recoveryGuide => RecoveryGuide(controller: controller),
            AppStage.retirement => RetirementScreen(
              controller: controller,
              accountName: controller.accountDisplayName,
            ),
            AppStage.walletRemoved => const WalletRemovedScreen(),
            AppStage.walletFull => WalletFullScreen(
              onDone: () => unawaited(controller.closeWalletFull()),
            ),
            AppStage.shell => _mainShell(),
            AppStage.unifiedScan => UnifiedScanScreen(
              connectionStatus: _scanConnectionStatus,
              controller: controller.unified,
              cameraBuilder: widget.cameraBuilder,
              onExit: _closeUnifiedScan,
              onOpenApplicationSettings: _openUnifiedApplicationSettings,
            ),
            AppStage.requestReview when _closingResponse => ScanCardTransition(
              key: _responseExitKey,
              animateEntry: false,
              backdrop: ExcludeSemantics(
                child: IgnorePointer(
                  child: Scaffold(
                    body: HomeScreen(
                      key: _homeKey,
                      controller: controller,
                      connectionState: widget.connectionState,
                    ),
                  ),
                ),
              ),
              card: (context, _) => ResponseExitSurface(
                plateBounds: _responseExitPlateBounds,
                cleanupDelayed: controller.requests.cleanupDelayed,
              ),
            ),
            AppStage.requestReview
                when _closingScan ||
                    controller.requests.showsUnifiedScanPresentation =>
              UnifiedScanScreen(
                connectionStatus: _scanConnectionStatus,
                controller: controller.unified,
                selectedController: controller.requests,
                cameraBuilder: widget.cameraBuilder,
                onExit: () => _requestRequestExit(_closeRequestReview),
                cancelIdentifier: VaultSemanticIds.requestCancel,
              ),
            AppStage.requestReview => SharedRequestScreen(
              connectionStatus: _scanConnectionStatus,
              controller: controller.requests,
              connectionWarning: controller.hasConnectionWarning
                  ? HomeConnectionWarningStrip(
                      connections: controller.connections!,
                    )
                  : null,
              accountName: controller.accountDisplayName,
              walletName: controller.homeWalletName,
              accountAvatar: AccountAvatarImage(
                avatar: controller.homeAvatar,
                size: 24,
              ),
              isPassphraseWallet: controller.hasPassphraseWallet,
              cameraBuilder: widget.cameraBuilder,
              onExit: () => _requestRequestExit(_closeRequestReview),
              onResponseDone: _completeResponse,
              responsePlateKey: _responsePlateKey,
              onOpenVaultSettings: _openRequestVaultSettings,
              onOpenApplicationSettings: _openRequestApplicationSettings,
            ),
            AppStage.addressCheck when _checkingAddress => UnifiedScanScreen(
              controller: controller.unified,
              addressCheckScope:
                  '${controller.homeWalletName} · ${signerNetworkState.signerNetworkLabel}',
              connectionStatus: _scanConnectionStatus,
              onExit: controller.closeAddressCheck,
            ),
            AppStage.addressCheck => AddressScreen(
              controller: controller.addresses,
              walletName: controller.homeWalletName,
              onExit: controller.closeAddressCheck,
            ),
          },
        ),
      ),
    ),
  );
}

class MainShell extends StatelessWidget {
  const MainShell({
    super.key,
    required this.controller,
    this.connectionState,
    this.firstRun = false,
    this.onDismissIntroduction,
    this.homeKey,
    this.revealSettings = true,
    this.onSettingsEntered,
    this.onSettingsBack,
    this.settingsBackIdentifier = VaultSemanticIds.actionBack,
  });
  final Key? homeKey;
  final bool firstRun;
  final VoidCallback? onDismissIntroduction;
  final bool revealSettings;
  final VoidCallback? onSettingsEntered;
  final VoidCallback? onSettingsBack;
  final String settingsBackIdentifier;

  final AppController controller;
  final ConnectionStateController? connectionState;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: VaultSectionStack(
        index: controller.section.index,
        fadePage: controller.section != AppSection.settings,
        children: [
          Scaffold(
            body: HomeScreen(
              key: homeKey,
              controller: controller,
              connectionState: connectionState,
              firstRun: firstRun,
              onDismissIntroduction: onDismissIntroduction,
            ),
          ),
          SettingsScreen(
            controller: controller,
            connectionState: connectionState,
            revealFirstEntry: revealSettings,
            onFirstEntry: onSettingsEntered,
            onBack: onSettingsBack,
            backIdentifier: settingsBackIdentifier,
          ),
        ],
      ),
    );
  }
}
