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
import '../features/wallet/screens/wallet_entry_public_screen.dart';
import '../features/wallet/screens/extra_word_screen.dart';
import '../features/wallet/state/extra_word_route_controller.dart';
import '../features/address_check/screens/address_screen.dart';
import 'app_controller.dart';
import '../features/connectivity/state/connection_state_controller.dart';
import '../core/design/theme/app_theme.dart';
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
import '../features/signing/state/shared_request_controller.dart';
import '../features/signing/screens/shared_request_screen.dart';
import '../features/scanning/widgets/shared_scan_layout.dart';
import '../features/scanning/screens/unified_scan_screen.dart';
import '../features/recovery/screens/phrase_screen.dart';
import '../features/recovery/screens/word_display_screen.dart';
import '../features/recovery/screens/quiz_display_screen.dart';
import '../core/native/word_display_contract.dart';
import '../features/recovery/screens/recovery_guide.dart';
import '../features/wallet/screens/retirement_screen.dart';
import '../features/wallet/screens/multi_wallet_screen.dart';
import 'storage/vault_problem.dart';
import 'storage/vault_problem_details.dart';
import '../features/setup/screens/welcome_screen.dart';
import '../core/design/theme/design_tokens.dart';
import '../core/design/widgets/vault_components.dart';
import '../core/design/widgets/result_scaffold.dart';
import '../core/design/widgets/result_badge.dart';
import '../core/design/widgets/vault_button.dart' as foundation;
import '../core/design/widgets/vault_sheet.dart' show VaultSheetContents;
import '../core/design/motion/vault_motion.dart';
import '../core/design/widgets/task_components.dart';
import 'navigation/vault_entry_transition.dart';
import '../core/design/accessibility/vault_semantic_ids.dart';
import '../core/design/accessibility/vault_identified_semantics.dart';
import '../core/design/widgets/vault_icon.dart';
import '../core/design/widgets/note.dart';
import '../core/design/widgets/vault_toast.dart';
import 'vault_toast_presenter.dart';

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
      return VaultToastHost(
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
  RemainingRoundExitFence? _remainingRoundExitFence;
  BuildContext? _remainingRoundPromptContext;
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
    final fence = _remainingRoundExitFence;
    if (fence != null &&
        (controller.stage != AppStage.requestReview ||
            !controller.requests.acceptsRemainingRoundExitFence(fence))) {
      final prompt = _remainingRoundPromptContext;
      _remainingRoundExitFence = null;
      _remainingRoundPromptContext = null;
      if (prompt != null) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (prompt.mounted && Navigator.of(prompt).canPop()) {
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
          _entrySerial = _seenSetupSerial;
          _showHomeIntroduction = controller.setupCompletedFirstWallet;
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

  Future<void> _goBack() async {
    if (_backRunning ||
        (controller.setupFlow.active && !controller.setupFlowCanGoBack)) {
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
                  semanticsIdentifier: 'vault.setup.discard.keep',
                  onPressed: () => Navigator.of(promptContext).pop(false),
                ),
                const SizedBox(height: VaultSpacing.xs),
                VaultIdentifiedSemantics(
                  identifier: 'vault.setup.discard.confirm',
                  child: TextButton(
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
    if (controller.requests.responseHasNextRound) {
      await controller.completeRequestResponse();
      return;
    }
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
    final fence = controller.requests.remainingRoundExitFence;
    if (fence == null) {
      await directExit();
      return true;
    }
    if (_remainingRoundExitFence != null) return false;
    _remainingRoundExitFence = fence;
    bool? confirmed;
    try {
      confirmed = await showVaultDetailsSheet<bool>(
        context,
        title: ShellCopy.cancelRemainingRequests,
        closeLabel: ShellCopy.keepSigning,
        child: Builder(
          builder: (promptContext) {
            _remainingRoundPromptContext = promptContext;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  ShellCopy
                      .theSignedResponseAlreadyShownCannotBeCancelledYourWallet,
                ),
                const SizedBox(height: 24),
                VaultButton(
                  label: ShellCopy.keepSigning,
                  semanticsIdentifier: VaultSemanticIds.requestKeepSigning,
                  onPressed: () => Navigator.of(promptContext).pop(false),
                ),
                const SizedBox(height: VaultSpacing.xs),
                VaultIdentifiedSemantics(
                  identifier: VaultSemanticIds.requestCancelRemaining,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: context.plumForeground,
                    ),
                    child: const Text(
                      ShellCopy.cancelRemainingRequestsContinuation,
                    ),
                    onPressed: () => Navigator.of(promptContext).pop(true),
                  ),
                ),
              ],
            );
          },
        ),
      );
    } finally {
      if (identical(_remainingRoundExitFence, fence)) {
        _remainingRoundExitFence = null;
        _remainingRoundPromptContext = null;
      }
    }
    if (confirmed == true &&
        mounted &&
        controller.stage == AppStage.requestReview &&
        controller.requests.acceptsRemainingRoundExitFence(fence)) {
      await _closeRequestReview();
      return true;
    }
    return false;
  }

  Future<void> _lockAfterRequestRefusal() async {
    final exited = await _requestRequestExit(controller.closeRequestReview);
    if (!exited || !mounted || controller.stage != AppStage.shell) return;
    await controller.lockWallet();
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

  Object get _pageIdentity {
    if (controller.extraWords.presented) return 'extra-word';
    if (controller.recoveryClosing) return (AppStage.welcome, false);
    if (controller.waitingForReceiveAddress) return AppStage.shell;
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
      ? controller.setupFlowCanGoBack &&
            controller.setupFlow.publicFrame!.phase !=
                SetupFlowPhase.backupExhausted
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
          onContinue: () => unawaited(flow.continueFlow()),
          onBack: () => unawaited(_goBack()),
        ),
      ),
      SetupFlowPhase.backupIntroduction => (
        VaultSemanticIds.screenSetupBackupIntroduction,
        SetupBackupIntroductionScreen(
          surfaceKey: _setupWordSurfaceKey,
          showBiometricReminder:
              frame.biometricNotice == SetupBiometricNotice.later,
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
                  (controller.stage == AppStage.shell && _entrySerial != 0) ||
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
              connectionOnline:
                  controller
                      .connections
                      ?.observation
                      .homeBlockingCauses
                      .isNotEmpty ??
                  false,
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
              card: (context, _) =>
                  ResponseExitSurface(plateBounds: _responseExitPlateBounds),
            ),
            AppStage.requestReview
                when _closingScan ||
                    controller.requests.showsUnifiedScanPresentation =>
              UnifiedScanScreen(
                connectionOnline:
                    controller
                        .connections
                        ?.observation
                        .homeBlockingCauses
                        .isNotEmpty ??
                    false,
                controller: controller.unified,
                selectedController: controller.requests,
                cameraBuilder: widget.cameraBuilder,
                onExit: () => _requestRequestExit(_closeRequestReview),
                cancelIdentifier:
                    controller.requests.remainingRoundExitFence == null
                    ? VaultSemanticIds.requestCancel
                    : VaultSemanticIds.actionClose,
              ),
            AppStage.requestReview => SharedRequestScreen(
              connectionOnline:
                  controller
                      .connections
                      ?.observation
                      .homeBlockingCauses
                      .isNotEmpty ??
                  false,
              controller: controller.requests,
              connectionWarning:
                  controller
                          .connections
                          ?.observation
                          .homeBlockingCauses
                          .isNotEmpty ==
                      true
                  ? HomeConnectionWarningStrip(
                      connections: controller.connections!,
                    )
                  : null,
              accountName: controller.accountDisplayName,
              walletName: controller.homeWalletName,
              accountAvatar: controller.hasPassphraseWallet
                  ? null
                  : AccountAvatarImage(avatar: controller.homeAvatar, size: 24),
              isPassphraseWallet: controller.hasPassphraseWallet,
              cameraBuilder: widget.cameraBuilder,
              onExit: () => _requestRequestExit(_closeRequestReview),
              onResponseDone: _completeResponse,
              responsePlateKey: _responsePlateKey,
              onOpenVaultSettings: _openRequestVaultSettings,
              onLockWallet: _lockAfterRequestRefusal,
              onOpenApplicationSettings: _openRequestApplicationSettings,
            ),
            AppStage.addressCheck => AddressScreen(
              controller: controller.addresses,
              walletName: controller.hasPassphraseWallet
                  ? AppCopy.passphraseWallet
                  : controller.homeWalletName,
              onExit: controller.closeAddressCheck,
            ),
          },
        ),
      ),
    ),
  );
}

class StorageScreen extends StatelessWidget {
  const StorageScreen({super.key, required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final loading = controller.stage == AppStage.loading;
    final problem = controller.storageProblem;
    if (loading) {
      if (controller.preparingExplicitLock) {
        // AppPrivacyHost owns the one animated, opaque empty PIN surface.
        return Scaffold(
          backgroundColor: Theme.of(context).scaffoldBackgroundColor,
        );
      }
      // Cover native biometric admission and preparation without an input form.
      // The platform launch screen keeps its existing native release rules.
      return const WalletEntryPublicScreen(
        state: WalletEntryPublicState.waiting,
      );
    }
    final recoveryPrimary = problem.requiresRestart || !problem.canInspect;
    final explained =
        problem.isPasscodeCaptureRefusal ||
        problem.isPasscodeInactiveRefusal ||
        problem.isEntryCancelled ||
        problem.kind == VaultProblemKind.networkMismatch ||
        (problem.kind == VaultProblemKind.inconsistent &&
            problem.inspectionCode == VaultInspectionCode.iosMarkerMissing);
    final support = explained ? null : VaultProblemDetails.content(problem);
    return ResultScaffold(
      showBack: false,
      handlesSystemBack: false,
      hero: ResultBadge(
        tone:
            problem.kind == VaultProblemKind.missing ||
                problem.kind == VaultProblemKind.corrupt
            ? ResultTone.danger
            : ResultTone.warn,
      ),
      title: problem.title,
      detail: problem.description,
      actions: [
        if (controller.inventory?.recoveryEligible == true)
          VaultListRow(
            label: ShellCopy.viewRecoveryWords,
            semanticsIdentifier: VaultSemanticIds.phraseEntry,
            showChevron: controller.canViewRecoveryWords,
            onTap: controller.canViewRecoveryWords
                ? controller.openPhraseView
                : null,
          ),
        if (support != null)
          VaultListRow(
            label: ScreenCopy.detailsForSupport,
            semanticsIdentifier: VaultSemanticIds.reviewSupportDetails,
            onTap: () => showVaultDetailsSheet<void>(
              context,
              title: ScreenCopy.detailsForSupport,
              child: support,
            ),
          ),
        foundation.VaultButton(
          key: const ValueKey('storage-primary-action-dock'),
          label: recoveryPrimary
              ? ShellCopy.reviewRecoverySteps
              : ShellCopy.checkAgain,
          identifier: recoveryPrimary
              ? VaultSemanticIds.recoverySteps
              : VaultSemanticIds.settingsRecheck,
          onPressed: recoveryPrimary
              ? controller.canOpenRecoveryGuide
                    ? controller.openRecoveryGuide
                    : null
              : controller.busy
              ? null
              : controller.inspectStorage,
        ),
        if (!recoveryPrimary)
          foundation.VaultButton.plain(
            label: ShellCopy.reviewRecoverySteps,
            identifier: VaultSemanticIds.recoverySteps,
            onPressed: controller.canOpenRecoveryGuide
                ? controller.openRecoveryGuide
                : null,
          ),
      ],
    );
  }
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

class HomeScreen extends StatefulWidget {
  const HomeScreen({
    super.key,
    required this.controller,
    this.connectionState,
    this.firstRun = false,
    this.onDismissIntroduction,
  });
  final bool firstRun;
  final VoidCallback? onDismissIntroduction;
  final AppController controller;
  final ConnectionStateController? connectionState;

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeAttentionRoutes {
  ModalRoute<dynamic>? attention;
  ModalRoute<dynamic>? support;
}

class _HomeScreenState extends State<HomeScreen> {
  AppController get controller => widget.controller;
  ConnectionStateController? get connectionState => widget.connectionState;
  Widget? _homePaint;
  bool _hasDesignHome = false;
  bool? _animateHomeEntrance;
  bool _attentionScheduled = false;
  bool _attentionShowing = false;
  int _attentionGeneration = 0;
  _HomeAttentionRoutes? _attentionRoutes;
  HomeConnectionWarningPresentation? _connectionWarning;

  @override
  void initState() {
    super.initState();
    controller.addListener(_retireAttentionIfOutsideHome);
  }

  @override
  void didUpdateWidget(covariant HomeScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, controller)) {
      oldWidget.controller.removeListener(_retireAttentionIfOutsideHome);
      _retireAttention();
      _connectionWarning?.retire();
      controller.addListener(_retireAttentionIfOutsideHome);
    }
  }

  void _retireAttentionIfOutsideHome() {
    if (controller.pendingHomeAttention != null ||
        controller.stage != AppStage.shell ||
        controller.section != AppSection.home ||
        !controller.hasLockedVault) {
      _connectionWarning?.retire();
    }
    if (_attentionShowing &&
        (controller.stage != AppStage.shell ||
            controller.section != AppSection.home ||
            !controller.hasLockedVault)) {
      _retireAttention();
    }
  }

  void _retireAttention() {
    ++_attentionGeneration;
    final presentation = _attentionRoutes;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // The push can precede the sheet builder. Resolve only this retired
      // presentation's routes after that builder, never a successor's routes.
      for (final route in [presentation?.support, presentation?.attention]) {
        final navigator = route?.navigator;
        if (route != null && route.isActive && navigator?.mounted == true) {
          navigator!.removeRoute(route);
        }
      }
    });
  }

  @override
  void dispose() {
    controller.removeListener(_retireAttentionIfOutsideHome);
    _retireAttention();
    _connectionWarning?.retire();
    super.dispose();
  }

  Future<void> _showConnectionWarning() async {
    final connections = controller.connections;
    if (connections == null ||
        _connectionWarning != null ||
        controller.pendingHomeAttention != null ||
        _attentionShowing ||
        controller.stage != AppStage.shell ||
        controller.section != AppSection.home) {
      return;
    }
    late final HomeConnectionWarningPresentation presentation;
    presentation = HomeConnectionWarningPresentation(
      onCurrentUiChanged: (_) {
        if (mounted && identical(_connectionWarning, presentation)) {
          setState(() {});
        }
      },
    );
    presentation.showCurrentUi(
      homeConnectionWarningNeedsCurrentUi(connections.observation) ||
          connections.settingsFailure != null,
    );
    setState(() => _connectionWarning = presentation);
    try {
      await showHomeConnectionWarning(
        context,
        controller,
        presentation: presentation,
      );
    } finally {
      if (identical(_connectionWarning, presentation)) {
        if (mounted) {
          setState(() => _connectionWarning = null);
        } else {
          _connectionWarning = null;
        }
      }
      if (mounted) _scheduleAttention(controller.pendingHomeAttention);
    }
  }

  Future<void> _showAttentionSupport(
    BuildContext context,
    String code,
    _HomeAttentionRoutes routes,
  ) async {
    try {
      await showVaultSheet<void>(
        context,
        builder: (context, onClose) {
          routes.support = ModalRoute.of(context);
          return VaultSheetContents(
            title: ShellCopy.detailsForSupport,
            onClose: onClose,
            child: ResultSupportContents(
              support: Text(ShellCopy.supportCode(code)),
              onClose: onClose,
            ),
          );
        },
      );
    } finally {
      routes.support = null;
    }
  }

  void _scheduleAttention(HomeAttention? attention) {
    if (attention == null ||
        _attentionScheduled ||
        _attentionShowing ||
        controller.busy ||
        controller.stage != AppStage.shell ||
        controller.section != AppSection.home ||
        ModalRoute.of(context)?.isCurrent == false) {
      return;
    }
    _attentionScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _attentionScheduled = false;
      if (!mounted ||
          controller.busy ||
          controller.stage != AppStage.shell ||
          controller.section != AppSection.home ||
          ModalRoute.of(context)?.isCurrent == false ||
          !identical(
            controller.pendingHomeAttention?.occurrence,
            attention.occurrence,
          )) {
        return;
      }
      unawaited(_showAttention(attention));
    });
  }

  Future<void> _showAttention(HomeAttention attention) async {
    final epoch = controller.walletPresentationEpoch;
    final generation = _attentionGeneration;
    final routes = _HomeAttentionRoutes();
    _attentionRoutes = routes;
    setState(() => _attentionShowing = true);
    var exposure = false;
    RefusalAction? nextAction;
    final scanPurpose = controller.unified.purpose;
    final message = attention.appMessage != null
        ? AppCopy.message(attention.appMessage!)
        : controllerMessageText(attention.controllerMessage!);
    final requests = controller.requests;
    final beforeApproval =
        requests.approvalAttempt == 0 &&
        (requests.visibleRoundIndex ?? 0) == 0 &&
        !requests.hasUnconfirmedResponse &&
        !requests.signedResponseExpired;
    final refusal =
        beforeApproval && attention.kind == HomeAttentionKind.scanFailure
        ? requestRefusalPresentation(
            attention.controllerMessage,
            walletName: controller.homeWalletName,
            walletNetwork: kSignerNetwork,
            ios: Theme.of(context).platform == TargetPlatform.iOS,
          )
        : null;
    try {
      if (refusal != null) {
        final navigator = Navigator.of(context);
        late final PageRouteBuilder<void> route;
        void close() {
          if (route.isCurrent) navigator.pop();
        }

        void act() {
          if (nextAction != null || !route.isCurrent) return;
          nextAction = refusal.action;
          close();
        }

        route = PageRouteBuilder<void>(
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (pageContext, _, _) => RequestRefusalPage(
            presentation: refusal,
            detail: refusal.detail ?? message,
            close: close,
            closeIdentifier: VaultSemanticIds.actionClose,
            homeIdentifier: VaultSemanticIds.actionCloseRequest,
            onOpenSupport: switch (attention.supportCode) {
              final code? => () {
                if (route.isCurrent) {
                  unawaited(_showAttentionSupport(pageContext, code, routes));
                }
              },
              null => null,
            },
            onPrimary: switch (refusal.action) {
              RefusalAction.update || null => null,
              _ => act,
            },
            onUpdate: () {
              if (!route.isCurrent) return;
              late final PageRouteBuilder<void> guide;
              guide = PageRouteBuilder<void>(
                transitionDuration: Duration.zero,
                reverseTransitionDuration: Duration.zero,
                pageBuilder: (_, _, _) => OfflineUpdateScreen(
                  handlesSystemBack: true,
                  onDone: () {
                    if (guide.isCurrent) navigator.pop();
                  },
                ),
              );
              routes.support = guide;
              unawaited(navigator.push(guide));
            },
          ),
        );
        routes.attention = route;
        await navigator.push(route);
      } else {
        await showVaultSheet<void>(
          context,
          builder: (sheetContext, onClose) {
            routes.attention = ModalRoute.of(sheetContext);
            return VaultSheetContents(
              title: ShellCopy.notice,
              onClose: onClose,
              child: DefaultTextStyle.merge(
                style: const TextStyle(fontSize: 16, height: 25 / 16),
                child: Column(
                  key: const ValueKey('home-attention-sheet'),
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(liveRegion: true, child: Note(message)),
                    if (attention.supportCode case final code?
                        when attention.controllerMessage?.code !=
                            ControllerMessageCode
                                .unifiedScanSigningRequest) ...[
                      const SizedBox(height: 16),
                      _HomeGuidanceAction(
                        label: ShellCopy.detailsForSupport,
                        identifier: VaultSemanticIds.reviewSupportDetails,
                        onTap: () =>
                            _showAttentionSupport(sheetContext, code, routes),
                      ),
                    ],
                    if (attention.appMessage ==
                        AppMessage.phraseScreenshotExposure) ...[
                      const SizedBox(height: 16),
                      _HomeGuidanceAction(
                        label: ScreenCopy.recoveryWordsMayBeExposed,
                        identifier: VaultSemanticIds.recoveryExposure,
                        onTap: () {
                          if (exposure) return;
                          exposure = true;
                          onClose?.call();
                        },
                      ),
                    ],
                  ],
                ),
              ),
            );
          },
        );
      }
      // A route retired by lock/background or wallet replacement is not an ACK.
      if (!mounted ||
          generation != _attentionGeneration ||
          controller.busy ||
          controller.walletPresentationEpoch != epoch ||
          controller.stage != AppStage.shell ||
          controller.section != AppSection.home) {
        return;
      }
      if (exposure) {
        controller.openRecoveryGuide(topic: RecoveryTopic.phraseExposure);
        if (controller.stage != AppStage.recoveryGuide ||
            controller.recoveryTopic != RecoveryTopic.phraseExposure) {
          return;
        }
      }
      final sameAttention = identical(
        controller.pendingHomeAttention?.occurrence,
        attention.occurrence,
      );
      controller.acknowledgeHomeAttention(attention);
      if (!sameAttention) return;
      switch (nextAction) {
        case RefusalAction.scanAgain:
          unawaited(controller.openUnifiedScan(purpose: scanPurpose));
        case RefusalAction.lock:
          unawaited(controller.lockWallet());
        case RefusalAction.settings:
          unawaited(controller.openSettings());
        case RefusalAction.update || null:
          break;
      }
    } finally {
      if (identical(_attentionRoutes, routes)) _attentionRoutes = null;
      if (mounted) setState(() => _attentionShowing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final home = ListenableBuilder(
      listenable: Listenable.merge([
        controller,
        connectionState,
        if (connectionState != controller.connections) controller.connections,
      ]),
      builder: (context, _) {
        // Reparent the same ordinary Home under the noninteractive scan layer.
        // A transient scan owner must not dim it, add a busy notice or move its
        // scroll position. Nothing here retains a private route or camera.
        final scannerOwnsForeground =
            controller.stage == AppStage.unifiedScan ||
            controller.stage == AppStage.requestReview;
        if (_homePaint != null && scannerOwnsForeground) {
          return HomeVisibility(active: false, child: _homePaint!);
        }
        if (!controller.hasLockedVault) {
          return SafeArea(
            child: VaultPage(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    ShellCopy.noWalletOnThisPhone,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  const SizedBox(height: 12),
                  const Text(
                    ShellCopy.createAWalletOrRestoreYourRecoveryWordsToStart,
                  ),
                  const SizedBox(height: 16),
                  VaultButton(
                    label: ShellCopy.setUpAWallet,
                    onPressed: controller.busy ? null : controller.goBack,
                  ),
                ],
              ),
            ),
          );
        }
        final attention = controller.pendingHomeAttention;
        _scheduleAttention(attention);
        final connectionBlocked = controller.homeConnectionBlocked;
        final controlsAvailable =
            attention == null &&
            !_attentionShowing &&
            !controller.busy &&
            !controller.homeAccessUnavailable &&
            controller.hasViewingContext;
        final enabled = !connectionBlocked && controlsAvailable;
        final observation = controller.connections?.observation;
        final showsWarning =
            (observation?.homeBlockingCauses.isNotEmpty ?? false) &&
            !controller.homeAccessUnavailable;
        final passphrase = controller.homeShowsPassphraseBadge;
        final animateEntrance = _animateHomeEntrance ??= !scannerOwnsForeground;
        final scrollKey = PageStorageKey((
          'home-scroll',
          controller.walletPresentationEpoch,
        ));
        final name = controller.homeAccessUnavailable
            ? AppCopy.walletUnavailable
            : controller.hiddenBaseProfile?.name ?? controller.homeWalletName;
        final avatar = passphrase || controller.homeAvatarReady
            ? AccountAvatarImage(
                avatar: passphrase
                    ? controller.hiddenBaseProfile?.avatar
                    : controller.homeAvatar,
                size: 40,
              )
            : const SizedBox.shrink();
        final VoidCallback? onSettings =
            controller.busy || _attentionShowing || attention != null
            ? null
            : () => unawaited(controller.openSettings());
        final VoidCallback? warning = showsWarning
            ? () => unawaited(_showConnectionWarning())
            : null;
        final VoidCallback? onConnect = controlsAvailable
            ? connectionBlocked
                  ? warning
                  : controller.openAccountReveal
            : null;
        final VoidCallback? onAddress = controlsAvailable
            ? connectionBlocked
                  ? warning
                  : controller.openReceiveAddress
            : null;
        final currentUi = controller.homeAccessUnavailable;
        if (!currentUi) _hasDesignHome = true;
        _homePaint = Stack(
          fit: StackFit.expand,
          children: [
            if (_hasDesignHome)
              Offstage(
                offstage: currentUi,
                child: ExcludeFocus(
                  excluding: currentUi,
                  child: TickerMode(
                    enabled: !currentUi,
                    child: HomeContent(
                      firstRun: widget.firstRun,
                      onArrivalComplete: widget.onDismissIntroduction,
                      isHidden: passphrase,
                      animateEntrance: animateEntrance,
                      scrollStorageKey: scrollKey,
                      name: name,
                      avatar: avatar,
                      onSettings: onSettings,
                      onConnect: onConnect,
                      onAddress: onAddress,
                      onScan: enabled ? controller.openUnifiedScan : null,
                      warning: warning,
                      admittedWithRisk: showsWarning && !connectionBlocked,
                      scanBusy: controller.busy && !scannerOwnsForeground,
                    ),
                  ),
                ),
              ),
            if (currentUi)
              HomeStatusContent(
                name: name,
                avatar: avatar,
                onSettings: onSettings,
                onScan: enabled ? controller.openUnifiedScan : null,
                onConnect: onConnect,
                onAddress: onAddress,
                animateEntrance: animateEntrance,
                scanBusy: controller.busy && !scannerOwnsForeground,
                scrollStorageKey: PageStorageKey((
                  'home-status-scroll',
                  controller.walletPresentationEpoch,
                )),
                isHidden: passphrase,
                warning: warning,
                admittedWithRisk: showsWarning && !connectionBlocked,
                unavailable: controller.homeAccessUnavailable
                    ? HomeAccessPanel(
                        title: ShellCopy.checkThisWallet,
                        message: [
                          ShellCopy.checkThisWalletBeforeContinuing,
                          ?ShellCopy.homeNotice(
                            null,
                            controller.recoveryMessage,
                          ),
                        ].join('\n'),
                        action: _CheckWalletButton(controller: controller),
                      )
                    : null,
              ),
          ],
        );
        return HomeVisibility(
          active:
              controller.stage == AppStage.shell &&
              controller.section == AppSection.home &&
              attention == null &&
              !_attentionShowing &&
              !controller.busy &&
              !controller.homeAccessUnavailable,
          child: _homePaint!,
        );
      },
    );
    return Semantics(
      identifier: VaultSemanticIds.screenHome,
      container: true,
      child: home,
    );
  }
}

class _HomeGuidanceAction extends StatelessWidget {
  const _HomeGuidanceAction({
    required this.label,
    required this.identifier,
    required this.onTap,
  });
  final String label, identifier;
  final VoidCallback onTap;
  @override
  Widget build(BuildContext context) => Semantics(
    identifier: identifier,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Row(
            children: [
              Expanded(child: Text(label)),
              const VaultIcon(
                VaultGlyph.chevronRight,
                size: 16,
                color: AppColors.lightControlOutline,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

class _CheckWalletButton extends StatefulWidget {
  const _CheckWalletButton({required this.controller});
  final AppController controller;
  @override
  State<_CheckWalletButton> createState() => _CheckWalletButtonState();
}

class _CheckWalletButtonState extends State<_CheckWalletButton> {
  bool _checking = false;

  Future<void> _check() async {
    if (_checking || widget.controller.busy) return;
    setState(() => _checking = true);
    try {
      await widget.controller.refreshInventory();
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final loading = _checking || widget.controller.inventoryBusy;
    return VaultButton(
      label: ShellCopy.checkWallet,
      semanticsIdentifier: VaultSemanticIds.settingsRecheck,
      loading: loading,
      onPressed: loading || widget.controller.busy ? null : _check,
    );
  }
}
