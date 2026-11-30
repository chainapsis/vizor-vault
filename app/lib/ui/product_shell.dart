import '../data/connection_state_service.dart';
import 'home_attention.dart';
import 'home_connection_warning.dart';
import 'copy/screen_copy.dart';
import 'copy/shell_copy.dart';
import 'copy/app_copy.dart';
import 'copy/app_messages.dart';
import 'copy/controller_copy.dart';
import 'copy/model_copy.dart';

import 'dart:async';

import 'package:flutter/rendering.dart' show RenderAbstractViewport;
import 'package:material_ui/material_ui.dart';

import 'how_it_works_screen.dart';
import 'readiness_check_screen.dart';
import 'readiness_result_screen.dart';
import 'foundation/widgets/step_progress.dart';
import 'setup_components.dart';
export 'prepare_screen.dart' show PreparationScreen;

import 'package:flutter/services.dart' show SystemUiOverlayStyle;

import '../data/account_avatar.dart';
import '../data/capability.dart';
import '../data/app_version_service.dart';
import '../data/native_service.dart';
import '../data/recovery_service.dart';
import '../data/screen_lock_advice_service.dart';
import '../data/signer_network.dart';
import 'account_screen.dart';
import 'offline_update_screen.dart';
import 'receive_address_screen.dart';
import 'account_name_editor.dart';
import 'account_avatar_picker.dart';
import 'action_dock.dart';
import 'address_screen.dart';
import 'app_controller.dart';
import 'app_appearance_controller.dart';
import 'app_appearance_sheet.dart';
import 'connection_state_controller.dart';
import 'connection_path_notice.dart';
import 'app_theme.dart';
import 'home_presentation.dart';
import 'fidelity_home.dart';
import 'fidelity_setup.dart';
import 'fidelity_settings.dart';
export 'fidelity_settings.dart' show SettingsScreen;
import 'foundation/theme/theme.dart';
import 'foundation/theme/tokens.dart' show VaultRadius, VaultShadows;
import 'qr_camera.dart';
import 'request_phase.dart';
import 'request_refusal_presentation.dart';
import 'scan_presentation_commit.dart';
import 'scan_card_transition.dart';
import 'shared_request_controller.dart';
import 'shared_request_screen.dart';
import 'shared_scan_layout.dart';
import 'unified_scan_screen.dart';
import 'phrase_screen.dart';
import 'passphrase_wallet_badge.dart';
import 'recovery_guide.dart';
import 'retirement_screen.dart';
import 'multi_wallet_screen.dart';
import 'scroll_affordance.dart';
import 'vault_problem.dart';
import 'vault_problem_details.dart';
import 'welcome_screen.dart';
import 'design_tokens.dart';
import 'vault_components.dart';
import 'vault_sheet.dart'
    show VaultCardPressScope, VaultRowPress, VaultSheetContents;
import 'vault_motion.dart';
import 'task_components.dart';
import 'settings_toggle.dart';
import 'vault_entry_transition.dart';
import 'vault_semantic_ids.dart';
import 'vault_identified_semantics.dart';
import 'vault_icon.dart';

/// All wallet-owned routes live below this boundary. Replacing its Navigator
/// disposes sheets, dialogs and pushed pages in the first locked frame, without
/// asking a saving PopScope to authorize departure or retaining an exit animation.
class ProductShell extends StatelessWidget {
  const ProductShell({
    super.key,
    required this.controller,
    this.cameraBuilder,
    this.connectionState,
    this.applicationSettingsService =
        const PlatformApplicationSettingsService(),
  });
  final AppController controller;
  final CameraBuilder? cameraBuilder;
  final ConnectionStateController? connectionState;
  final ApplicationSettingsService applicationSettingsService;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) {
      final epoch = controller.walletPresentationEpoch;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        controller.acknowledgeRetiredWalletFrame(epoch);
      });
      return _WalletRouteBoundary(
        key: ValueKey(controller.walletPresentationEpoch),
        allowApplicationBack:
            controller.stage == AppStage.welcome &&
            !controller.hasWalletAdditionRoute,
        child: _ProductShellPage(
          controller: controller,
          cameraBuilder: cameraBuilder,
          connectionState: connectionState,
          applicationSettingsService: applicationSettingsService,
        ),
      );
    },
  );
}

class _WalletRouteBoundary extends StatefulWidget {
  const _WalletRouteBoundary({
    super.key,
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
      onGenerateRoute: (_) => PageRouteBuilder<void>(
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
    this.applicationSettingsService =
        const PlatformApplicationSettingsService(),
  });

  final AppController controller;
  final CameraBuilder? cameraBuilder;
  final ConnectionStateController? connectionState;
  final ApplicationSettingsService applicationSettingsService;

  @override
  State<_ProductShellPage> createState() => _ProductShellPageState();
}

class _ProductShellPageState extends State<_ProductShellPage> {
  final _homeKey = GlobalKey();
  final _scanCardKey = GlobalKey<ScanCardTransitionState>();
  bool _closingScan = false;
  final _responseExitKey = GlobalKey<ScanCardTransitionState>();
  final _responsePlateKey = GlobalKey();
  Rect? _responseExitPlateBounds;
  bool _closingResponse = false;
  bool _backRunning = false;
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
    if (_backRunning) return;
    _backRunning = true;
    try {
      await _performBack();
    } finally {
      _backRunning = false;
    }
  }

  Future<void> _performBack() async {
    if (_closingScan || _closingResponse) return;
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
    controller.selectSection(AppSection.settings);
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

  Object get _pageIdentity => switch (controller.stage) {
    AppStage.shell when controller.setupReadyPending => 'setup-ready',
    AppStage.checklist => (
      AppStage.checklist,
      controller.setupIntroductionPending,
    ),
    AppStage.unifiedScan => 'shared-scan',
    AppStage.requestReview when _closingResponse => 'response-exit',
    AppStage.requestReview
        when _closingScan || controller.requests.showsUnifiedScanPresentation =>
      'shared-scan',
    _ => controller.stage,
  };

  bool get _ordinaryPage => const {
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

  bool get _allowsIosEdgeBack => switch (controller.stage) {
    AppStage.welcome => controller.hasWalletAdditionRoute,
    AppStage.checklist ||
    AppStage.protection => !controller.busy || controller.canLeavePublicProbe,
    AppStage.shell =>
      controller.section == AppSection.settings &&
          !controller.busy &&
          !controller.accountNames.busy,
    AppStage.walletFull ||
    AppStage.offlineUpdate ||
    AppStage.recoveryGuide ||
    AppStage.retirement ||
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

  Widget _buildShell(BuildContext context) => SetupProgressScope(
    listenable: controller,
    shouldReset: () => controller.stage == AppStage.welcome,
    builder: (context) => PopScope(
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
              controller.stage != AppStage.protection,
          // Ready follows the opened-store proof: the old setup page must
          // already be gone when the native cover is released.
          instant:
              controller.setupReadyPending ||
              _pageIdentity == 'shared-scan' ||
              _pageIdentity == 'response-exit' ||
              (controller.stage == AppStage.requestReview &&
                  (controller.requests.phase == RequestPhase.permission ||
                      isScanPermissionNotice(
                        controller.requests.message?.code,
                      ))),
          animate:
              _ordinaryPage &&
              _entrySerial == 0 &&
              !(controller.stage == AppStage.requestReview &&
                  controller.requests.phase == RequestPhase.responded),
          child: switch (controller.stage) {
            _ when controller.recoveryPresentationCovered => const Scaffold(),
            AppStage.loading ||
            AppStage.storageBlocked => StorageScreen(controller: controller),
            AppStage.welcome => ScanPresentationCommit(
              binding: controller.setupInterruptionReceipt,
              onRendered: controller.acknowledgeSetupInterruption,
              child: WelcomeScreen(
                onBack: controller.hasWalletAdditionRoute
                    ? () => unawaited(_goBack())
                    : null,
                onCreate: controller.busy
                    ? null
                    : () => _begin(RecoveryMode.create),
                onRestore: controller.busy
                    ? null
                    : () => _begin(RecoveryMode.restore),
                notice: controller.hasWalletAdditionRoute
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
            AppStage.checklist when controller.setupIntroductionPending =>
              HowItWorksScreen(
                onBack: () => unawaited(_goBack()),
                onContinue: controller.busy
                    ? null
                    : controller.continueSetupIntroduction,
              ),
            AppStage.checklist ||
            AppStage.protection => FidelityPreparationScreen(
              controller: controller,
              connections: widget.connectionState ?? controller.connections,
              checking: controller.stage == AppStage.protection,
            ),
            AppStage.offlineUpdate => OfflineUpdateScreen(
              onDone: controller.closeOfflineUpdate,
            ),
            AppStage.accountReveal =>
              controller.showingReceiveAddress
                  ? ReceiveAddressScreen(controller: controller)
                  : AccountScreen(controller: controller),
            AppStage.phraseView => PhraseScreen(
              controller: controller,
              accountName: controller.accountDisplayName,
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
            AppStage.shell when controller.setupReadyPending =>
              FidelityWalletNamePage(controller: controller, setup: true),
            AppStage.shell => VaultEntryTransition(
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
            ),
            AppStage.unifiedScan => UnifiedScanScreen(
              controller: controller.unified,
              connectionWarningIgnored: controller.ignoredOfflineRisk,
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
                controller: controller.unified,
                connectionWarningIgnored: controller.ignoredOfflineRisk,
                selectedController: controller.requests,
                cameraBuilder: widget.cameraBuilder,
                onExit: () => _requestRequestExit(_closeRequestReview),
                cancelIdentifier:
                    controller.requests.remainingRoundExitFence == null
                    ? VaultSemanticIds.requestCancel
                    : VaultSemanticIds.actionClose,
              ),
            AppStage.requestReview => SharedRequestScreen(
              controller: controller.requests,
              connectionWarning: controller.connections == null
                  ? null
                  : HomeConnectionWarningStrip(
                      connections: controller.connections!,
                    ),
              connectionWarningIgnored: controller.ignoredOfflineRisk,
              accountName: controller.accountDisplayName,
              walletName: controller.homeWalletName,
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
    return Scaffold(
      appBar: loading
          ? null
          : vaultAppBar(context, title: const SizedBox.shrink()),
      body: SafeArea(
        child: VaultPage(
          child: Builder(
            builder: (context) {
              final content = VaultStatusPanel(
                centerContent: true,
                icon: loading ? VaultGlyph.lock : VaultGlyph.shieldAlert,
                title: loading ? ShellCopy.openingYourWallet : problem.title,
                message: loading
                    ? ShellCopy.stayInThisAppWhileYourPhoneChecksAccess
                    : problem.description,
                primary: loading
                    ? Center(
                        child: SizedBox.square(
                          dimension: 36,
                          child: VaultMotion.reduced(context)
                              ? const VaultIcon(VaultGlyph.hourglass)
                              : const CircularProgressIndicator(),
                        ),
                      )
                    : const SizedBox.shrink(),
                supplement:
                    loading ||
                        (controller.inventory?.recoveryEligible != true &&
                            !problem.canInspect)
                    ? null
                    : VaultSurface(
                        padding: const EdgeInsets.symmetric(horizontal: 16),
                        child: Column(
                          children: [
                            if (controller.inventory?.recoveryEligible ==
                                true) ...[
                              VaultListRow(
                                label: ShellCopy.viewRecoveryWords,
                                semanticsIdentifier:
                                    VaultSemanticIds.phraseEntry,
                                showChevron: controller.canViewRecoveryWords,
                                onTap: controller.canViewRecoveryWords
                                    ? controller.openPhraseView
                                    : null,
                              ),
                            ],
                            if (problem.canInspect) ...[
                              if (controller.inventory?.recoveryEligible ==
                                  true)
                                const Divider(height: 1),
                              VaultListRow(
                                label: ShellCopy.reviewRecoverySteps,
                                semanticsIdentifier:
                                    VaultSemanticIds.recoverySteps,
                                onTap: controller.canOpenRecoveryGuide
                                    ? () => controller.openRecoveryGuide(
                                        topic: RecoveryTopic.deviceFault,
                                      )
                                    : null,
                              ),
                            ],
                          ],
                        ),
                      ),
                supportDetails: loading
                    ? null
                    : VaultProblemDetails.content(problem),
              );
              // Delay the whole loading presentation, not just its spinner. Native
              // work and route publication continue while the ground stays stable.
              return loading
                  ? VaultDelayedIndicator(reducedChild: content, child: content)
                  : content;
            },
          ),
        ),
      ),
      bottomNavigationBar: loading || problem.requiresRestart
          ? null
          : VaultActionDock(
              key: const ValueKey('storage-primary-action-dock'),
              child: VaultButton(
                label: problem.canInspect
                    ? ShellCopy.checkAgain
                    : ShellCopy.reviewRecoverySteps,
                onPressed: problem.canInspect
                    ? controller.busy
                          ? null
                          : controller.inspectStorage
                    : controller.canOpenRecoveryGuide
                    ? controller.openRecoveryGuide
                    : null,
                semanticsIdentifier: VaultSemanticIds.settingsRecheck,
              ),
            ),
    );
  }
}

class ProtectionScreen extends StatelessWidget {
  const ProtectionScreen({
    super.key,
    required this.controller,
    this.setupMode = RecoveryMode.create,
    this.connectionState,
    this.screenLockAdvice = const PlatformScreenLockAdviceService(),
  });
  final AppController controller;
  final ScreenLockAdviceService screenLockAdvice;
  final RecoveryMode setupMode;
  final ConnectionStateController? connectionState;

  Future<void> _otherOptions(BuildContext context) async {
    final mode = await showVaultDetailsSheet<RecoveryMode>(
      context,
      title: ShellCopy.otherOptions,
      child: VaultListRow(
        label: ShellCopy.restoreWallet,
        semanticsIdentifier: VaultSemanticIds.setupRestore,
        showChevron: true,
        onTap: () => Navigator.of(context).pop(RecoveryMode.restore),
      ),
    );
    if (context.mounted && mode != null && controller.canAttemptRecovery) {
      await controller.launchRecovery(mode);
    }
  }

  Widget _details(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          ScreenCopy.aboutReadiness,
          style: setupBodyStyle(context, secondary: true),
        ),
        const SizedBox(height: 16),
        if (controller.signer.capability case final assessment?) ...[
          ReadinessValueRow(
            label: assessment.platformLabel,
            value: assessment.physicalValidation
                ? ShellCopy.physicallyChecked
                : ShellCopy.checkedByTheApp,
            color: context.secondaryText,
          ),
          for (final profile in assessment.profiles) ...[
            const SizedBox(height: 12),
            ReadinessValueRow(
              label: profile.name,
              value: profile.statusLabel,
              color: profile.status == CapabilityStatus.available
                  ? context.positiveText
                  : context.warningMark,
            ),
            Text(
              profile.reason,
              style: setupBodyStyle(context, secondary: true),
            ),
            if (profile.securityLevel case final level?)
              Text(
                ShellCopy.reportedLevel(level),
                style: setupBodyStyle(context, secondary: true),
              ),
          ],
          for (final detail in assessment.presentationDetails)
            if (!assessment.profiles.any((profile) => profile.reason == detail))
              Text(
                ShellCopy.capabilityDetail(detail),
                style: setupBodyStyle(context, secondary: true),
              ),
        ],
        const SizedBox(height: 16),
        VaultButton(
          label: ScreenCopy.checkAgain,
          semanticsIdentifier: VaultSemanticIds.settingsRecheck,
          kind: VaultButtonKind.secondary,
          onPressed: controller.busy ? null : controller.runCapabilityProbe,
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (controller.signer.busy) {
      return ReadinessCheckScreen(onBack: () => unawaited(controller.goBack()));
    }
    return ReadinessResultScreen(
      controller: controller,
      setupMode: setupMode,
      connectionState: connectionState,
      screenLockAdvice: screenLockAdvice,
      onDetails: () => unawaited(
        showVaultDetailsSheet<void>(
          context,
          title: ScreenCopy.aboutThisCheck,
          child: _details(context),
        ),
      ),
      onOtherOptions: () => unawaited(_otherOptions(context)),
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
  });
  final Key? homeKey;
  final bool firstRun;
  final VoidCallback? onDismissIntroduction;

  final AppController controller;
  final ConnectionStateController? connectionState;

  @override
  Widget build(BuildContext context) {
    return ColoredBox(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: VaultSectionStack(
        index: controller.section.index,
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
  bool? _animateHomeEntrance;
  bool _attentionScheduled = false;
  bool _attentionShowing = false;
  int _attentionGeneration = 0;
  _HomeAttentionRoutes? _attentionRoutes;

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
      controller.addListener(_retireAttentionIfOutsideHome);
    }
  }

  void _retireAttentionIfOutsideHome() {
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
    super.dispose();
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
            child: Text(ShellCopy.supportCode(code)),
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
              title: null,
              onClose: onClose,
              child: DefaultTextStyle.merge(
                style: const TextStyle(fontSize: 16, height: 25 / 16),
                child: Column(
                  key: const ValueKey('home-attention-sheet'),
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Semantics(
                      liveRegion: true,
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const VaultIcon(VaultGlyph.info, size: 20),
                          const SizedBox(width: 12),
                          Expanded(child: Text(message)),
                        ],
                      ),
                    ),
                    if (attention.supportCode case final code?) ...[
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
          controller.selectSection(AppSection.settings);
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
        if (_homePaint != null && scannerOwnsForeground) return _homePaint!;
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
        final enabled =
            !connectionBlocked &&
            attention == null &&
            !_attentionShowing &&
            !controller.busy &&
            !controller.homeAccessUnavailable &&
            controller.hasViewingContext;
        final observation = controller.connections?.observation;
        final showsWarning =
            (observation?.homeBlockingCauses.isNotEmpty ?? false) &&
            !controller.homeAccessUnavailable;
        final passphrase = controller.homeShowsPassphraseBadge;
        return _homePaint = FidelityHome(
          animateEntrance: _animateHomeEntrance ??= !scannerOwnsForeground,
          scrollStorageKey: PageStorageKey((
            'home-scroll',
            controller.walletPresentationEpoch,
          )),
          name: controller.homeAccessUnavailable
              ? AppCopy.walletUnavailable
              : passphrase
              ? AppCopy.passphraseWallet
              : controller.homeWalletName,
          avatar: passphrase
              ? const FidelityPassphraseAvatar()
              : controller.homeAvatarReady
              ? AccountAvatarImage(avatar: controller.homeAvatar, size: 40)
              : const SizedBox.shrink(),
          onSettings: controller.busy || _attentionShowing || attention != null
              ? null
              : () => controller.selectSection(AppSection.settings),
          onConnect: enabled ? controller.openAccountReveal : null,
          onAddress: enabled ? controller.openReceiveAddress : null,
          onScan: enabled ? controller.openUnifiedScan : null,
          scanBusy: controller.busy && !scannerOwnsForeground,
          passphraseClose: passphrase && enabled
              ? () => unawaited(controller.closePassphraseWallet())
              : null,
          testnet: kSignerNetwork == 'testnet',
          warning: showsWarning
              ? () => unawaited(showHomeConnectionWarning(context, controller))
              : null,
          admittedWithRisk: showsWarning && !connectionBlocked,
          hasNetworkPath:
              observation?.networkStatus == NetworkConnectionStatus.detected ||
              observation?.wifi == ConnectionSetting.on,
          reminder: controller.showConnectionReminder
              ? HomeConnectionReminder(
                  onConnect: enabled ? controller.openAccountReveal : null,
                )
              : null,
          unavailable: controller.homeAccessUnavailable
              ? HomeAccessPanel(
                  title: ShellCopy.checkThisWallet,
                  message: [
                    ShellCopy.checkThisWalletBeforeContinuing,
                    ?ShellCopy.homeNotice(null, controller.recoveryMessage),
                  ].join('\n'),
                  action: _CheckWalletButton(controller: controller),
                )
              : null,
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

class LegacySettingsScreen extends StatefulWidget {
  const LegacySettingsScreen({
    super.key,
    required this.controller,
    this.connectionState,
  });
  final AppController controller;
  final ConnectionStateController? connectionState;
  @override
  State<LegacySettingsScreen> createState() => _LegacySettingsScreenState();
}

class _SettingsProtectionDetails extends StatelessWidget {
  const _SettingsProtectionDetails({
    required this.controller,
    required this.connections,
  });
  final AppController controller;
  final ConnectionStateController? connections;
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([controller, connections]),
    builder: (context, _) {
      final observation = connections?.observation;
      final observed = observation?.support == ConnectionSupport.observed;
      String value(ConnectionSetting? state) => switch (state) {
        ConnectionSetting.on => ShellCopy.on,
        ConnectionSetting.off => ShellCopy.off,
        _ => ShellCopy.checkManually,
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (controller.signer.capability case final assessment?) ...[
            _CapabilityReport(assessment: assessment, framed: false),
            const SizedBox(height: 16),
          ],
          const Text(ShellCopy.useADedicatedPhoneKeepTheOSCurrentAndTurn),
          const SizedBox(height: 16),
          if (observed) ...[
            for (final (label, state) in [
              (ShellCopy.airplaneMode, observation?.airplaneMode),
              (ShellCopy.wiFi, observation?.wifi),
              (ShellCopy.bluetooth, observation?.bluetooth),
              (
                ShellCopy.uSBDebugging,
                switch (observation?.usbDebugging) {
                  UsbDebuggingSetting.on => ConnectionSetting.on,
                  _ => ConnectionSetting.unknown,
                },
              ),
            ])
              VaultFactRow(label: label, value: value(state)),
            ConnectionFactRow(
              label: ScreenCopy.locationServices,
              value: value(observation?.locationServices),
              attention:
                  observation?.warningCauses.contains(
                    ConnectionWarningCause.locationServicesOn,
                  ) ??
                  false,
            ),
            const SizedBox(height: 16),
            const Text(
              ShellCopy.cellularNFCAndUSBConnectionsAreNotFullyCheckedConfirm,
            ),
            const SizedBox(height: 8),
            MergeSemantics(
              child: VaultIdentifiedSemantics(
                identifier: VaultSemanticIds.settingsProtectionOpenSettings,
                child: TextButton(
                  onPressed: connections?.openSettings,
                  child: const Text(ShellCopy.openConnectionSettings),
                ),
              ),
            ),
            if (connections?.settingsFailure case final failure?)
              Text(controllerMessageText(failure)),
          ] else ...[
            if (observation != null &&
                observation.support == ConnectionSupport.iosPath) ...[
              ConnectionPathNotice(observation),
              ConnectionFactRow(
                label: ScreenCopy.locationServices,
                value: value(observation.locationServices),
                attention: observation.warningCauses.contains(
                  ConnectionWarningCause.locationServicesOn,
                ),
              ),
              for (final label in [
                ShellCopy.airplaneMode,
                ShellCopy.wiFi,
                ShellCopy.bluetooth,
              ])
                VaultFactRow(label: label, value: ShellCopy.checkManually),
              const SizedBox(height: 16),
            ],
            const Text(ScreenCopy.openControlCenterAdvice),
          ],
          MergeSemantics(
            child: VaultIdentifiedSemantics(
              identifier: VaultSemanticIds.settingsProtectionRecheck,
              child: TextButton(
                onPressed: controller.busy
                    ? null
                    : () async {
                        await Future.wait([
                          controller.runCapabilityProbe(),
                          if (connections != null) connections!.refresh(),
                        ]);
                      },
                child: const Text(ShellCopy.checkProtectionAgain),
              ),
            ),
          ),
        ],
      );
    },
  );
}

class _LegacySettingsScreenState extends State<LegacySettingsScreen> {
  bool _editingName = false;
  bool _editingAvatar = false;
  _SettingsVisuals? _idleVisuals;
  // Native commit can release networkBusy before the successor account
  // presentation has loaded. Keep the last public pair until both reads settle.
  int? _networkPaintOriginEpoch;
  bool _successorPresentationObserved = false;
  int _avatarPaintGeneration = 0;
  int? _decodedAvatarEpoch;
  AccountAvatar? _decodedAvatar;
  ({int epoch, AccountAvatar? avatar})? _warmingAvatar;
  late final Future<AppVersionMetadata?> _version = AppVersionService().read();
  AppController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_observeNetworkPaintStart);
    controller.accountNames.addListener(_observeSuccessorPresentation);
    controller.accountAvatars.addListener(_observeSuccessorPresentation);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      unawaited(controller.qrAutoClose.load());
      unawaited(controller.oneTimeAddressVerification.load());
    });
  }

  @override
  void didUpdateWidget(covariant LegacySettingsScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == controller) return;
    oldWidget.controller.removeListener(_observeNetworkPaintStart);
    oldWidget.controller.accountNames.removeListener(
      _observeSuccessorPresentation,
    );
    oldWidget.controller.accountAvatars.removeListener(
      _observeSuccessorPresentation,
    );
    _idleVisuals = null;
    _clearNetworkPaint();
    controller.addListener(_observeNetworkPaintStart);
    controller.accountNames.addListener(_observeSuccessorPresentation);
    controller.accountAvatars.addListener(_observeSuccessorPresentation);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(controller.oneTimeAddressVerification.load());
    });
  }

  @override
  void dispose() {
    controller.removeListener(_observeNetworkPaintStart);
    controller.accountNames.removeListener(_observeSuccessorPresentation);
    controller.accountAvatars.removeListener(_observeSuccessorPresentation);
    super.dispose();
  }

  void _observeNetworkPaintStart() {
    if (controller.accountPresentationBackgrounded) {
      _idleVisuals = null;
      _clearNetworkPaint();
      return;
    }
    if (controller.networkBusy) {
      _networkPaintOriginEpoch ??= signerNetworkState.epoch;
    }
  }

  void _observeSuccessorPresentation() {
    final origin = _networkPaintOriginEpoch;
    if (origin != null &&
        (controller.accountPresentationRefreshing ||
            controller.accountNames.busy ||
            controller.accountAvatars.loading)) {
      _successorPresentationObserved = true;
    }
  }

  Widget _qrAutoCloseSetting(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      _qrAutoCloseControl(context),
      if (controller.qrAutoClose.changing)
        PositionedDirectional(
          end: 14,
          bottom: 14,
          child: Semantics(
            label: ShellCopy.changingQRSetting,
            liveRegion: true,
            child: const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
    ],
  );

  Widget _oneTimeAddressVerificationSetting(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      VaultIdentifiedSemantics(
        identifier: VaultSemanticIds.settingsOneTimeAddressVerification,
        child: VaultToggleTile(
          key: const ValueKey('one-time-address-verification-switch'),
          settingsStyle: true,
          leading: const VaultIcon(VaultGlyph.settingsEyeClosed),
          title: const Text(ShellCopy.oneTimeAddressVerification),
          subtitle: const Text(ShellCopy.oneTimeAddressVerificationDescription),
          value: controller.oneTimeAddressVerification.enabled,
          // An unread value is drawn as off; a tap would write, not check.
          onChanged:
              !controller.busy &&
                  !controller.oneTimeAddressVerification.busy &&
                  controller.oneTimeAddressVerification.available
              ? (enabled) =>
                    unawaited(controller.setOneTimeAddressVerification(enabled))
              : null,
        ),
      ),
      if (controller.oneTimeAddressVerification.changing)
        const PositionedDirectional(
          end: 14,
          bottom: 14,
          child: SizedBox.square(
            dimension: 16,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        ),
    ],
  );

  Future<void> _showNetworkSheet() async {
    final presentationEpoch = controller.walletPresentationEpoch;
    final String? session;
    try {
      session = await controller.captureNetworkEdit();
    } catch (_) {
      return;
    }
    if (!mounted || presentationEpoch != controller.walletPresentationEpoch) {
      return;
    }
    final target = await showVaultDetailsSheet<bool>(
      context,
      title: ShellCopy.network,
      child: ListenableBuilder(
        listenable: controller,
        builder: (context, _) => Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            for (final testnet in [false, true]) ...[
              Semantics(
                identifier: testnet
                    ? VaultSemanticIds.settingsNetworkTestnetOption
                    : VaultSemanticIds.settingsNetworkMainnet,
                selected: (kSignerNetwork == 'testnet') == testnet,
                enabled: controller.canSwitchNetwork,
                button: true,
                label: testnet ? ShellCopy.testnet : ShellCopy.mainnet,
                excludeSemantics: true,
                onTap: controller.canSwitchNetwork
                    ? () => Navigator.of(context).pop(testnet)
                    : null,
                child: VaultRowPress(
                  onTap: controller.canSwitchNetwork
                      ? () => Navigator.of(context).pop(testnet)
                      : null,
                  child: ListTile(
                    key: ValueKey(
                      testnet
                          ? 'network-testnet-option'
                          : 'network-mainnet-option',
                    ),
                    enabled: controller.canSwitchNetwork,
                    contentPadding: EdgeInsets.zero,
                    minTileHeight: 52,
                    title: Text(
                      testnet ? ShellCopy.testnet : ShellCopy.mainnet,
                    ),
                    trailing: (kSignerNetwork == 'testnet') == testnet
                        ? const VaultIcon(VaultGlyph.check)
                        : null,
                    onTap: null,
                  ),
                ),
              ),
              if (!testnet) const Divider(height: 1),
            ],
          ],
        ),
      ),
    );
    if (!mounted || target == null || target == (kSignerNetwork == 'testnet')) {
      return;
    }
    await controller.switchNetwork(
      target,
      session: session,
      presentationEpoch: presentationEpoch,
    );
  }

  Widget _qrAutoCloseControl(BuildContext context) {
    const title = ShellCopy.closeQRScreensAutomatically;
    const description = ShellCopy.appliesToNewQRExchanges;
    final value = controller.qrAutoClose.enabled;
    final onChanged =
        !controller.busy &&
            !controller.qrAutoClose.busy &&
            controller.qrAutoClose.available
        ? (bool enabled) => unawaited(controller.setQrAutoClose(enabled))
        : null;
    if (MediaQuery.textScalerOf(context).scale(16) <= 24) {
      return VaultIdentifiedSemantics(
        identifier: VaultSemanticIds.settingsQrAutoClose,
        child: VaultToggleTile(
          key: const ValueKey('qr-auto-close-switch'),
          settingsStyle: true,
          leading: const VaultIcon(VaultGlyph.settingsTime),
          title: const Text(title),
          subtitle: const Text(description),
          value: value,
          onChanged: onChanged,
        ),
      );
    }
    // At large text the label owns the full row width. Reserving a trailing
    // switch beside it would split the word "automatically" mid-word.
    return Semantics(
      key: const ValueKey('qr-auto-close-switch'),
      identifier: VaultSemanticIds.settingsQrAutoClose,
      container: true,
      label: ShellCopy.autoCloseSemantics(title, description),
      toggled: value,
      enabled: onChanged != null,
      onTap: onChanged == null ? null : () => onChanged(!value),
      child: ExcludeSemantics(
        child: VaultListPressSurface(
          builder: (context, inset) => VaultRowPress(
            onTap: onChanged == null ? null : () => onChanged(!value),
            child: Padding(
              padding: EdgeInsets.symmetric(horizontal: inset, vertical: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      VaultIcon(
                        VaultGlyph.settingsTime,
                        size: 20,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          title,
                          style: Theme.of(context).textTheme.bodyLarge
                              ?.copyWith(
                                fontSize: 16,
                                height: 22 / 16,
                                fontWeight: FontWeight.w500,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Padding(
                    padding: const EdgeInsetsDirectional.only(start: 32),
                    child: Text(
                      description,
                      style: Theme.of(context).textTheme.bodyMedium
                          ?.copyWith(fontSize: 16, height: 22 / 16),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: VaultToggle(value: value, onChanged: onChanged),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _editName() async {
    if (!controller.accountNameAvailable) {
      await controller.refreshAccountName();
    }
    if (!mounted ||
        controller.busy ||
        _editingName ||
        controller.accountNames.busy ||
        !controller.accountNameAvailable ||
        !controller.hasViewingContext ||
        controller.hasPassphraseWallet ||
        controller.stage != AppStage.shell ||
        controller.section != AppSection.settings) {
      return;
    }
    setState(() => _editingName = true);
    try {
      final saved = await showAccountNameEditorSheet(
        context,
        controller: controller.accountNames,
      );
      await _finishName(saved == true);
    } finally {
      if (mounted) setState(() => _editingName = false);
    }
  }

  Future<void> _editAvatar() async {
    if (!controller.canEditAccountAvatar || _editingAvatar) return;
    _editingAvatar = true;
    final version = controller.accountAvatars.contextVersion;
    try {
      if (!controller.accountAvatars.available) {
        await controller.refreshAccountAvatar();
      }
      if (!mounted ||
          !controller.canEditAccountAvatar ||
          version != controller.accountAvatars.contextVersion) {
        return;
      }
      await showAccountAvatarSheet(
        context,
        controller: controller.accountAvatars,
      );
    } finally {
      _editingAvatar = false;
    }
  }

  Future<void> _finishName(bool saved) async {
    if (saved && !controller.accountNameAvailable) {
      await controller.refreshAccountName();
    }
    if (!mounted) return;
    FocusScope.of(context).unfocus();
    setState(() => _editingName = false);
  }

  Widget _group(
    BuildContext context,
    String? title,
    List<Widget> rows, {
    Widget? titleTrailing,
  }) {
    final colors = context.colors;
    final radius = BorderRadius.circular(VaultRadius.raised);
    return Padding(
      key: ValueKey(title ?? ShellCopy.removeThisWallet),
      padding: const EdgeInsets.only(bottom: 24),
      child: Theme(
        data: Theme.of(context).copyWith(
          textTheme: Theme.of(context).textTheme.copyWith(
            bodyMedium: Theme.of(context).textTheme.bodyMedium
                ?.copyWith(fontSize: 16, height: 22 / 16),
          ),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null)
              Padding(
                padding: const EdgeInsetsDirectional.only(start: 6, bottom: 10),
                child: Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Semantics(
                      header: true,
                      child: Text(
                        title,
                        style: context.type.callout.copyWith(
                          color: context.secondaryText,
                        ),
                      ),
                    ),
                    ?titleTrailing,
                  ],
                ),
              ),
            DecoratedBox(
              decoration: ShapeDecoration(
                shape: RoundedSuperellipseBorder(borderRadius: radius),
                shadows: VaultShadows.raised(colors),
              ),
              child: Material(
                color: colors.cardRaised,
                shape: RoundedSuperellipseBorder(borderRadius: radius),
                clipBehavior: Clip.antiAlias,
                child: Builder(
                  builder: (cardContext) => VaultCardPressScope(
                    cardContext: cardContext,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (final (index, row) in rows.indexed) ...[
                            if (index > 0 &&
                                (row is VaultListRow ||
                                    row is MergeSemantics ||
                                    row is Stack))
                              Divider(height: 1, color: colors.hairline),
                            row,
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final networkPaintPending = _networkPaintPending();
    final pending = controller.qrAutoClose.changing || networkPaintPending;
    final visuals = pending
        ? (_idleVisuals ?? _SettingsVisuals(controller))
        : (_idleVisuals = _SettingsVisuals(controller));
    return _buildPage(
      context,
      visuals,
      networkPaintPending: networkPaintPending,
      avatarVisuals: networkPaintPending
          ? visuals
          : _SettingsVisuals(controller),
    );
  }

  bool _networkPaintPending() {
    if (controller.accountPresentationBackgrounded ||
        controller.stage != AppStage.shell ||
        controller.custodyFault != null) {
      _idleVisuals = null;
      _clearNetworkPaint();
      return false;
    }
    if (controller.networkBusy) {
      _networkPaintOriginEpoch ??= signerNetworkState.epoch;
      return true;
    }
    final origin = _networkPaintOriginEpoch;
    if (origin == null) return false;
    final epoch = signerNetworkState.epoch;
    final presentationLoading =
        controller.accountPresentationRefreshing ||
        controller.accountNames.busy ||
        controller.accountAvatars.loading;
    if (presentationLoading) {
      _successorPresentationObserved = true;
      return true;
    }
    if (_successorPresentationObserved) {
      final avatar = controller.accountAvatar;
      if (_decodedAvatarEpoch == epoch && _decodedAvatar == avatar) {
        _clearNetworkPaint();
        return false;
      }
      _warmSuccessorAvatar(epoch, avatar);
    }
    return true;
  }

  void _warmSuccessorAvatar(int epoch, AccountAvatar? avatar) {
    final request = (epoch: epoch, avatar: avatar);
    if (_warmingAvatar == request) return;
    _warmingAvatar = request;
    final generation = ++_avatarPaintGeneration;
    final pixels = (36 * MediaQuery.devicePixelRatioOf(context)).ceil().clamp(
      1,
      512,
    );
    final provider = ResizeImage.resizeIfNeeded(
      pixels,
      pixels,
      AssetImage((avatar ?? AccountAvatar.profile01).assetPath),
    );
    unawaited(
      precacheImage(
        provider,
        context,
        onError: (error, stack) {
          FlutterError.reportError(
            FlutterErrorDetails(
              exception: error,
              stack: stack,
              context: ErrorDescription('preparing the Settings profile image'),
            ),
          );
        },
      ).then((_) {
        if (!mounted ||
            generation != _avatarPaintGeneration ||
            _networkPaintOriginEpoch == null ||
            signerNetworkState.epoch != epoch) {
          return;
        }
        setState(() {
          _warmingAvatar = null;
          _decodedAvatarEpoch = epoch;
          _decodedAvatar = avatar;
        });
      }),
    );
  }

  void _clearNetworkPaint() {
    _networkPaintOriginEpoch = null;
    _successorPresentationObserved = false;
    _warmingAvatar = null;
    _decodedAvatarEpoch = null;
    _decodedAvatar = null;
    ++_avatarPaintGeneration;
  }

  Widget _buildPage(
    BuildContext context,
    _SettingsVisuals visuals, {
    required bool networkPaintPending,
    required _SettingsVisuals avatarVisuals,
  }) => Semantics(
    identifier: VaultSemanticIds.screenSettings,
    container: true,
    child: VaultPage(
      verticalInset: 0,
      child: Padding(
        padding: const EdgeInsets.only(bottom: VaultSpacing.md),
        child: ScrollAffordance(
          fadeColor: context.colors.pageGrouped,
          builder: (scroll) => ListView(
            key: const PageStorageKey('vault-settings-scroll'),
            controller: scroll,
            padding: const EdgeInsets.only(top: 20),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              _group(
                context,
                ShellCopy.account,
                [
                  VaultListRow(
                    settingsStyle: true,
                    leading: const VaultIcon(VaultGlyph.settingsScroll),
                    label: ShellCopy.name,
                    semanticsIdentifier: VaultSemanticIds.settingsName,
                    value: visuals.name,
                    showChevron: visuals.nameAction,
                    onTap:
                        networkPaintPending ||
                            controller.busy ||
                            controller.accountNames.busy ||
                            controller.hasPassphraseWallet ||
                            !controller.hasLockedVault
                        ? null
                        : _editName,
                  ),
                  VaultListRow(
                    key: const ValueKey('account-avatar-setting'),
                    settingsStyle: true,
                    leading: const VaultIcon(VaultGlyph.settingsUser),
                    label: ShellCopy.profileImage,
                    semanticsIdentifier: VaultSemanticIds.settingsProfileImage,
                    valueLayoutReferences: avatarVisuals.avatarImageOnly
                        ? null
                        : AccountAvatar.values
                              .map(ModelCopy.accountAvatarLabel)
                              .toList(growable: false),
                    value: avatarVisuals.avatarImageOnly
                        ? null
                        : avatarVisuals.avatarLabel,
                    semanticsValue: avatarVisuals.avatarImageOnly
                        ? avatarVisuals.avatarLabel
                        : null,
                    trailing: AccountAvatarImage(
                      avatar: avatarVisuals.avatar,
                      size: 36,
                    ),
                    showChevron: visuals.avatarAction,
                    onTap:
                        !networkPaintPending && controller.canEditAccountAvatar
                        ? _editAvatar
                        : null,
                  ),
                  VaultListRow(
                    key: const ValueKey('network-row'),
                    settingsStyle: true,
                    leading: const VaultIcon(VaultGlyph.settingsGlobe),
                    label: ShellCopy.network,
                    semanticsIdentifier: VaultSemanticIds.settingsNetwork,
                    value: kSignerNetwork == 'testnet'
                        ? ShellCopy.testnet
                        : ShellCopy.mainnet,
                    showChevron: true,
                    onTap: !networkPaintPending && controller.canSwitchNetwork
                        ? _showNetworkSheet
                        : null,
                  ),
                  if (!visuals.hasVault)
                    const Padding(
                      padding: EdgeInsets.only(bottom: 12),
                      child: Text(ShellCopy.createOrRestoreYourWalletFirst),
                    ),
                  if (controller.networkMessage case final message?)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 12),
                      child: Text(AppCopy.message(message)),
                    ),
                  if (controller.networkFailure case final failure?)
                    VaultListRow(
                      label: ShellCopy.detailsForSupport,
                      onTap: () => unawaited(
                        showVaultDetailsSheet<void>(
                          context,
                          title: ShellCopy.networkSwitch,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                ShellCopy.targetNetwork(
                                  AppCopy.networkName(
                                    controller.networkTargetLabel,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 12),
                              Text(ShellCopy.vaultError(failure.code)),
                              if (failure.diagnostic case final diagnostic?)
                                Text(
                                  ShellCopy.diagnostic(
                                    diagnostic.phase,
                                    diagnostic.reason,
                                  ),
                                ),
                            ],
                          ),
                        ),
                      ),
                    ),
                ],
                titleTrailing: visuals.passphraseSelected
                    ? const PassphraseWalletBadge()
                    : null,
              ),
              if (AppAppearanceScope.maybeOf(context) case final appearance?)
                _group(context, ShellCopy.appearance, [
                  VaultListRow(
                    settingsStyle: true,
                    leading: const VaultIcon(VaultGlyph.settingsTheme),
                    label: ShellCopy.theme,
                    semanticsIdentifier: VaultSemanticIds.settingsTheme,
                    value: appearance.label,
                    showChevron: true,
                    onTap:
                        controller.busy ||
                            controller.accountNames.busy ||
                            appearance.busy
                        ? null
                        : () => showAppAppearanceSheet(context, appearance),
                  ),
                ]),
              _group(context, ShellCopy.protection, [
                MergeSemantics(
                  child: VaultListRow(
                    settingsStyle: true,
                    leading: const VaultIcon(VaultGlyph.settingsShieldKeyhole),
                    label: ShellCopy.protectionDetails,
                    semanticsIdentifier:
                        VaultSemanticIds.settingsProtectionDetails,
                    showChevron: true,
                    onTap: controller.busy
                        ? null
                        : () => showVaultDetailsSheet<void>(
                            context,
                            title: ShellCopy.protectionDetails,
                            child: _SettingsProtectionDetails(
                              controller: controller,
                              connections: widget.connectionState,
                            ),
                          ),
                  ),
                ),
                if (visuals.hasVault) ...[
                  // The uncertain-change result copy is awaiting approval.
                  // Keep this dependent entry unavailable until it is resolved.
                  const VaultListRow(
                    settingsStyle: true,
                    leading: VaultIcon(VaultGlyph.settingsLock),
                    label: ShellCopy.changePasscode,
                    showChevron: false,
                    semanticsIdentifier:
                        VaultSemanticIds.settingsChangePasscode,
                  ),
                  VaultListRow(
                    settingsStyle: true,
                    leading: const VaultIcon(VaultGlyph.settingsLogOut),
                    label: ShellCopy.lockWallet,
                    semanticsIdentifier: VaultSemanticIds.settingsLockWallet,
                    showChevron: false,
                    onTap: controller.canManageWallet
                        ? () => unawaited(controller.lockWallet())
                        : null,
                  ),
                ],
                _qrAutoCloseSetting(context),
                if (controller.qrAutoClose.message case final message?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(controllerMessageText(message)),
                  ),
                if (controller.qrAutoClose.retryRequired)
                  VaultListRow(
                    settingsStyle: true,
                    leading: const VaultIcon(VaultGlyph.settingsRenew),
                    label: ShellCopy.checkSettingAgain,
                    semanticsIdentifier: VaultSemanticIds.settingsRecheck,
                    onTap: controller.busy
                        ? null
                        : () => unawaited(controller.qrAutoClose.load()),
                  ),
              ]),
              if (visuals.hasVault) ...[
                _group(context, ShellCopy.wallets, [
                  VaultListRow(
                    settingsStyle: true,
                    leading: const VaultIcon(VaultGlyph.settingsKey),
                    label: ShellCopy.viewRecoveryWords,
                    semanticsIdentifier: VaultSemanticIds.phraseEntry,
                    showChevron: visuals.wordsAction,
                    onTap:
                        controller.canViewRecoveryWords &&
                            !controller.accountNames.busy
                        ? controller.openPhraseView
                        : null,
                  ),
                  VaultListRow(
                    settingsStyle: true,
                    leading: const VaultIcon(VaultGlyph.settingsIncognito),
                    label: visuals.passphraseSelected
                        ? ShellCopy.closePassphraseWallet
                        : ShellCopy.openAPassphraseWallet,
                    showChevron: visuals.passphraseAction,
                    semanticsIdentifier: visuals.passphraseSelected
                        ? VaultSemanticIds.passphraseClose
                        : VaultSemanticIds.passphraseEntry,
                    onTap:
                        controller.canManagePassphraseWallet &&
                            !controller.accountNames.busy
                        ? () => unawaited(
                            controller.hasPassphraseWallet
                                ? controller.closePassphraseWallet()
                                : controller.openPassphraseWallet(),
                          )
                        : null,
                  ),
                  VaultListRow(
                    settingsStyle: true,
                    leading: const VaultIcon(VaultGlyph.settingsAddNew),
                    label: ShellCopy.addAnotherWallet,
                    semanticsIdentifier: VaultSemanticIds.settingsAddWallet,
                    showChevron: controller.canManageWallet,
                    onTap: controller.canManageWallet
                        ? () => unawaited(controller.addWallet())
                        : null,
                  ),
                  if (controller.passphraseMessage case final message?)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 16),
                      child: Text(AppCopy.message(message)),
                    ),
                ]),
              ],
              _group(context, ShellCopy.experimental, [
                _oneTimeAddressVerificationSetting(context),
                if (controller.oneTimeAddressVerification.message
                    case final message?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(controllerMessageText(message)),
                  ),
                if (!controller.oneTimeAddressVerification.available &&
                    !controller.oneTimeAddressVerification.busy &&
                    controller.oneTimeAddressVerification.message != null)
                  VaultListRow(
                    key: const ValueKey(
                      'one-time-address-verification-recheck',
                    ),
                    settingsStyle: true,
                    leading: const VaultIcon(VaultGlyph.settingsRenew),
                    label: ShellCopy.checkSettingAgain,
                    onTap: controller.busy
                        ? null
                        : () => unawaited(
                            controller.oneTimeAddressVerification.load(),
                          ),
                  ),
              ]),
              _group(context, ShellCopy.about, [
                FutureBuilder<AppVersionMetadata?>(
                  future: _version,
                  builder: (context, snapshot) => Column(
                    children: [
                      VaultListRow(
                        settingsStyle: true,
                        leading: const VaultIcon(VaultGlyph.settingsVizor),
                        label: ShellCopy.version,
                        value: snapshot.connectionState == ConnectionState.done
                            ? snapshot.data?.label ?? ShellCopy.unavailable
                            : ShellCopy.loading,
                      ),
                      VaultListRow(
                        settingsStyle: true,
                        leading: const VaultIcon(VaultGlyph.settingsSync),
                        label: ScreenCopy.supportedNetworkUpgrade,
                        value: snapshot.connectionState == ConnectionState.done
                            ? snapshot.data?.supportedNetworkUpgrade ??
                                  ShellCopy.unavailable
                            : ShellCopy.loading,
                      ),
                    ],
                  ),
                ),
                VaultListRow(
                  settingsStyle: true,
                  leading: const VaultIcon(VaultGlyph.update),
                  label: ScreenCopy.offlineUpdate,
                  semanticsIdentifier: VaultSemanticIds.settingsOfflineUpdate,
                  showChevron: true,
                  onTap: controller.canManageWallet
                      ? controller.openOfflineUpdate
                      : null,
                ),
              ]),
              if (visuals.retirementVisible)
                _group(context, null, [
                  VaultListRow(
                    settingsStyle: true,
                    leading: const VaultIcon(VaultGlyph.settingsTrash),
                    label: ShellCopy.removeThisWallet,
                    semanticsIdentifier: VaultSemanticIds.retirementEntry,
                    destructive: true,
                    showChevron: visuals.retirementAction,
                    onTap:
                        controller.accountNames.busy ||
                            !controller.canOpenRetirement
                        ? null
                        : controller.openRetirement,
                  ),
                ]),
            ],
          ),
        ),
      ),
    ),
  );
}

final class _SettingsVisuals {
  _SettingsVisuals(AppController controller)
    : hasVault = controller.hasLockedVault,
      passphraseSelected = controller.hasPassphraseWallet,
      nameAction =
          !controller.busy &&
          !controller.accountNames.busy &&
          controller.accountNames.canBeginEdit &&
          !controller.hasPassphraseWallet &&
          controller.hasLockedVault,
      avatarAction = controller.canEditAccountAvatar,
      avatarImageOnly =
          controller.accountAvatars.available || controller.hasPassphraseWallet,
      wordsAction =
          controller.canViewRecoveryWords && !controller.accountNames.busy,
      passphraseAction =
          controller.canManagePassphraseWallet && !controller.accountNames.busy,
      retirementVisible = controller.canOpenRetirement,
      retirementAction =
          controller.canOpenRetirement && !controller.accountNames.busy,
      name = controller.hasPassphraseWallet
          ? ModelCopy.accountLabel(controller.accountDisplayName)
          : controller.accountNames.busy
          ? ShellCopy.loading
          : controller.accountNameAvailable
          ? controller.accountDisplayName.customLabel ?? ShellCopy.account0
          : (controller.settingsAccountNamePresentation == null
                    ? null
                    : controller.settingsAccountNamePresentation!.customLabel ??
                          ModelCopy.account0) ??
                (controller.hasLockedVault
                    ? ShellCopy.couldnTLoadTapToRetry
                    : ShellCopy.noWallet),
      avatar = controller.accountAvatar,
      avatarLabel = !controller.accountAvatars.allowed
          ? controller.hasPassphraseWallet
                ? ShellCopy.defaultProfileImage
                : controller.hasLockedVault
                ? ShellCopy.unavailable
                : ShellCopy.noWallet
          : controller.accountAvatars.available
          ? controller.accountAvatar?.label ?? ShellCopy.defaultProfileImage
          : controller.accountAvatars.loading
          ? ShellCopy.loading
          : ShellCopy.imageUnavailableTapToRetry;

  final bool hasVault,
      passphraseSelected,
      nameAction,
      avatarAction,
      avatarImageOnly,
      wordsAction,
      passphraseAction,
      retirementVisible,
      retirementAction;
  final String name, avatarLabel;
  final AccountAvatar? avatar;
}

class _CapabilityReport extends StatelessWidget {
  const _CapabilityReport({required this.assessment, this.framed = true});

  final CapabilityAssessment assessment;

  /// False inside a surface that already groups the report.
  final bool framed;

  @override
  Widget build(BuildContext context) {
    final report = _content(context);
    return framed ? VaultSurface(child: report) : report;
  }

  Widget _content(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          const VaultIcon(VaultGlyph.phoneLock, size: 20),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              assessment.platformLabel,
              style: Theme.of(context).textTheme.titleMedium,
            ),
          ),
        ],
      ),
      const SizedBox(height: 6),
      Text(
        assessment.physicalValidation
            ? ShellCopy.physicallyChecked
            : ShellCopy.checkedByTheApp,
        style: Theme.of(context).textTheme.labelMedium,
      ),
      if (assessment.profiles.isNotEmpty) ...[
        const Divider(height: 30),
        for (final profile in assessment.profiles) ...[
          Text(profile.name, style: Theme.of(context).textTheme.labelLarge),
          const SizedBox(height: 4),
          Text(
            profile.statusLabel,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 4),
          Text(
            profile.reason,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: context.secondaryText),
          ),
          if (profile.securityLevel case final level?) ...[
            const SizedBox(height: 4),
            Text(
              ShellCopy.reportedLevel(level),
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: context.secondaryText),
            ),
          ],
          const SizedBox(height: 14),
        ],
      ],
      for (final detail in assessment.presentationDetails) ...[
        Text(
          ShellCopy.capabilityDetail(detail),
          style: Theme.of(context).textTheme.bodySmall,
        ),
        const SizedBox(height: 6),
      ],
    ],
  );
}
