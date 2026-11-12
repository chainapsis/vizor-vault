import '../data/unified_scan_service.dart' show UnifiedScanPurpose;
import 'copy/screen_copy.dart';
import 'copy/shell_copy.dart';
import 'copy/app_copy.dart';
import 'copy/app_messages.dart';
import 'copy/controller_copy.dart';
import 'copy/controller_messages.dart';
import 'copy/model_copy.dart';

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;

import '../data/account_avatar.dart';
import '../data/home_art.dart';
import '../data/capability.dart';
import '../data/connection_state_service.dart';
import '../data/app_version_service.dart';
import '../data/native_service.dart';
import '../data/recovery_service.dart';
import '../data/signer_network.dart';
import '../data/setup_metadata_service.dart';
import 'account_screen.dart';
import 'account_name_editor.dart';
import 'account_avatar_picker.dart';
import 'action_dock.dart';
import 'address_screen.dart';
import 'app_controller.dart';
import 'app_appearance_controller.dart';
import 'app_appearance_sheet.dart';
import 'connection_state_controller.dart';
import 'app_theme.dart';
import 'home_art_controller.dart';
import 'home_image_picker.dart';
import 'home_presentation.dart';
import 'qr_camera.dart';
import 'request_phase.dart';
import 'scan_presentation_commit.dart';
import 'shared_request_controller.dart';
import 'shared_request_screen.dart';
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
import 'vault_sheet.dart' show VaultRowPress;
import 'vault_motion.dart';
import 'task_components.dart';
import 'settings_toggle.dart';
import 'vault_entry_transition.dart';
import 'vault_semantic_ids.dart';
import 'vault_identified_semantics.dart';
import 'vault_icon.dart';

WidgetStateProperty<Color?>? _steadyPendingColor(
  WidgetStateProperty<Color?>? color,
) => color == null
    ? null
    : WidgetStateProperty.resolveWith(
        (states) => color.resolve({...states}..remove(WidgetState.disabled)),
      );

ButtonStyle? _settingsBackStyle(
  BuildContext context,
  AppController controller,
) {
  if (!controller.qrAutoClose.changing && !controller.networkBusy) return null;
  final style = Theme.of(context).iconButtonTheme.style;
  return (style ?? const ButtonStyle()).copyWith(
    foregroundColor:
        _steadyPendingColor(style?.foregroundColor) ??
        WidgetStatePropertyAll(Theme.of(context).colorScheme.onSurface),
  );
}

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
            controller.walletEntryState != WalletEntryState.adding,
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
      onGenerateRoute: (_) =>
          MaterialPageRoute<void>(builder: (_) => widget.child),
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
  RecoveryMode _setupMode = RecoveryMode.create;
  late int _seenSetupSerial;
  int _entrySerial = 0;
  RemainingRoundExitFence? _remainingRoundExitFence;
  BuildContext? _remainingRoundPromptContext;
  AppController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    _seenSetupSerial = controller.setupCompletionSerial;
    controller.addListener(_observeSetup);
  }

  @override
  void didUpdateWidget(covariant _ProductShellPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.controller, controller)) {
      oldWidget.controller.removeListener(_observeSetup);
      _seenSetupSerial = controller.setupCompletionSerial;
      _entrySerial = 0;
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
        setState(() => _entrySerial = _seenSetupSerial);
      }
    }
  }

  @override
  void dispose() {
    controller.removeListener(_observeSetup);
    super.dispose();
  }

  void _begin(RecoveryMode mode) {
    setState(() => _setupMode = mode);
    if (mode == RecoveryMode.restore) {
      unawaited(controller.beginRestore());
    } else {
      controller.begin();
    }
  }

  Future<void> _goBack() async {
    if (const {
          AppStage.shell,
          AppStage.welcome,
          AppStage.storageBlocked,
        }.contains(controller.stage) &&
        controller.section != AppSection.home) {
      if (controller.accountNames.busy) return;
      FocusManager.instance.primaryFocus?.unfocus();
      controller.selectSection(AppSection.home);
      return;
    }
    if (controller.stage == AppStage.requestReview) {
      if (controller.requests.phase == RequestPhase.responded &&
          controller.requests.response != null) {
        return;
      }
      await _requestRequestExit(controller.goBack);
      return;
    }
    await controller.goBack();
  }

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
      await controller.closeRequestReview();
      return true;
    }
    return false;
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
    AppStage.unifiedScan => 'shared-scan',
    AppStage.requestReview
        when controller.requests.showsUnifiedScanPresentation =>
      'shared-scan',
    _ => controller.stage,
  };

  bool get _ordinaryPage => const {
    AppStage.welcome,
    AppStage.checklist,
    AppStage.protection,
    AppStage.shell,
    AppStage.recoveryGuide,
    AppStage.storageBlocked,
  }.contains(controller.stage);

  bool get _allowsIosEdgeBack =>
      !controller.busy &&
      !controller.accountNames.busy &&
      switch (controller.stage) {
        AppStage.checklist ||
        AppStage.walletFull ||
        AppStage.protection ||
        AppStage.recoveryGuide => true,
        AppStage.shell => controller.section == AppSection.settings,
        _ => false,
      };

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => PopScope(
      canPop:
          controller.stage == AppStage.welcome &&
          controller.walletEntryState != WalletEntryState.adding,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_goBack());
      },
      child: VaultIosEdgeBack(
        enabled: _allowsIosEdgeBack,
        onBack: () => unawaited(_goBack()),
        child: VaultPageTransition(
          key: ValueKey(controller.walletPresentationEpoch),
          identity: _pageIdentity,
          retainOutgoing: _ordinaryPage,
          animate: _ordinaryPage && _entrySerial == 0,
          animateFrom:
              _entrySerial == 0 &&
                  (controller.stage == AppStage.accountReveal ||
                      _pageIdentity == 'shared-scan')
              ? AppStage.shell
              : null,
          entryOffset: controller.stage == AppStage.accountReveal
              ? Offset.zero
              : _pageIdentity == 'shared-scan'
              ? const Offset(0, 24)
              : null,
          reverse:
              controller.stage == AppStage.shell ||
              controller.stage == AppStage.welcome,
          child: switch (controller.stage) {
            AppStage.loading ||
            AppStage.storageBlocked => StorageScreen(controller: controller),
            AppStage.welcome => ScanPresentationCommit(
              binding: controller.setupInterruptionReceipt,
              onRendered: controller.acknowledgeSetupInterruption,
              child: WelcomeScreen(
                onBack: controller.walletEntryState == WalletEntryState.adding
                    ? () => unawaited(controller.goBack())
                    : null,
                onCreate: () => _begin(RecoveryMode.create),
                onRestore: () => _begin(RecoveryMode.restore),
                notice: AppCopy.optional(
                  controller.recoveryMessage ?? controller.retirementMessage,
                ),
                onReviewExposure:
                    controller.recoveryMessage ==
                            AppMessage.recoveryScreenshotExposure &&
                        controller.canOpenRecoveryGuide
                    ? () => unawaited(controller.reviewRecoveryWordExposure())
                    : null,
              ),
            ),
            AppStage.checklist => PreparationScreen(
              controller: controller,
              connectionState: widget.connectionState,
            ),
            AppStage.protection => ProtectionScreen(
              controller: controller,
              setupMode: _setupMode,
            ),
            AppStage.accountReveal => AccountScreen(controller: controller),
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
            AppStage.shell => VaultEntryTransition(
              completionSerial: _entrySerial,
              child: MainShell(
                controller: controller,
                connectionState: widget.connectionState,
              ),
            ),
            AppStage.unifiedScan => UnifiedScanScreen(
              controller: controller.unified,
              cameraBuilder: widget.cameraBuilder,
              onExit: controller.closeUnifiedScan,
              onOpenApplicationSettings: _openUnifiedApplicationSettings,
            ),
            AppStage.requestReview
                when controller.requests.showsUnifiedScanPresentation =>
              UnifiedScanScreen(
                controller: controller.unified,
                selectedController: controller.requests,
                cameraBuilder: widget.cameraBuilder,
                onExit: () =>
                    _requestRequestExit(controller.closeRequestReview),
                trailing: controller.requests.remainingRoundExitFence == null
                    ? null
                    : VaultCloseButton(
                        label: ScreenCopy.cancelScan,
                        identifier: VaultSemanticIds.actionClose,
                        onPressed: () =>
                            _requestRequestExit(controller.closeRequestReview),
                      ),
              ),
            AppStage.requestReview => SharedRequestScreen(
              controller: controller.requests,
              accountName: controller.accountDisplayName,
              isPassphraseWallet: controller.hasPassphraseWallet,
              cameraBuilder: widget.cameraBuilder,
              onExit: () => _requestRequestExit(controller.closeRequestReview),
              onResponseDone: controller.completeRequestResponse,
              onOpenVaultSettings: _openRequestVaultSettings,
              onOpenApplicationSettings: _openRequestApplicationSettings,
            ),
            AppStage.addressCheck => AddressScreen(
              controller: controller.addresses,
              accountName: controller.accountDisplayName,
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
    final locked = problem.kind == VaultProblemKind.authenticationRequired;
    return Scaffold(
      appBar: loading
          ? null
          : vaultAppBar(context, title: const SizedBox.shrink()),
      body: SafeArea(
        child: VaultPage(
          child: VaultStatusPanel(
            centerContent: true,
            icon: loading || locked ? VaultGlyph.lock : VaultGlyph.shieldAlert,
            title: loading ? ShellCopy.openingYourWallet : problem.title,
            message: loading
                ? ShellCopy.stayInThisAppWhileYourPhoneChecksAccess
                : problem.description,
            primary: loading
                ? const Center(
                    child: SizedBox.square(
                      dimension: 36,
                      child: VaultDelayedIndicator(
                        child: CircularProgressIndicator(),
                      ),
                    ),
                  )
                : const SizedBox.shrink(),
            supplement:
                loading ||
                    ((controller.inventory?.recoveryEligible != true ||
                            locked) &&
                        !problem.canInspect)
                ? null
                : VaultSurface(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      children: [
                        if (!locked &&
                            controller.inventory?.recoveryEligible == true) ...[
                          VaultListRow(
                            label: ShellCopy.viewRecoveryWords,
                            semanticsIdentifier: VaultSemanticIds.phraseEntry,
                            showChevron: controller.canViewRecoveryWords,
                            onTap: controller.canViewRecoveryWords
                                ? controller.openPhraseView
                                : null,
                          ),
                        ],
                        if (problem.canInspect) ...[
                          if (!locked &&
                              controller.inventory?.recoveryEligible == true)
                            const Divider(height: 1),
                          VaultListRow(
                            label: locked
                                ? ShellCopy.troubleUnlocking
                                : ShellCopy.reviewRecoverySteps,
                            semanticsIdentifier: VaultSemanticIds.recoverySteps,
                            onTap: controller.canOpenRecoveryGuide
                                ? () => controller.openRecoveryGuide(
                                    topic: locked
                                        ? RecoveryTopic.unlockHelp
                                        : RecoveryTopic.deviceFault,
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
          ),
        ),
      ),
      bottomNavigationBar: loading || problem.requiresRestart
          ? null
          : VaultActionDock(
              key: const ValueKey('storage-primary-action-dock'),
              child: VaultButton(
                label: problem.canInspect
                    ? locked
                          ? ShellCopy.unlockWallet
                          : ShellCopy.checkAgain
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

class PreparationScreen extends StatelessWidget {
  const PreparationScreen({
    super.key,
    required this.controller,
    this.connectionState,
  });
  final AppController controller;
  final ConnectionStateController? connectionState;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: vaultAppBar(
      context,
      leading: VaultIdentifiedSemantics(
        identifier: VaultSemanticIds.actionBack,
        child: IconButton(
          tooltip: ShellCopy.back,
          onPressed: controller.goBack,
          icon: const VaultIcon(VaultGlyph.back),
        ),
      ),
      title: const Text(ShellCopy.prepareThisPhone),
    ),
    body: SafeArea(
      child: VaultPage(
        verticalInset: 0,
        child: ScrollAffordance(
          builder: (scroll) => ListView(
            key: const ValueKey('preparation-scroll'),
            controller: scroll,
            padding: const EdgeInsets.only(top: 20, bottom: 12),
            children: [
              VaultSurface(
                key: const ValueKey('preparation-lock-update-card'),
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Column(
                  children: [
                    const _PreparationStepRow(
                      step: 1,
                      glyph: VaultGlyph.phoneLock,
                      title: ShellCopy.setAScreenLock,
                      description:
                          ShellCopy.useThisPhoneSPasscodePINPatternOrPassword,
                    ),
                    Divider(height: 1, color: Theme.of(context).dividerColor),
                    const _PreparationStepRow(
                      step: 2,
                      glyph: VaultGlyph.update,
                      title: ShellCopy.installCurrentOSUpdates,
                      description: ShellCopy
                          .updateBeforeCreatingAVaultThenReturnThePhoneOffline,
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 10),
              _PreparationOfflineCard(state: connectionState),
              const SizedBox(height: 10),
              const VaultSurface(
                key: ValueKey('preparation-private-space-card'),
                padding: EdgeInsets.symmetric(horizontal: 16),
                child: _PreparationStepRow(
                  step: 4,
                  glyph: VaultGlyph.eyeOff,
                  title: ShellCopy.prepareAPrivateSpace,
                  description: ShellCopy
                      .recoveryWordsRequireAPrivateRoomAndADurablePaper,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
    bottomNavigationBar: VaultActionDock(
      key: const ValueKey('preparation-primary-action-dock'),
      child: VaultButton(
        label: ShellCopy.checkDeviceProtection,
        semanticsIdentifier: VaultSemanticIds.setupCheckProtection,
        onPressed: controller.inspectProtection,
      ),
    ),
  );
}

class _PreparationStepMark extends StatelessWidget {
  const _PreparationStepMark(this.step, this.glyph);
  final int step;
  final VaultGlyph glyph;

  @override
  Widget build(BuildContext context) {
    final scale = (MediaQuery.textScalerOf(context).scale(11) / 11).clamp(
      1.0,
      double.infinity,
    );
    return Semantics(
      label: ShellCopy.preparationStep(step),
      child: ExcludeSemantics(
        child: SizedBox.square(
          dimension: 32 * scale,
          child: Stack(
            clipBehavior: Clip.none,
            children: [
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Theme.of(context).scaffoldBackgroundColor,
                    shape: BoxShape.circle,
                  ),
                  child: Center(child: VaultIcon(glyph, size: 20 * scale)),
                ),
              ),
              Positioned(
                right: -4 * scale,
                top: -4 * scale,
                child: Container(
                  width: 18 * scale,
                  height: 18 * scale,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.lightPrimary,
                    shape: BoxShape.circle,
                    boxShadow: [
                      BoxShadow(
                        color: Theme.of(context).colorScheme.surface,
                        spreadRadius: 2 * scale,
                      ),
                    ],
                  ),
                  child: Text(
                    '$step',
                    style: const TextStyle(
                      fontSize: 11,
                      height: 1,
                      fontWeight: FontWeight.w600,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _PreparationStepRow extends StatelessWidget {
  const _PreparationStepRow({
    required this.step,
    required this.glyph,
    required this.title,
    required this.description,
  });
  final int step;
  final VaultGlyph glyph;
  final String title, description;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _PreparationStepMark(step, glyph),
          const SizedBox(width: 12),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.only(top: 5),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontSize: 15,
                      height: 21 / 15,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    description,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      fontSize: 13,
                      height: 18 / 13,
                      color: context.secondaryText,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

Color _preparationRiskInk(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? AppColors.destructive
    : AppColors.inputErrorLight;
Color _preparationCheckedInk(BuildContext context) =>
    Theme.of(context).brightness == Brightness.dark
    ? AppColors.positive
    : AppColors.checkedLight;

class _PreparationOfflineCard extends StatelessWidget {
  const _PreparationOfflineCard({required this.state});
  final ConnectionStateController? state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([state]),
    builder: (context, _) {
      final observation =
          state?.observation ??
          const ConnectionObservation.unknown(ConnectionSupport.staticOnly);
      final observed = observation.support == ConnectionSupport.observed;
      final warnings = <String>[
        if (observed && observation.airplaneMode == ConnectionSetting.off)
          ShellCopy.turnOnAirplaneModeBeforeSigning,
        if (observed && observation.wifi == ConnectionSetting.on)
          ShellCopy.turnOffWiFiBeforeSigning,
        if (observed && observation.bluetooth == ConnectionSetting.on)
          ShellCopy.turnOffBluetoothBeforeSigning,
        if (observed && observation.usbDebugging == UsbDebuggingSetting.on)
          ShellCopy.turnOffUsbDebuggingBeforeSigning,
      ];
      return VaultSurface(
        key: const ValueKey('preparation-offline-card'),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            MergeSemantics(
              child: Row(
                children: [
                  const _PreparationStepMark(3, VaultGlyph.airplane),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      ShellCopy.keepThisPhoneOffline,
                      style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                        fontSize: 15,
                        height: 21 / 15,
                        fontWeight: FontWeight.w600,
                        color: Theme.of(context).colorScheme.onSurface,
                      ),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 12),
            LayoutBuilder(
              builder: (context, bounds) {
                final scale = MediaQuery.textScalerOf(context).scale(12) / 12;
                final columns = bounds.maxWidth >= 4 * 76 * scale
                    ? 4
                    : bounds.maxWidth >= 2 * 76 * scale
                    ? 2
                    : 1;
                return Wrap(
                  runSpacing: 12,
                  children: [
                    for (final radio in [
                      (
                        id: 'airplane',
                        label: ShellCopy.airplaneMode,
                        glyph: VaultGlyph.airplane,
                        target: ConnectionSetting.on,
                        value: observed
                            ? observation.airplaneMode
                            : ConnectionSetting.on,
                        targetOnly: !observed,
                      ),
                      (
                        id: 'wifi',
                        label: ShellCopy.wiFi,
                        glyph: VaultGlyph.wifi,
                        target: ConnectionSetting.off,
                        value: observed
                            ? observation.wifi
                            : ConnectionSetting.off,
                        targetOnly: !observed,
                      ),
                      (
                        id: 'bluetooth',
                        label: ShellCopy.bluetooth,
                        glyph: VaultGlyph.bluetooth,
                        target: ConnectionSetting.off,
                        value: observed
                            ? observation.bluetooth
                            : ConnectionSetting.off,
                        targetOnly: !observed,
                      ),
                      (
                        id: 'cellular',
                        label: ShellCopy.cellular,
                        glyph: VaultGlyph.cellular,
                        target: ConnectionSetting.off,
                        value: ConnectionSetting.off,
                        targetOnly: true,
                      ),
                    ])
                      SizedBox(
                        width: bounds.maxWidth / columns,
                        child: _PreparationRadioTile(
                          key: ValueKey('preparation-radio-${radio.id}'),
                          label: radio.label,
                          glyph: radio.glyph,
                          value: radio.value,
                          target: radio.target,
                          targetOnly: radio.targetOnly,
                        ),
                      ),
                  ],
                );
              },
            ),
            const SizedBox(height: 12),
            for (final warning in warnings) ...[
              Text(
                warning,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontSize: 13,
                  height: 18 / 13,
                  fontWeight: FontWeight.w600,
                  color: _preparationRiskInk(context),
                ),
              ),
              const SizedBox(height: 4),
            ],
            Text(
              observed
                  ? ShellCopy
                        .cellularNFCAndUSBConnectionsAreNotFullyCheckedConfirm
                  : ShellCopy.setRadiosInControlCenter,
              style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                fontSize: 13,
                height: 18 / 13,
                color: context.secondaryText,
              ),
            ),
            if (observed) ...[
              const SizedBox(height: 12),
              VaultIdentifiedSemantics(
                identifier: VaultSemanticIds.connectionSettingsOpen,
                child: TextButton(
                  onPressed: state!.openSettings,
                  style: TextButton.styleFrom(
                    backgroundColor: Theme.of(context).scaffoldBackgroundColor,
                    foregroundColor: Theme.of(context).colorScheme.onSurface,
                    minimumSize: const Size(double.infinity, 40),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 10,
                    ),
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    shape: const StadiumBorder(),
                    textStyle: const TextStyle(
                      fontFamily: VaultType.uiFamily,
                      fontSize: 13,
                      height: 18 / 13,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  child: const Text(ShellCopy.openConnectionSettings),
                ),
              ),
              if (state?.settingsFailure case final failure?) ...[
                const SizedBox(height: 8),
                Text(
                  controllerMessageText(failure),
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontSize: 13,
                    height: 18 / 13,
                    color: _preparationRiskInk(context),
                  ),
                ),
              ],
            ],
          ],
        ),
      );
    },
  );
}

class _PreparationRadioTile extends StatelessWidget {
  const _PreparationRadioTile({
    super.key,
    required this.label,
    required this.glyph,
    required this.value,
    required this.target,
    required this.targetOnly,
  });
  final String label;
  final VaultGlyph glyph;
  final ConnectionSetting value, target;
  final bool targetOnly;

  @override
  Widget build(BuildContext context) {
    final wrong =
        !targetOnly && value != ConnectionSetting.unknown && value != target;
    final checked =
        !targetOnly && value != ConnectionSetting.unknown && value == target;
    final on = value == ConnectionSetting.on;
    final foreground = Theme.of(context).colorScheme.onSurface;
    final background = on
        ? AppColors.lightPrimary
        : Theme.of(context).colorScheme.surface;
    final text = switch (value) {
      ConnectionSetting.on => ShellCopy.on,
      ConnectionSetting.off => ShellCopy.off,
      ConnectionSetting.unknown => ShellCopy.checkManually,
    };
    return Semantics(
      container: true,
      label: targetOnly
          ? ShellCopy.connectionTarget(label, text)
          : ShellCopy.connectionObserved(label, text, wrong ? target : null),
      child: ExcludeSemantics(
        child: Column(
          children: [
            Container(
              key: const ValueKey('preparation-radio-circle'),
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: background,
                shape: BoxShape.circle,
                border: Border.all(
                  width: wrong ? 2 : 1,
                  color: wrong
                      ? _preparationRiskInk(context)
                      : Theme.of(context).brightness == Brightness.dark
                      ? AppColors.darkControlOutline
                      : AppColors.scanTrackLight,
                ),
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  VaultIcon(
                    glyph,
                    size: 24,
                    color: on ? Colors.white : foreground,
                  ),
                  if (value == ConnectionSetting.off)
                    Transform.rotate(
                      angle: -.7853981633974483,
                      child: Container(
                        width: 28,
                        height: 2,
                        decoration: BoxDecoration(
                          color: foreground,
                          boxShadow: [
                            BoxShadow(color: background, spreadRadius: 1.5),
                          ],
                        ),
                      ),
                    ),
                ],
              ),
            ),
            const SizedBox(height: 5),
            OverflowBox(
              fit: OverflowBoxFit.deferToChild,
              minWidth: 0,
              maxWidth: double.infinity,
              child: Text(
                label,
                maxLines: 1,
                softWrap: false,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  fontSize: 12,
                  height: 16 / 12,
                  fontWeight: FontWeight.w500,
                  color: foreground,
                ),
              ),
            ),
            const SizedBox(height: 3),
            Wrap(
              alignment: WrapAlignment.center,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 3,
              children: [
                if (wrong || checked)
                  VaultIcon(
                    wrong ? VaultGlyph.warning : VaultGlyph.checkCircle,
                    size: 12,
                    color: wrong
                        ? _preparationRiskInk(context)
                        : _preparationCheckedInk(context),
                  ),
                Text(
                  text,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    fontSize: 12,
                    height: 16 / 12,
                    color: wrong
                        ? _preparationRiskInk(context)
                        : context.secondaryText,
                  ),
                ),
              ],
            ),
          ],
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
  });
  final AppController controller;
  final RecoveryMode setupMode;

  Future<void> _otherOptions(BuildContext context) async {
    final mode = await showVaultDetailsSheet<RecoveryMode>(
      context,
      title: ShellCopy.otherOptions,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          VaultListRow(
            label: ShellCopy.restoreWallet,
            semanticsIdentifier: VaultSemanticIds.setupRestore,
            showChevron: true,
            onTap: () => Navigator.of(context).pop(RecoveryMode.restore),
          ),
          const Divider(height: 1),
          VaultListRow(
            label: ShellCopy.createWithPhysicalDice,
            semanticsIdentifier: VaultSemanticIds.setupCreateWithDice,
            showChevron: true,
            onTap: () => Navigator.of(context).pop(RecoveryMode.createDice),
          ),
        ],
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
        const Text(ShellCopy.useADedicatedPhoneKeepTheOSCurrentAndTurn),
        const SizedBox(height: 16),
        if (controller.signer.capability case final assessment?)
          _CapabilityReport(assessment: assessment, framed: false),
        const SizedBox(height: 16),
        VaultButton(
          label: ShellCopy.checkProtectionAgain,
          semanticsIdentifier: VaultSemanticIds.settingsRecheck,
          kind: VaultButtonKind.secondary,
          onPressed: controller.busy ? null : controller.runCapabilityProbe,
        ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final capability = controller.signer.capability;
    final available = controller.recoveryProfiles.isNotEmpty;
    return Scaffold(
      appBar: vaultAppBar(
        context,
        leading: VaultIdentifiedSemantics(
          identifier: VaultSemanticIds.actionBack,
          child: IconButton(
            tooltip: ShellCopy.back,
            onPressed: controller.goBack,
            icon: const VaultIcon(VaultGlyph.back),
          ),
        ),
        title: const Text(ShellCopy.deviceProtection),
      ),
      body: SafeArea(
        child: VaultPage(
          child: VaultShortStatusLayout(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Align(
                  alignment: Alignment.center,
                  child: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 310),
                    child: VaultStatusBlock(
                      iconColor: available
                          ? Theme.of(context).brightness == Brightness.dark
                                ? AppColors.availableDark
                                : AppColors.checkedLight
                          : null,
                      icon: available
                          ? VaultGlyph.shield
                          : VaultGlyph.phoneLock,
                      title: capability == null
                          ? ShellCopy.deviceProtectionNotChecked
                          : available
                          ? ShellCopy.thisPhoneCanProtectYourWallet
                          : ShellCopy.thisPhoneCanTProtectAWalletYet,
                      body: capability == null
                          ? ShellCopy
                                .aSupportedScreenLockIsRequiredToProtectRecoveryWords
                          : available
                          ? ShellCopy
                                .yourScreenLockProtectsRecoveryWordsOnThisPhone
                          : ShellCopy
                                .setAScreenLockThenCheckAgainIfProtectionStays,
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                VaultSurface(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (available) ...[
                        VaultListRow(
                          label: ShellCopy.protectedBy,
                          value: capability?.platform == CapabilityPlatform.ios
                              ? ShellCopy.devicePasscode
                              : ShellCopy.secureChip,
                        ),
                        const Divider(height: 1),
                      ],
                      VaultDetailsRow(
                        label: ShellCopy.details,
                        semanticsIdentifier:
                            VaultSemanticIds.setupProtectionDetails,
                        child: _details(context),
                      ),
                      if (available && setupMode == RecoveryMode.create) ...[
                        const Divider(height: 1),
                        VaultListRow(
                          label: ShellCopy.otherOptions,
                          semanticsIdentifier:
                              VaultSemanticIds.setupOtherOptions,
                          onTap: controller.canAttemptRecovery
                              ? () => _otherOptions(context)
                              : null,
                        ),
                      ],
                    ],
                  ),
                ),
                if (controller.recoveryMessage case final message?) ...[
                  const SizedBox(height: 16),
                  Semantics(
                    liveRegion: true,
                    child: Text(AppCopy.message(message)),
                  ),
                  if (message == AppMessage.recoveryScreenshotExposure)
                    TextButton(
                      onPressed: controller.canOpenRecoveryGuide
                          ? controller.reviewRecoveryWordExposure
                          : null,
                      child: const Text(ScreenCopy.recoveryWordsMayBeExposed),
                    ),
                ],
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: VaultActionDock(
        key: const ValueKey('protection-primary-action-dock'),
        child: VaultButton(
          label: available
              ? setupMode == RecoveryMode.create
                    ? ShellCopy.createWallet
                    : ShellCopy.restoreWallet
              : capability == null
              ? ShellCopy.checkDeviceProtection
              : ShellCopy.checkProtectionAgain,
          onPressed: available
              ? controller.canAttemptRecovery
                    ? () => controller.launchRecovery(setupMode)
                    : null
              : controller.busy
              ? null
              : controller.runCapabilityProbe,
          semanticsIdentifier: available
              ? setupMode == RecoveryMode.create
                    ? VaultSemanticIds.setupCreate
                    : VaultSemanticIds.setupRestore
              : VaultSemanticIds.setupCheckProtection,
        ),
      ),
    );
  }
}

class MainShell extends StatelessWidget {
  const MainShell({super.key, required this.controller, this.connectionState});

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
              controller: controller,
              connectionState: connectionState,
            ),
          ),
          Scaffold(
            appBar: vaultAppBar(
              context,
              leading: VaultIdentifiedSemantics(
                identifier: VaultSemanticIds.actionBack,
                child: IconButton(
                  tooltip: ShellCopy.back,
                  style: _settingsBackStyle(context, controller),
                  onPressed: controller.busy || controller.accountNames.busy
                      ? null
                      : () => controller.selectSection(AppSection.home),
                  icon: const VaultIcon(VaultGlyph.back),
                ),
              ),
              title: const Text(ShellCopy.settings),
            ),
            body: SafeArea(
              child: SettingsScreen(
                controller: controller,
                connectionState: connectionState,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({
    super.key,
    required this.controller,
    this.connectionState,
    this.artOverride,
    this.preview = false,
  });
  final AppController controller;
  final ConnectionStateController? connectionState;
  final HomeArt? artOverride;
  final bool preview;

  @override
  Widget build(BuildContext context) {
    final art =
        artOverride ??
        HomeArtScope.maybeOf(context)?.value ??
        HomeArt.defaultValue;
    final home = ListenableBuilder(
      listenable: Listenable.merge([controller, connectionState]),
      builder: (context, _) {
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
        final enabled =
            !controller.busy &&
            !controller.homeAccessUnavailable &&
            controller.hasViewingContext;
        return HomePresentation(
          art: art,
          busy: controller.busy,
          header: _header(context),
          network: HomeNetworkChip(
            label: signerNetworkState.signerNetworkLabel,
          ),
          guidance: _guidance(context),
          connect: HomeActionTile(
            label: ShellCopy.connectAWalletApp,
            icon: VaultGlyph.link,
            identifier: VaultSemanticIds.homeConnectWallet,
            emphasized: controller.connectionIntroductionPending,
            onTap: enabled ? controller.openAccountReveal : null,
          ),
          receive: HomeActionTile(
            label: ScreenCopy.checkReceiveAddress,
            icon: VaultGlyph.shieldCheck,
            identifier: 'vault.home.check_receive_address',
            onTap: enabled
                ? () => controller.openUnifiedScan(
                    purpose: UnifiedScanPurpose.address,
                  )
                : null,
          ),
          scan: controller.homeAccessUnavailable
              ? _CheckWalletButton(controller: controller)
              : HomeScanPictureButton(
                  art: art,
                  label: ShellCopy.scanRequest,
                  identifier: VaultSemanticIds.actionScanRequest,
                  onTap: enabled ? controller.openUnifiedScan : null,
                ),
        );
      },
    );
    if (preview) {
      return ExcludeFocus(
        child: IgnorePointer(child: ExcludeSemantics(child: home)),
      );
    }
    return Semantics(
      identifier: VaultSemanticIds.screenHome,
      container: true,
      child: home,
    );
  }

  Widget _header(BuildContext context) {
    final unavailable = controller.homeAccessUnavailable;
    final showBadge = !unavailable && controller.homeShowsPassphraseBadge;
    final titleStyle = Theme.of(context).textTheme.titleMedium?.copyWith(
      fontSize: 15,
      height: 20 / 15,
      fontWeight: FontWeight.w600,
      color: Colors.white,
    );
    return Padding(
      padding: EdgeInsets.fromLTRB(
        16,
        MediaQuery.paddingOf(context).top + 8,
        16,
        0,
      ),
      child: LayoutBuilder(
        builder: (context, bounds) {
          var separateBadge = false;
          if (showBadge) {
            final name = TextPainter(
              text: TextSpan(text: ModelCopy.account0, style: titleStyle),
              textDirection: Directionality.of(context),
              textScaler: MediaQuery.textScalerOf(context),
              locale: Localizations.maybeLocaleOf(context),
            )..layout();
            separateBadge =
                name.width + 8 + PassphraseWalletBadge.naturalWidth(context) >
                bounds.maxWidth - 44 - 44;
            name.dispose();
          }
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  if (!unavailable) ...[
                    AccountAvatarImage(
                      avatar: showBadge ? null : controller.accountAvatar,
                      size: 32,
                    ),
                    const SizedBox(width: 12),
                  ],
                  if (unavailable)
                    const Spacer()
                  else
                    Expanded(
                      child: showBadge && !separateBadge
                          ? Wrap(
                              spacing: 8,
                              runSpacing: 4,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              children: [
                                Text(ModelCopy.account0, style: titleStyle),
                                const PassphraseWalletBadge(),
                              ],
                            )
                          : Text(
                              showBadge
                                  ? ModelCopy.account0
                                  : controller.homeAccountLabel ??
                                        AppCopy.walletUnavailable,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: titleStyle,
                            ),
                    ),
                  VaultIdentifiedSemantics(
                    identifier: VaultSemanticIds.settingsEntry,
                    child: IconButton(
                      tooltip: ShellCopy.settings,
                      constraints: const BoxConstraints.tightFor(
                        width: 44,
                        height: 44,
                      ),
                      style: IconButton.styleFrom(
                        foregroundColor: Colors.white,
                        disabledForegroundColor: Colors.white.withValues(
                          alpha: .38,
                        ),
                      ),
                      onPressed: controller.busy
                          ? null
                          : () => controller.selectSection(AppSection.settings),
                      icon: const VaultIcon(VaultGlyph.settings, size: 22),
                    ),
                  ),
                ],
              ),
              if (separateBadge)
                const Padding(
                  padding: EdgeInsets.only(top: 4),
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: PassphraseWalletBadge(),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }

  HomeGuidanceCard? _guidance(BuildContext context) {
    if (controller.homeAccessUnavailable) {
      final cause = ShellCopy.homeNotice(null, controller.recoveryMessage);
      return HomeGuidanceCard(
        kind: 'unavailable',
        icon: VaultGlyph.lock,
        title: ShellCopy.checkThisWallet,
        message: [ShellCopy.checkThisWalletBeforeContinuing, ?cause].join('\n'),
      );
    }
    if (controller.busy) {
      return const HomeGuidanceCard(
        kind: 'busy',
        icon: VaultGlyph.hourglass,
        message: ShellCopy.finishTheCurrentActionOnThisPhoneBeforeScanningOr,
      );
    }
    final notice = ShellCopy.homeNotice(
      controller.unifiedScanFailureNotice?.message,
      null,
    );
    if (notice != null) {
      return HomeGuidanceCard(
        kind: 'notice',
        icon: VaultGlyph.info,
        message: notice,
        onClose: controller.unifiedScanFailureNotice == null
            ? null
            : controller.dismissUnifiedScanFailure,
        actions: [
          if (controller.unifiedScanFailureNotice case final failure?)
            _HomeGuidanceAction(
              label: ShellCopy.detailsForSupport,
              identifier: VaultSemanticIds.reviewSupportDetails,
              onTap: () => showVaultDetailsSheet<void>(
                context,
                title: ShellCopy.detailsForSupport,
                child: Text(ShellCopy.supportCode(failure.supportCode)),
              ),
            ),
        ],
      );
    }
    if (controller.recoveryMessage == AppMessage.accountQrPresentationFailed ||
        controller.recoveryMessage == AppMessage.remainingRequestsCancelled ||
        controller.recoveryMessage == AppMessage.phraseScreenshotExposure) {
      return HomeGuidanceCard(
        kind: 'notice',
        icon: VaultGlyph.info,
        message: AppCopy.message(controller.recoveryMessage!),
        onClose: controller.dismissRecoveryMessage,
        actions: [
          if (controller.recoveryMessage == AppMessage.phraseScreenshotExposure)
            _HomeGuidanceAction(
              label: ScreenCopy.recoveryWordsMayBeExposed,
              identifier: VaultSemanticIds.recoveryExposure,
              onTap: () => controller.openRecoveryGuide(
                topic: RecoveryTopic.phraseExposure,
              ),
            ),
        ],
      );
    }
    if (controller.requests.hasUnconfirmedResponse) {
      return HomeGuidanceCard(
        kind: 'unconfirmed',
        icon: VaultGlyph.info,
        message: controllerMessageText(
          controller.requests.unconfirmedResponseMessageForCurrent,
        ),
      );
    }
    final warning = connectionState?.observation.warning;
    if (warning != null) {
      return HomeGuidanceCard(
        kind: 'connection',
        icon: VaultGlyph.warning,
        iconColor: AppColors.warning,
        identifier: VaultSemanticIds.connectionSettingsOpen,
        onTap: connectionState!.openSettings,
        message: warning,
        actions: [
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Row(
              children: [
                Expanded(child: Text(ShellCopy.openConnectionSettings)),
                VaultIcon(
                  VaultGlyph.chevronRight,
                  size: 16,
                  color: AppColors.lightControlOutline,
                ),
              ],
            ),
          ),
          if (connectionState?.settingsFailure case final failure?)
            Text(controllerMessageText(failure)),
        ],
      );
    }
    if (controller.connectionIntroductionPending) {
      return HomeGuidanceCard(
        kind: 'introduction',
        icon: VaultGlyph.info,
        message: controller.setupMetadata?.origin == VaultSetupOrigin.restored
            ? ShellCopy.connectVizorVaultInYourWalletAppIfThisAccount
            : ShellCopy.chooseToConnectVizorVaultInYourWalletAppThen,
      );
    }
    final recoveryNotice = ShellCopy.homeNotice(
      null,
      controller.recoveryMessage,
    );
    if (recoveryNotice != null) {
      return HomeGuidanceCard(
        kind: 'notice',
        icon: VaultGlyph.info,
        message: recoveryNotice,
        onClose: controller.recoveryMessageDismissible
            ? controller.dismissRecoveryMessage
            : null,
      );
    }
    return null;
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
  Widget build(BuildContext context) => Theme(
    data: Theme.of(context).copyWith(
      filledButtonTheme: FilledButtonThemeData(
        style: Theme.of(context).filledButtonTheme.style?.copyWith(
          minimumSize: const WidgetStatePropertyAll(Size.fromHeight(96)),
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
          ),
        ),
      ),
    ),
    child: VaultButton(
      label: ShellCopy.checkWallet,
      semanticsIdentifier: VaultSemanticIds.settingsRecheck,
      loading: _checking || widget.controller.inventoryBusy,
      onPressed: widget.controller.busy ? null : _check,
    ),
  );
}

class _ConnectionChecklist extends StatelessWidget {
  const _ConnectionChecklist({required this.state, this.framed = false});
  final ConnectionStateController? state;
  final bool framed;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([state]),
    builder: (context, _) {
      final observation =
          state?.observation ??
          const ConnectionObservation.unknown(ConnectionSupport.staticOnly);
      if (observation.support != ConnectionSupport.observed) {
        return const Text(
          ShellCopy.checkAirplaneModeWiFiBluetoothCellularAndNFCIn,
        );
      }
      String label(ConnectionSetting setting) => switch (setting) {
        ConnectionSetting.on => ShellCopy.on,
        ConnectionSetting.off => ShellCopy.off,
        ConnectionSetting.unknown => ShellCopy.checkManually,
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (framed)
            VaultSurface(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: _rows(context, observation, label),
            )
          else
            _rows(context, observation, label),
          const SizedBox(height: 12),
          const Text(
            ShellCopy.cellularNFCAndUSBConnectionsAreNotFullyCheckedConfirm,
          ),
        ],
      );
    },
  );

  Widget _rows(
    BuildContext context,
    ConnectionObservation observation,
    String Function(ConnectionSetting) label,
  ) => Column(
    children: [
      for (final row in [
        (
          ShellCopy.airplaneMode,
          label(observation.airplaneMode),
          observation.airplaneMode == ConnectionSetting.off,
        ),
        (
          ShellCopy.wiFi,
          label(observation.wifi),
          observation.wifi == ConnectionSetting.on,
        ),
        (
          ShellCopy.bluetooth,
          label(observation.bluetooth),
          observation.bluetooth == ConnectionSetting.on,
        ),
        (
          ShellCopy.uSBDebugging,
          observation.usbDebugging == UsbDebuggingSetting.on
              ? ShellCopy.on
              : ShellCopy.checkManually,
          observation.usbDebugging == UsbDebuggingSetting.on,
        ),
      ])
        Padding(
          padding: EdgeInsets.symmetric(vertical: framed ? 16 : 4),
          child: VaultFactRow(
            label: row.$1,
            value: row.$2,
            valueStyle: Theme.of(context).textTheme.bodyMedium,
            valueChild: row.$3
                ? Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      VaultIcon(
                        VaultGlyph.warning,
                        size: 18,
                        color: context.warningMark,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        row.$2,
                        style: Theme.of(context).textTheme.bodyMedium
                            ?.copyWith(color: context.warningMark),
                      ),
                    ],
                  )
                : null,
          ),
        ),
    ],
  );
}

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({
    super.key,
    required this.controller,
    this.connectionState,
  });
  final AppController controller;
  final ConnectionStateController? connectionState;
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Widget _homeImageRow(BuildContext context) {
    final artController = HomeArtScope.maybeOf(context);
    final art = artController?.value ?? HomeArt.defaultValue;
    return VaultListRow(
      label: ScreenCopy.homeImage,
      semanticsValue: ScreenCopy.homeArtNames[art.name],
      semanticsIdentifier: 'vault.settings.home_image',
      showChevron: true,
      trailing: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.only(right: 4),
          child: Container(
            width: 24,
            height: 32,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(6),
              border: Border.all(color: Theme.of(context).dividerColor),
            ),
            clipBehavior: Clip.antiAlias,
            child: Image.asset(
              art.homeAsset,
              fit: BoxFit.cover,
              alignment: Alignment(0, art.homeAlignmentY),
            ),
          ),
        ),
      ),
      onTap:
          controller.busy ||
              controller.accountNames.busy ||
              artController == null ||
              artController.busy
          ? null
          : () => Navigator.of(context).push<void>(
              MaterialPageRoute(
                builder: (_) => HomeImagePicker(
                  controller: artController,
                  previewBuilder: (previewContext, selected) => HomeScreen(
                    controller: controller,
                    connectionState: widget.connectionState,
                    artOverride: selected,
                    preview: true,
                  ),
                ),
              ),
            ),
    );
  }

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
  void didUpdateWidget(covariant SettingsScreen oldWidget) {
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
          title: const Text(ShellCopy.oneTimeAddressVerification),
          subtitle: Text(
            ShellCopy.oneTimeAddressVerificationDescription,
            style: Theme.of(context).textTheme.bodySmall,
          ),
          value: controller.oneTimeAddressVerification.enabled,
          onChanged:
              !controller.busy && !controller.oneTimeAddressVerification.busy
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
          title: const Text(title),
          subtitle: Text(
            description,
            style: Theme.of(context).textTheme.bodySmall,
          ),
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
                  const Text(title),
                  const SizedBox(height: 8),
                  const Text(description),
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
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 20),
    child: Theme(
      data: Theme.of(context).copyWith(
        textTheme: Theme.of(context).textTheme.copyWith(
          bodyMedium: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(fontSize: 16, height: 22 / 16),
        ),
      ),
      child: VaultSurface(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null) ...[
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: titleTrailing == null
                    ? Text(
                        title,
                        style: Theme.of(context).textTheme.bodySmall
                            ?.copyWith(color: context.secondaryText),
                      )
                    : Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          Text(
                            title,
                            style: Theme.of(context).textTheme.bodySmall
                                ?.copyWith(color: context.secondaryText),
                          ),
                          titleTrailing,
                        ],
                      ),
              ),
              const SizedBox(height: 4),
            ],
            ...rows,
          ],
        ),
      ),
    ),
  );

  void _showProtection(BuildContext context) {
    unawaited(
      showVaultSheet<void>(
        context,
        builder: (context, onClose) => _ProtectionSheet(
          controller: controller,
          connectionState: widget.connectionState,
          onClose: onClose,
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
          builder: (scroll) => ListView(
            controller: scroll,
            padding: const EdgeInsets.only(top: 20),
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            children: [
              _group(
                context,
                ShellCopy.account,
                [
                  VaultListRow(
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
                  _homeImageRow(context),
                ]),
              _group(context, ShellCopy.protection, [
                VaultListRow(
                  label: ShellCopy.protectedBy,
                  semanticsIdentifier: VaultSemanticIds.settingsProtection,
                  value: visuals.hasVault
                      ? ShellCopy.passcodeAndDevicePasscode
                      : visuals.protectionLabel,
                  // The explanation is unchanged while its revised copy is held.
                  onTap: () => _showProtection(context),
                ),
                if (visuals.hasVault) ...[
                  // The uncertain-change result copy is awaiting approval.
                  // Keep this dependent entry unavailable until it is resolved.
                  const VaultListRow(
                    label: ShellCopy.changePasscode,
                    showChevron: false,
                    semanticsIdentifier:
                        VaultSemanticIds.settingsChangePasscode,
                  ),
                  VaultListRow(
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
                    child: Text(
                      message.code ==
                              ControllerMessageCode.qrSettingUnlockRequired
                          ? ShellCopy.useYourScreenLockToTurnAutomaticClosingOff
                          : controllerMessageText(message),
                    ),
                  ),
                if (controller.qrAutoClose.retryRequired)
                  VaultListRow(
                    label: ShellCopy.checkSettingAgain,
                    semanticsIdentifier: VaultSemanticIds.settingsRecheck,
                    onTap: controller.busy
                        ? null
                        : () => unawaited(controller.qrAutoClose.load()),
                  ),
              ]),
              if (visuals.hasVault) ...[
                _group(context, null, [
                  VaultListRow(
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
                    label: ShellCopy.addAnotherWallet,
                    semanticsIdentifier: VaultSemanticIds.settingsAddWallet,
                    showChevron: controller.canManageWallet,
                    onTap: controller.canManageWallet
                        ? () => unawaited(controller.addWallet())
                        : null,
                  ),
                ]),
                if (controller.passphraseMessage case final message?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 16),
                    child: Text(AppCopy.message(message)),
                  ),
              ],
              _group(context, ShellCopy.experimental, [
                _oneTimeAddressVerificationSetting(context),
                if (controller.oneTimeAddressVerification.message
                    case final message?)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Text(controllerMessageText(message)),
                  ),
              ]),
              _group(context, null, [
                FutureBuilder<AppVersionMetadata?>(
                  future: _version,
                  builder: (context, snapshot) => Column(
                    children: [
                      VaultListRow(
                        label: ShellCopy.version,
                        value: snapshot.connectionState == ConnectionState.done
                            ? snapshot.data?.label ?? ShellCopy.unavailable
                            : ShellCopy.loading,
                      ),
                      VaultListRow(
                        label: ScreenCopy.supportedNetworkUpgrade,
                        value: snapshot.connectionState == ConnectionState.done
                            ? snapshot.data?.supportedNetworkUpgrade ??
                                  ShellCopy.unavailable
                            : ShellCopy.loading,
                      ),
                    ],
                  ),
                ),
              ]),
              if (visuals.retirementVisible)
                _group(context, null, [
                  VaultListRow(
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

/// Public paint only. Every callback still uses the current admission guards.
class _ProtectionSheet extends StatefulWidget {
  const _ProtectionSheet({
    required this.controller,
    required this.connectionState,
    required this.onClose,
  });
  final AppController controller;
  final ConnectionStateController? connectionState;
  final VoidCallback? onClose;
  @override
  State<_ProtectionSheet> createState() => _ProtectionSheetState();
}

class _ProtectionSheetState extends State<_ProtectionSheet> {
  bool _report = false;
  AppController get controller => widget.controller;

  void _check() {
    if (controller.busy) return;
    setState(() => _report = true);
    unawaited(controller.runCapabilityProbe());
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      widget.controller,
      if (widget.connectionState != null) widget.connectionState!,
    ]),
    builder: (context, _) {
      final reduced = VaultMotion.reduced(context);
      final step = _ProtectionStep(
        key: ValueKey(_report),
        title: _report
            ? ShellCopy.deviceProtection
            : ShellCopy.protectionDetails,
        onBack: _report ? () => setState(() => _report = false) : null,
        onClose: widget.onClose,
        child: _report ? _observation(context) : _details(context),
      );
      return PopScope(
        canPop: !_report,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _report) setState(() => _report = false);
        },
        child: reduced
            ? KeyedSubtree(
                key: const ValueKey('protection-sheet-size'),
                child: step,
              )
            : AnimatedSize(
                key: const ValueKey('protection-sheet-size'),
                duration: VaultMotion.page,
                curve: VaultMotion.enter,
                alignment: Alignment.bottomCenter,
                child: AnimatedSwitcher(
                  duration: VaultMotion.page,
                  // Only the incoming step determines height. Retaining both steps
                  // would delay shrinking until the outgoing animation completed.
                  layoutBuilder: (current, _) =>
                      current ?? const SizedBox.shrink(),
                  transitionBuilder: (child, animation) => AnimatedBuilder(
                    animation: animation,
                    child: child,
                    builder: (context, child) => Opacity(
                      opacity: animation.value,
                      child: Transform.translate(
                        offset: Offset(
                          (_report ? 24 : -24) *
                              (1 -
                                  VaultMotion.enter.transform(animation.value)),
                          0,
                        ),
                        child: child,
                      ),
                    ),
                  ),
                  child: step,
                ),
              ),
      );
    },
  );

  Widget _checkButton(
    BuildContext context, {
    required String label,
    required String semanticsIdentifier,
    required VoidCallback? onPressed,
  }) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        filledButtonTheme: FilledButtonThemeData(
          style: (theme.filledButtonTheme.style ?? const ButtonStyle())
              .copyWith(
                minimumSize: const WidgetStatePropertyAll(Size.fromHeight(48)),
                backgroundColor: WidgetStatePropertyAll(
                  theme.brightness == Brightness.dark
                      ? AppColors.darkRaised
                      : AppColors.lightGround,
                ),
                foregroundColor: WidgetStatePropertyAll(
                  theme.colorScheme.onSurface,
                ),
                padding: const WidgetStatePropertyAll(
                  EdgeInsets.symmetric(horizontal: 24, vertical: 12),
                ),
                textStyle: const WidgetStatePropertyAll(
                  TextStyle(
                    fontFamily: VaultType.uiFamily,
                    fontSize: 16,
                    height: 24 / 16,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
        ),
      ),
      child: VaultButton(
        label: label,
        semanticsIdentifier: semanticsIdentifier,
        loading: controller.signer.busy,
        onPressed: onPressed,
      ),
    );
  }

  Widget _details(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      VaultFactRow(
        label: ShellCopy.protectedBy,
        value: _SettingsVisuals(controller).protectionLabel,
        labelStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
          fontSize: 15,
          height: 22 / 15,
          fontWeight: FontWeight.w400,
          color: context.secondaryText,
        ),
        valueStyle: Theme.of(context).textTheme.bodyMedium?.copyWith(
          fontSize: 15,
          height: 22 / 15,
          fontWeight: FontWeight.w500,
          color: Theme.of(context).colorScheme.onSurface,
        ),
      ),
      if (widget.connectionState?.observation.support ==
          ConnectionSupport.observed) ...[
        const SizedBox(height: 12),
        _ConnectionChecklist(state: widget.connectionState, framed: false),
      ],
      const SizedBox(height: 16),
      const Text(ShellCopy.everyProtectedActionUsesThisPhoneSScreenLock),
      const SizedBox(height: 16),
      const Text(ShellCopy.keepThisPhoneSOSCurrent),
      const SizedBox(height: 24),
      _checkButton(
        context,
        label: ShellCopy.checkDeviceProtection,
        semanticsIdentifier: VaultSemanticIds.setupCheckProtection,
        onPressed: controller.busy ? null : _check,
      ),
    ],
  );

  Widget _observation(BuildContext context) {
    final assessment = controller.signer.capability;
    final secondary = Theme.of(context).textTheme.bodySmall
        ?.copyWith(color: context.secondaryText);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (assessment == null)
          const Text(ShellCopy.deviceProtectionNotChecked)
        else ...[
          Text(
            assessment.reportValid
                ? ShellCopy.protectionObservation(
                    assessment.platformLabel,
                    assessment.physicalValidation,
                  )
                : assessment.platformLabel,
            style: secondary,
          ),
          for (final profile in assessment.profiles) ...[
            const SizedBox(height: 16),
            VaultFactRow(
              label: profile.name,
              valueChild: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (profile.status == CapabilityStatus.available) ...[
                    VaultIcon(
                      VaultGlyph.checkCircle,
                      size: 16,
                      color: context.positiveMark,
                    ),
                    const SizedBox(width: 6),
                  ],
                  Flexible(
                    child: Text(
                      profile.statusLabel,
                      style: profile.status == CapabilityStatus.available
                          ? TextStyle(color: context.positiveMark)
                          : null,
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 6),
            Text(profile.reason, style: secondary),
          ],
          for (final detail in assessment.presentationDetails)
            if (!assessment.profiles.any(
              (profile) => profile.reason == detail,
            )) ...[
              const SizedBox(height: 12),
              Text(detail, style: secondary),
            ],
        ],
        const SizedBox(height: 24),
        _checkButton(
          context,
          label: ShellCopy.checkProtectionAgain,
          semanticsIdentifier: VaultSemanticIds.settingsRecheck,
          onPressed: controller.busy ? null : controller.runCapabilityProbe,
        ),
      ],
    );
  }
}

class _ProtectionStep extends StatelessWidget {
  const _ProtectionStep({
    super.key,
    required this.title,
    required this.child,
    required this.onClose,
    this.onBack,
  });
  final String title;
  final Widget child;
  final VoidCallback? onClose, onBack;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final iconStyle = IconButton.styleFrom(
      backgroundColor: theme.colorScheme.surfaceContainerHighest,
      shape: const StadiumBorder(),
      minimumSize: const Size.square(VaultSheetTokens.closeSize),
      maximumSize: const Size.square(VaultSheetTokens.closeSize),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );
    return DefaultTextStyle.merge(
      style: const TextStyle(fontSize: 15, height: 22 / 15),
      child: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              VaultSheetTokens.side,
              VaultSheetTokens.top,
              VaultSheetTokens.side,
              VaultSheetTokens.bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                LayoutBuilder(
                  builder: (context, bounds) {
                    final left = onBack == null
                        ? 0.0
                        : VaultSheetTokens.titleClearance;
                    final measurement = TextPainter(
                      text: TextSpan(
                        text: title,
                        style: DefaultTextStyle.of(context).style
                            .merge(VaultSheetTokens.title),
                      ),
                      textDirection: Directionality.of(context),
                      textScaler: MediaQuery.textScalerOf(context),
                      maxLines: 1,
                    )..layout();
                    final belowControls =
                        measurement.width >
                        bounds.maxWidth -
                            left -
                            VaultSheetTokens.titleClearance;
                    final titleOffset = !belowControls && onBack != null
                        ? VaultSheetTokens.closeTop +
                              VaultSheetTokens.closeSize / 2 -
                              VaultSheetTokens.top -
                              measurement.height / 2
                        : 0.0;
                    measurement.dispose();
                    return Padding(
                      padding: EdgeInsets.only(
                        top: belowControls
                            ? VaultSheetTokens.closeTop +
                                  VaultSheetTokens.closeSize +
                                  VaultSheetTokens.titleGap -
                                  VaultSheetTokens.top
                            : 0,
                        left: belowControls ? 0 : left,
                        right: belowControls
                            ? 0
                            : VaultSheetTokens.titleClearance,
                      ),
                      child: Transform.translate(
                        offset: Offset(0, titleOffset),
                        child: Text(title, style: VaultSheetTokens.title),
                      ),
                    );
                  },
                ),
                const SizedBox(height: VaultSheetTokens.titleGap),
                Flexible(
                  child: ScrollAffordance(
                    expand: false,
                    topFadeHeight: 20,
                    bottomFadeHeight: 28,
                    fadeColor: theme.colorScheme.surface,
                    builder: (scroll) =>
                        SingleChildScrollView(controller: scroll, child: child),
                  ),
                ),
              ],
            ),
          ),
          if (onBack != null)
            Positioned(
              top: VaultSheetTokens.closeTop,
              left: VaultSheetTokens.side,
              child: VaultIdentifiedSemantics(
                identifier: VaultSemanticIds.actionBack,
                child: IconButton(
                  tooltip: ShellCopy.back,
                  onPressed: onBack,
                  style: iconStyle,
                  icon: const VaultIcon(VaultGlyph.back, size: 20),
                ),
              ),
            ),
          Positioned(
            top: VaultSheetTokens.closeTop,
            right: VaultSheetTokens.side,
            child: VaultIdentifiedSemantics(
              identifier: VaultSemanticIds.actionClose,
              child: IconButton(
                tooltip: ScreenCopy.close,
                onPressed: onClose,
                style: iconStyle,
                icon: const VaultIcon(
                  VaultGlyph.close,
                  size: VaultSheetTokens.closeGlyph,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

final class _SettingsVisuals {
  _SettingsVisuals(AppController controller)
    : protectionLabel = switch (controller.inventory?.profile) {
        'android-strongbox' || 'android-tee' => ShellCopy.secureChip,
        'ios-keychain-device-passcode' => ShellCopy.devicePasscode,
        _ => ShellCopy.notSetUp,
      },
      hasVault = controller.hasLockedVault,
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
  final String name, avatarLabel, protectionLabel;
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
              ShellCopy.reportedLevel(
                level,
                profile.hardwareAuthentication == true,
              ),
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
