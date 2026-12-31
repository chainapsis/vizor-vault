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

import 'package:flutter/foundation.dart' show defaultTargetPlatform;

import '../features/home/native/home_presentation_client.dart';
import '../features/scanning/state/unified_scan_controller.dart'
    show UnifiedScanPhase;
import '../core/native/privacy_event_client.dart'
    show PlatformPrivacyEventClient;

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';

import '../core/design/widgets/vault_text_link.dart';
import '../core/design/widgets/vault_window_layout.dart';

import '../features/setup/screens/how_it_works_screen.dart';
import '../features/setup/screens/setup_lock_screen.dart';
import '../features/setup/screens/setup_backup_screens.dart';
import '../features/setup/screens/recovery_input_screen.dart';

import 'package:flutter/services.dart'
    show SystemUiOverlayStyle, PlatformException, MissingPluginException;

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
import '../features/wallet/screens/passphrase_account_screen.dart';
import '../features/wallet/widgets/vault_keyboard_presence.dart';
import '../features/wallet/state/passphrase_account_route_controller.dart';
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
import '../core/design/motion/reveal.dart';
import '../core/design/widgets/task_components.dart';
import 'navigation/vault_entry_transition.dart';
import '../core/design/accessibility/vault_semantic_ids.dart';
import '../core/design/accessibility/vault_identified_semantics.dart';
import '../core/design/widgets/vault_icon.dart';
import '../core/design/widgets/vault_toast.dart';
import 'vault_toast_presenter.dart';
import '../core/design/theme/tokens.dart';

part 'setup_shell.dart';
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
      final destination = switch (controller.stage) {
        AppStage.welcome
            when !controller.hasWalletAdditionRoute &&
                controller.recoveryMessage == null &&
                controller.retirementMessage == null =>
          AppStage.welcome,
        AppStage.shell
            when !controller.launchRequiredUnlock &&
                controller.section == AppSection.home &&
                controller.hasViewingContext =>
          AppStage.shell,
        _ => null,
      };
      return _LaunchHandoff(
        key: ObjectKey(controller),
        waiting:
            controller.stage == AppStage.loading ||
            controller.preparingWalletEntry,
        destination: destination,
        builder: (fromLaunch) => VaultIdentityScope(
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
                  fromLaunch: fromLaunch,
                  controller: controller,
                  cameraBuilder: cameraBuilder,
                  connectionState: connectionState,
                  wordClient: wordClient,
                  applicationSettingsService: applicationSettingsService,
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}

// Keep the one-shot handoff above the wallet epoch, which can change when
// the first inventory read opens a vault. Only public artwork fades away.
class _LaunchHandoff extends StatefulWidget {
  const _LaunchHandoff({
    super.key,
    required this.waiting,
    required this.destination,
    required this.builder,
  });

  final bool waiting;
  final AppStage? destination;
  final Widget Function(bool fromLaunch) builder;

  @override
  State<_LaunchHandoff> createState() => _LaunchHandoffState();
}

class _LaunchHandoffState extends State<_LaunchHandoff>
    with SingleTickerProviderStateMixin {
  late final _fade = AnimationController(
    vsync: this,
    duration: VaultMotion.page,
  )..addListener(_finishFade);
  void _finishFade() {
    if (_fade.value == 1 && !_finished) setState(() => _finished = true);
  }

  late final _opacity = ReverseAnimation(
    _fade.drive(CurveTween(curve: Curves.easeInOut)),
  );

  @override
  void dispose() {
    _fade.dispose();
    super.dispose();
  }

  late bool _pending;
  bool _finished = false;

  @override
  void initState() {
    super.initState();
    _pending =
        widget.waiting && defaultTargetPlatform == TargetPlatform.android;
  }

  AppStage? _destination;

  @override
  void didUpdateWidget(_LaunchHandoff oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (_pending && !widget.waiting) {
      _pending = false;
      _destination = widget.destination;
      _fade.forward();
    } else if (widget.waiting || widget.destination != _destination) {
      _destination = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    final entering = _destination != null;
    final reduced = VaultMotion.reduced(context);
    return Stack(
      fit: StackFit.expand,
      children: [
        widget.builder(entering),
        if (entering && !_finished && !reduced)
          IgnorePointer(
            child: FadeTransition(
              opacity: _opacity,
              child: Builder(builder: WalletEntryPublicScreen.waitingArtwork),
            ),
          ),
      ],
    );
  }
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
    child: VaultBackGate(
      blocked:
          VaultBackGate.blockedOf(context) ||
          ModalRoute.isCurrentOf(context) == false,
      child: Navigator(
        key: _navigator,
        observers: [?VaultToastHost.observerOf(context)],
        onGenerateRoute: (_) => PageRouteBuilder<void>(
          allowSnapshotting: false,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          transitionsBuilder: VaultBackPageRoute.transition,
          pageBuilder: (_, _, _) => widget.child,
        ),
      ),
    ),
  );
}

class _ProductShellPage extends StatefulWidget {
  const _ProductShellPage({
    required this.controller,
    required this.fromLaunch,
    this.cameraBuilder,
    this.connectionState,
    this.wordClient,
    this.applicationSettingsService = const PlatformApplicationSettingsClient(),
  });

  final bool fromLaunch;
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
  final _receiveKey = GlobalKey();
  // This key is still disposed by the wallet-owned route boundary.
  final _publicShellKey = GlobalKey();
  // Reparent only the public frame; display owners remain purpose scoped.
  final _setupWordSurfaceKey = GlobalKey();
  final _scanCardKey = GlobalKey<ScanCardTransitionState>();
  bool _closingScan = false;
  final _responseExitKey = GlobalKey<ScanCardTransitionState>();
  final _responsePlateKey = GlobalKey();
  Rect? _responseExitPlateBounds;
  bool _closingResponse = false;
  bool _backRunning = false;
  bool _backLanding = false;
  BuildContext? _setupExitPromptContext;
  SetupFlowSnapshot? _setupExitFrame;
  bool Function()? _restoreHasProgress;
  VoidCallback? _retireWords;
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

  // Only committed Android Back events enter this path. Re-read the phase
  // here because the camera can hand off a request during the gesture.
  Future<void> _systemBack() async {
    // This shell vetoes route pops. Consume local history (the enlarged
    // QR) before dispatching to the task, including a signed response.
    if (ModalRoute.of(context)?.willHandlePopInternally ?? false) {
      Navigator.of(context).pop();
      return;
    }
    if (defaultTargetPlatform == TargetPlatform.android &&
        (controller.stage == AppStage.unifiedScan ||
            controller.stage == AppStage.requestReview)) {
      if (!controller.isActive ||
          _closingScan ||
          _closingResponse ||
          PlatformPrivacyEventClient.instance.hasCameraPermissionTicket ||
          View.of(context).viewInsets.bottom > 0) {
        return;
      }
      if (controller.stage == AppStage.unifiedScan &&
          controller.unified.phase == UnifiedScanPhase.scanning &&
          !controller.unified.covered &&
          controller.unified.scanHandle != null) {
        await _closeUnifiedScan();
        return;
      }
      if (controller.stage == AppStage.requestReview &&
          controller.requests.phase == RequestPhase.scanning &&
          !controller.requests.covered &&
          controller.requests.scanHandle != null) {
        await _requestRequestExit(_closeRequestReview);
        return;
      }
    }
    await _goBack();
  }

  Future<void> _goBack() async {
    if (_blocksTaskBack ||
        _backRunning ||
        (controller.setupFlow.active && !_setupBackAvailable)) {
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
      // A button, reduced motion or a native cancellation can return without
      // an interactive preview. Settle the destination on its first frame too.
      _backLanding = true;
      await _performBack(resetSetup: confirmsSetup);
    } finally {
      _backRunning = false;
      if (_backLanding) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && !_backRunning) setState(() => _backLanding = false);
        });
        WidgetsBinding.instance.scheduleFrame();
      }
    }
  }

  Future<void> _performBack({bool resetSetup = false}) async {
    if (controller.passphraseAccounts.presented) {
      if (controller.passphraseAccounts.phase ==
          PassphraseAccountPhase.checking) {
        return;
      }
      await controller.passphraseAccounts.cancel();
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
    if (const {
          AppStage.shell,
          AppStage.welcome,
          AppStage.storageBlocked,
        }.contains(controller.stage) &&
        controller.section != AppSection.home) {
      if (controller.busy || controller.accountNames.busy) return;
      // Focus above this route belongs to whatever covered it.
      if (ModalRoute.isCurrentOf(context) != false) {
        FocusManager.instance.primaryFocus?.unfocus();
      }
      controller.selectSection(AppSection.home);
      return;
    }
    if (controller.stage == AppStage.requestReview) {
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
    if (controller.passphraseAccounts.presented) return 'passphrase-account';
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
          (controller.showingReceiveAddress ||
              controller.accountDisplay == null)) ||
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

  // The shell dispatches system back itself and owns a custom iOS edge
  // gesture. Both must respect the active task even when its PopScope vetoes
  // the route pop. Pushed detail routes handle back on their own navigator.
  bool get _blocksTaskBack => switch (controller.stage) {
    AppStage.unifiedScan => true,
    AppStage.addressCheck => _checkingAddress,
    AppStage.requestReview =>
      controller.requests.phase != RequestPhase.idle &&
          controller.requests.phase != RequestPhase.blocked,
    _ => false,
  };

  bool get _allowsPageBack => controller.passphraseAccounts.presented
      ? controller.passphraseAccounts.inputEnabled
      : controller.setupFlow.active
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
          AppStage.accountReveal => true,
          AppStage.addressCheck ||
          AppStage.unifiedScan ||
          AppStage.requestReview => !_blocksTaskBack,
          _ => false,
        };

  bool get _additionReturnsToSettings =>
      controller.hasWalletAdditionRoute &&
      controller.walletEntryState == WalletEntryState.opened &&
      controller.hasViewingContext &&
      !controller.preparingAdditionFromWelcome &&
      !controller.busy;

  // Native setup and a return to wallet unlock require an explicit Back.
  // Keep the toolbar and system actions independent of iOS gesture admission.
  bool get _allowsEdgeBack =>
      !controller.setupFlow.active &&
      !controller.recoveryClosing &&
      !controller.recoveryPresentationCovered &&
      (controller.stage != AppStage.welcome || _additionReturnsToSettings);

  // Do not reconstruct a credential, scanner, recovery phrase or prior review.
  // A discard prompt is not a page pop. The existing exit flow owns it.
  WidgetBuilder? get _backdrop {
    if (!_allowsPageBack ||
        !controller.isActive ||
        controller.recoveryClosing ||
        controller.recoveryPresentationCovered ||
        controller.preparingWalletEntry ||
        controller.returningToShell ||
        controller.waitingForReceiveAddress) {
      return null;
    }
    // Setup Back cancels a native owner. Its destination depends on the
    // receipt, addition state and discard decision, not a fixed prior page.
    if (controller.setupFlow.active) return null;
    if (controller.passphraseAccounts.presented) return _settingsPreview;
    switch (controller.stage) {
      case AppStage.checklist:
        if (controller.setupIntroductionPending ||
            controller.hasWalletAdditionRoute) {
          return _welcomePreview;
        }
        return (_) => HowItWorksScreen(onBack: () {}, onContinue: () {});
      case AppStage.protection:
        return _preparePreview;
      case AppStage.welcome:
      case AppStage.walletFull:
        // Before transfer, both addition pages skip directly to Settings.
        // Once transfer starts, only native cancellation or re-entry can
        // establish a destination. Never preview the old wallet then.
        return _additionReturnsToSettings ? _settingsPreview : null;
      case AppStage.retirement:
      case AppStage.recoveryGuide:
        switch (controller.supportReturnStage) {
          case AppStage.storageBlocked:
            return (_) => StorageScreen(controller: controller);
          case AppStage.welcome:
          case AppStage.protection:
            // These routes opened the guide from an exposure notice.
            // A fresh welcome or readiness check would omit its state.
            return null;
          case AppStage.recoveryGuide:
            return (_) => RecoveryGuide(controller: controller);
          case AppStage.retirement:
            return (_) => RetirementScreen(
              controller: controller,
              accountName: controller.accountDisplayName,
            );
          default:
            break;
        }
      case AppStage.offlineUpdate:
      case AppStage.accountReveal:
      case AppStage.addressCheck:
      case AppStage.requestReview:
        break;
      default:
        return null;
    }
    if (!controller.hasViewingContext) return null;
    return controller.section == AppSection.settings
        ? _settingsPreview
        : (_) => Scaffold(
            body: HomeScreen(
              controller: controller,
              connectionState: widget.connectionState,
              preview: true,
            ),
          );
  }

  Widget _welcomePreview(BuildContext context) => WelcomeScreen(
    fromLaunch: true,
    onCreate: () {},
    onRestore: () {},
    onBack: controller.hasWalletAdditionRoute ? () {} : null,
  );

  Widget _preparePreview(BuildContext context) => SetupPreparationScreen(
    controller: controller,
    connections: widget.connectionState ?? controller.connections,
    preview: true,
  );

  Widget _settingsPreview(BuildContext context) => SettingsScreen(
    controller: controller,
    connectionState: widget.connectionState,
    preview: true,
  );

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final fromReceive =
        controller.stage == AppStage.unifiedScan &&
        controller.leavingReceiveAddressForScan;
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
        // Only the concealed layout survives the hidden-frame acknowledgement.
        // Fade the scanner over it, then use Home for the eventual scan exit.
        entryBackdrop: fromReceive
            ? ReceiveAddressScreen(key: _receiveKey, controller: controller)
            : null,
        // A fullscreen permission prompt may already have replaced My address.
        // In that case the scanner is on screen and needs no second entrance.
        animateEntry: !fromReceive || _receiveKey.currentContext != null,
        builder: (context) => HomeScreen(
          key: _homeKey,
          controller: controller,
          connectionState: widget.connectionState,
        ),
        child: VaultRevealScope(
          enabled: !_backLanding && VaultRevealScope.enabledOf(context),
          child: _buildShell(context),
        ),
      ),
    );
  }

  Widget _mainShell() => VaultEntryTransition(
    key: _publicShellKey,
    completionSerial: _entrySerial,
    child: MainShell(
      homeKey: _homeKey,
      controller: controller,
      connectionState: widget.connectionState,
      firstRun: _showHomeIntroduction,
      onDismissIntroduction: () {
        controller.acknowledgeHomeIntroduction();
        setState(() => _showHomeIntroduction = false);
      },
    ),
  );

  String? get _scanConnectionStatus {
    if (!controller.hasConnectionWarning) return null;
    return controller.ignoredOfflineRisk
        ? ScreenCopy.onlineIgnored
        : ScreenCopy.connectedToNetwork;
  }

  // An interrupted slide can finish underneath a sheet. Retire only the
  // original page, without popping the sheet or backing out of its successor.
  Future<void> Function()? get _interruptedBack {
    final accounts = controller.passphraseAccounts;
    if (accounts.inputEnabled) {
      final revision = accounts.revision;
      return () async {
        if (accounts.inputEnabled && accounts.revision == revision) {
          await accounts.cancel();
        }
      };
    }
    // Setup and a checking passphrase account never slide away.
    if (accounts.presented || controller.setupFlow.active) return null;
    if (controller.stage == AppStage.accountReveal) {
      final display = controller.accountDisplay;
      return () async {
        if (mounted &&
            controller.stage == AppStage.accountReveal &&
            identical(controller.accountDisplay, display)) {
          await controller.closeAccountReveal();
        }
      };
    }
    // Every other page leaves through its ordinary Back, which keeps the
    // task, busy and removal fences. The stage alone cannot tell a reopened
    // route, another section or a step inside the stage from this page.
    final onRoute = controller.captureRoute();
    final section = controller.section;
    final identity = _pageIdentity;
    return () async {
      if (mounted &&
          onRoute() &&
          section == controller.section &&
          identity == _pageIdentity) {
        await _goBack();
      }
    };
  }

  Widget _buildShell(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => VaultIosEdgeBack(
      enabled: _allowsPageBack && controller.isActive,
      allowEdgeBack: _allowsEdgeBack,
      identity: (_pageIdentity, controller.section),
      sectionBack:
          controller.stage == AppStage.shell &&
          !controller.passphraseAccounts.presented &&
          controller.section == AppSection.settings,
      backdrop: _backdrop,
      canPop:
          controller.stage == AppStage.welcome &&
          !controller.hasWalletAdditionRoute,
      onSlideStart: (_) {
        final keyboard = VaultKeyboardScope.maybeOf(context);
        if (keyboard?.closing == true) keyboard!.settle();
      },
      holdLanding: controller.passphraseAccounts.cancelling,
      onSystemBack: _systemBack,
      onInterruptedBack: _interruptedBack,
      onBack: _goBack,
      child: VaultPageTransition(
        key: ValueKey((controller.walletPresentationEpoch, _entrySerial)),
        identity: _pageIdentity,
        fadePage:
            !widget.fromLaunch &&
            !(controller.stage == AppStage.accountReveal &&
                !controller.showingReceiveAddress &&
                controller.accountDisplay == null) &&
            controller.stage != AppStage.checklist &&
            controller.stage != AppStage.protection &&
            !controller.showingAdditionIntroduction &&
            !(!controller.passphraseAccounts.presented &&
                controller.section == AppSection.settings &&
                (controller.stage == AppStage.shell ||
                    controller.returningToShell ||
                    controller.stage == AppStage.offlineUpdate)),
        // Home follows the opened-store proof. Remove the setup page
        // before the native cover is released.
        instant:
            !controller.passphraseAccounts.presented &&
            ((controller.hasWalletAdditionRoute &&
                    controller.stage == AppStage.welcome &&
                    !controller.showingAdditionIntroduction) ||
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
          _ when controller.passphraseAccounts.presented =>
            PassphraseAccountScreen(controller: controller.passphraseAccounts),
          _ when controller.recoveryClosing => _welcome(resetPending: true),
          _ when controller.setupFlow.publicFrame != null => _setupPublicFrame(
            controller.setupFlow.publicFrame!,
          ),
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
                ? ReceiveAddressScreen(key: _receiveKey, controller: controller)
                : AccountScreen(controller: controller),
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
            onRetry: controller.retryRequestScan,
            onResponseDone: _completeResponse,
            responsePlateKey: _responsePlateKey,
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
    this.onSettingsBack,
    this.settingsBackIdentifier = VaultSemanticIds.actionBack,
  });
  final Key? homeKey;
  final bool firstRun;
  final VoidCallback? onDismissIntroduction;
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
            onBack: onSettingsBack,
            backIdentifier: settingsBackIdentifier,
          ),
        ],
      ),
    );
  }
}
