import 'dart:async';

import 'package:flutter/material.dart';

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
import 'qr_camera.dart';
import 'shared_request_controller.dart';
import 'shared_request_screen.dart';
import 'unified_scan_screen.dart';
import 'phrase_screen.dart';
import 'vault_screen.dart';
import 'recovery_guide.dart';
import 'retirement_screen.dart';
import 'scroll_affordance.dart';
import 'vault_problem.dart';
import 'vault_problem_details.dart';
import 'welcome_screen.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'task_components.dart';
import 'vault_entry_transition.dart';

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

class ProductShell extends StatefulWidget {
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
  State<ProductShell> createState() => _ProductShellState();
}

class _ProductShellState extends State<ProductShell> {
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
  void didUpdateWidget(covariant ProductShell oldWidget) {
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
      confirmed = await showHazeDetailsSheet<bool>(
        context,
        title: 'Cancel remaining requests?',
        child: Builder(
          builder: (promptContext) {
            _remainingRoundPromptContext = promptContext;
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                const Text(
                  'The signed response already shown cannot be cancelled. Your wallet app will need to start this operation again.',
                ),
                const SizedBox(height: 16),
                HazeButton(
                  label: 'Keep signing',
                  onPressed: () => Navigator.of(promptContext).pop(false),
                ),
                HazeButton(
                  label: 'Cancel remaining requests',
                  kind: HazeButtonKind.destructive,
                  onPressed: () => Navigator.of(promptContext).pop(true),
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

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => PopScope(
      canPop: controller.stage == AppStage.welcome,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(_goBack());
      },
      child: switch (controller.stage) {
        AppStage.welcome when controller.section == AppSection.settings =>
          Scaffold(
            appBar: AppBar(
              title: const Text('Settings'),
              leading: IconButton(
                tooltip: 'Back',
                onPressed: controller.busy
                    ? null
                    : () => controller.selectSection(AppSection.home),
                icon: const Icon(Icons.arrow_back),
              ),
            ),
            body: SettingsScreen(
              controller: controller,
              connectionState: widget.connectionState,
            ),
          ),
        AppStage.loading ||
        AppStage.storageBlocked => StorageScreen(controller: controller),
        AppStage.welcome => WelcomeScreen(
          onCreate: () => _begin(RecoveryMode.create),
          onRestore: () => _begin(RecoveryMode.restore),
          notice: controller.retirementMessage,
          onSettings: () => controller.selectSection(AppSection.settings),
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
        ),
        AppStage.requestReview => SharedRequestScreen(
          controller: controller.requests,
          accountName: controller.accountDisplayName,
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
        AppStage.syntheticReview => VaultScreen(
          controller: controller.signer,
          cameraBuilder: widget.cameraBuilder,
          onExit: controller.closeSyntheticReview,
        ),
      },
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
      body: SafeArea(
        child: HazePage(
          child: HazeStatusPanel(
            centerContent: true,
            icon: loading || locked
                ? Icons.lock_outline
                : Icons.gpp_maybe_outlined,
            title: loading ? 'Opening your wallet…' : problem.title,
            message: loading
                ? 'Stay in this app while your phone checks access.'
                : problem.description,
            primary: loading
                ? const Center(child: CircularProgressIndicator())
                : const SizedBox.shrink(),
            secondary: loading
                ? null
                : Column(
                    children: [
                      HazeSettingsRow(
                        label: 'Settings',
                        onTap: controller.busy
                            ? null
                            : () =>
                                  controller.selectSection(AppSection.settings),
                      ),
                      if (controller.inventory?.recoveryEligible == true)
                        HazeSettingsRow(
                          label: 'View recovery words',
                          onTap: controller.canViewRecoveryWords
                              ? controller.openPhraseView
                              : null,
                        ),
                      if (problem.canInspect)
                        HazeSettingsRow(
                          label: locked
                              ? 'Trouble unlocking?'
                              : 'Review recovery steps',
                          onTap: controller.canOpenRecoveryGuide
                              ? () => controller.openRecoveryGuide(
                                  topic: locked
                                      ? RecoveryTopic.unlockHelp
                                      : RecoveryTopic.deviceFault,
                                )
                              : null,
                        ),
                    ],
                  ),
            supportDetails: loading
                ? null
                : VaultProblemDetails.content(problem),
          ),
        ),
      ),
      bottomNavigationBar: loading || problem.requiresRestart
          ? null
          : HazeActionDock(
              key: const ValueKey('storage-primary-action-dock'),
              child: HazeButton(
                label: problem.canInspect
                    ? locked
                          ? 'Unlock wallet'
                          : 'Check again'
                    : 'Review recovery steps',
                onPressed: problem.canInspect
                    ? controller.busy
                          ? null
                          : controller.inspectStorage
                    : controller.canOpenRecoveryGuide
                    ? controller.openRecoveryGuide
                    : null,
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
    appBar: hazeAppBar(
      context,
      leading: IconButton(
        tooltip: 'Back',
        onPressed: controller.goBack,
        icon: const Icon(Icons.arrow_back),
      ),
      title: const Text('Prepare this phone'),
    ),
    body: SafeArea(
      child: HazePage(
        child: ScrollAffordance(
          builder: (scroll) => ListView(
            controller: scroll,
            padding: const EdgeInsets.only(bottom: 32),
            children: [
              Text(
                'Set a screen lock',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              const Text(
                'Use this phone’s passcode, PIN, pattern or password.',
              ),
              const SizedBox(height: 24),
              Text(
                'Keep this phone offline',
                style: Theme.of(context).textTheme.titleMedium,
              ),
              const SizedBox(height: 8),
              _ConnectionChecklist(
                state: connectionState,
                showSettingsAction: true,
              ),
              const SizedBox(height: 24),
              const HazeDetailsRow(
                label: 'Details',
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Text('Install current OS updates'),
                    SizedBox(height: 8),
                    Text(
                      'Update before creating a vault, then return the phone offline.',
                    ),
                    SizedBox(height: 24),
                    Text('Prepare a private space'),
                    SizedBox(height: 8),
                    Text(
                      'Recovery words require a private room and a durable paper backup.',
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
    bottomNavigationBar: HazeActionDock(
      key: const ValueKey('preparation-primary-action-dock'),
      child: HazeButton(
        label: 'Check device protection',
        onPressed: controller.inspectProtection,
      ),
    ),
  );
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
    final mode = await showHazeDetailsSheet<RecoveryMode>(
      context,
      title: 'Other options',
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          HazeSettingsRow(
            label: 'Restore wallet',
            onTap: () => Navigator.of(context).pop(RecoveryMode.restore),
          ),
          HazeSettingsRow(
            label: 'Create with physical dice',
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
        const Text(
          'Use a dedicated phone, keep the OS current and turn off radios in system settings. These checks cannot prove that the phone is offline or uncompromised.',
        ),
        const SizedBox(height: 16),
        if (controller.signer.capability case final assessment?)
          _CapabilityReport(assessment: assessment, framed: false),
        const SizedBox(height: 16),
        HazeButton(
          label: 'Check protection again',
          kind: HazeButtonKind.secondary,
          onPressed: controller.busy ? null : controller.runCapabilityProbe,
        ),
        HazeButton(
          label: 'Open limited preview',
          kind: HazeButtonKind.secondary,
          onPressed: controller.busy
              ? null
              : () {
                  Navigator.of(context).pop();
                  controller.openLimitedShell();
                },
        ),
        const Text('The preview has no active wallet and cannot sign.'),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final capability = controller.signer.capability;
    final available = controller.recoveryProfiles.isNotEmpty;
    return Scaffold(
      appBar: hazeAppBar(
        context,
        leading: IconButton(
          tooltip: 'Back',
          onPressed: controller.goBack,
          icon: const Icon(Icons.arrow_back),
        ),
        title: const Text('Device protection'),
      ),
      body: SafeArea(
        child: HazePage(
          child: HazeShortStatusLayout(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                HazeStatusBlock(
                  icon: available
                      ? Icons.shield_outlined
                      : Icons.phonelink_lock_outlined,
                  title: capability == null
                      ? 'Device protection not checked'
                      : available
                      ? 'This phone can protect your wallet'
                      : 'This phone can’t protect a wallet yet',
                  body: capability == null
                      ? 'A supported screen lock is required to protect recovery words.'
                      : available
                      ? 'Your screen lock protects recovery words on this phone.'
                      : 'Set a screen lock, then check again. If protection stays unavailable, use another phone.',
                ),
                const SizedBox(height: 20),
                if (available) ...[
                  HazeScopeLine(
                    labels: [
                      capability?.platform == CapabilityPlatform.ios
                          ? 'Device passcode'
                          : 'Secure chip',
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
                HazeDetailsRow(label: 'Details', child: _details(context)),
                if (available && setupMode == RecoveryMode.create)
                  HazeSettingsRow(
                    label: 'Other options',
                    onTap: controller.canAttemptRecovery
                        ? () => _otherOptions(context)
                        : null,
                  ),
                if (controller.recoveryMessage case final message?) ...[
                  const SizedBox(height: 16),
                  Semantics(liveRegion: true, child: Text(message)),
                ],
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: HazeActionDock(
        key: const ValueKey('protection-primary-action-dock'),
        child: HazeButton(
          label: available
              ? setupMode == RecoveryMode.create
                    ? 'Create wallet'
                    : 'Restore wallet'
              : capability == null
              ? 'Check device protection'
              : 'Check protection again',
          onPressed: available
              ? controller.canAttemptRecovery
                    ? () => controller.launchRecovery(setupMode)
                    : null
              : controller.busy
              ? null
              : controller.runCapabilityProbe,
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
    final sections = <Widget>[
      HomeScreen(controller: controller, connectionState: connectionState),
      SettingsScreen(controller: controller, connectionState: connectionState),
    ];
    return Scaffold(
      appBar: controller.section == AppSection.home
          ? null
          : hazeAppBar(
              context,
              leading: IconButton(
                tooltip: 'Back',
                style: _settingsBackStyle(context, controller),
                onPressed: controller.busy || controller.accountNames.busy
                    ? null
                    : () => controller.selectSection(AppSection.home),
                icon: const Icon(Icons.arrow_back),
              ),
              title: const Text('Settings'),
            ),
      body: SafeArea(
        child: IndexedStack(
          index: controller.section.index,
          children: sections,
        ),
      ),
    );
  }
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.controller, this.connectionState});
  final AppController controller;
  final ConnectionStateController? connectionState;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final width = bounds.maxWidth
          .clamp(0, HazeSizing.contentWidth)
          .toDouble();
      final side = (bounds.maxWidth - width) / 2 + HazeSpacing.pageInset(width);
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(side, 12, side, 16),
            child: Row(
              children: [
                const Expanded(
                  child: Align(
                    alignment: AlignmentDirectional.centerStart,
                    child: FittedBox(
                      fit: BoxFit.scaleDown,
                      child: HazeLockup(),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'Settings',
                  onPressed: controller.busy
                      ? null
                      : () => controller.selectSection(AppSection.settings),
                  icon: const Icon(Icons.settings_outlined),
                ),
              ],
            ),
          ),
          Expanded(
            child: ScrollAffordance(
              builder: (scroll) => CustomScrollView(
                controller: scroll,
                slivers: [
                  SliverPadding(
                    padding: EdgeInsets.symmetric(horizontal: side),
                    sliver: SliverList.list(children: _content(context)),
                  ),
                  if (controller.hasLockedVault) const _HomeHorizon(),
                ],
              ),
            ),
          ),
          if (controller.hasLockedVault)
            HazeActionDock(
              key: const ValueKey('home-primary-action-dock'),
              child: HazeButton(
                label: 'Scan request',
                onPressed: controller.busy || !controller.hasViewingContext
                    ? null
                    : controller.openUnifiedScan,
              ),
            ),
        ],
      );
    },
  );

  List<Widget> _content(BuildContext context) => [
    Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (controller.hasLockedVault) ...[
          AccountAvatarImage(avatar: controller.accountAvatar, size: 36),
          const SizedBox(width: 12),
        ],
        Expanded(
          child: HazeScopeLine(
            labels: [
              controller.hasLockedVault
                  ? controller.homeAccountLabel.replaceAll(
                      'Account 0',
                      'Account\u00a00',
                    )
                  : 'No wallet',
              kSignerNetworkLabel,
              if (controller.hasLockedVault && controller.homeAccessUnavailable)
                'Access unavailable',
            ],
            cautionLabels: {
              if (kSignerNetwork == 'testnet') kSignerNetworkLabel,
              if (controller.homeAccessUnavailable) 'Access unavailable',
            },
          ),
        ),
      ],
    ),
    const SizedBox(height: 16),
    _ConnectionWarning(state: connectionState),
    if ((controller.unifiedScanFailureNotice?.message ??
            controller.recoveryMessage)
        case final message?) ...[
      Semantics(liveRegion: true, child: Text(message)),
      const SizedBox(height: 16),
    ],
    if (controller.unifiedScanFailureNotice case final notice?) ...[
      HazeDetailsRow(
        label: 'Details for support',
        child: Text('Code: ${notice.supportCode}'),
      ),
      const SizedBox(height: 16),
    ],
    if (controller.requests.hasUnconfirmedResponse) ...[
      Semantics(
        liveRegion: true,
        child: Text(controller.requests.unconfirmedResponseMessageForCurrent),
      ),
      const SizedBox(height: 16),
    ],
    if (controller.hasLockedVault) ...[
      if (controller.homeAccessUnavailable) ...[
        const HazeStatusBlock(
          icon: Icons.lock_outline,
          title: 'Check this wallet',
          body: 'Check this wallet before continuing.',
        ),
        HazeButton(
          label: 'Check wallet',
          kind: HazeButtonKind.secondary,
          onPressed: controller.busy ? null : controller.refreshInventory,
        ),
      ] else
        HazeSurface(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                controller.busy
                    ? 'Finish the current action'
                    : controller.connectionIntroductionPending
                    ? 'Connect your wallet app'
                    : 'Ready to sign',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              if (controller.busy ||
                  controller.connectionIntroductionPending) ...[
                const SizedBox(height: 8),
                Text(
                  controller.busy
                      ? 'Finish the current action on this phone before scanning or changing settings.'
                      : controller.setupMetadata?.origin ==
                            VaultSetupOrigin.restored
                      ? 'Connect Vizor Vault in your wallet app. If this account is already connected, scan a request right away.'
                      : 'Choose to connect Vizor Vault in your wallet app, then scan this phone’s account QR.',
                ),
              ],
            ],
          ),
        ),
      const SizedBox(height: 12),
      HazeSurface(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          children: [
            HazeSettingsRow(
              label: 'Connect a wallet app',
              onTap: controller.busy || !controller.hasViewingContext
                  ? null
                  : controller.openAccountReveal,
            ),
          ],
        ),
      ),
    ] else ...[
      Text(
        'No wallet on this phone',
        style: Theme.of(context).textTheme.headlineSmall,
      ),
      const SizedBox(height: 12),
      const Text(
        'Create a wallet or restore your recovery words to start signing.',
      ),
      const SizedBox(height: 16),
      HazeButton(
        label: 'Set up a wallet',
        onPressed: controller.busy ? null : controller.goBack,
      ),
    ],
  ];
}

/// Fills only the space Home's content leaves unused, so it never adds scroll
/// extent and never sits beneath a control or text.
class _HomeHorizon extends StatelessWidget {
  const _HomeHorizon();

  static const minimumHeight = 96.0;

  @override
  Widget build(BuildContext context) => SliverLayoutBuilder(
    builder: (context, constraints) {
      final remaining =
          constraints.viewportMainAxisExtent -
          constraints.precedingScrollExtent;
      if (!HazeHorizonBand.allowed(context) || remaining < minimumHeight) {
        return const SliverToBoxAdapter(child: SizedBox.shrink());
      }
      final height = remaining < HazeHorizonBand.maxHeight(context)
          ? remaining
          : HazeHorizonBand.maxHeight(context);
      return SliverFillRemaining(
        hasScrollBody: false,
        child: Align(
          alignment: Alignment.bottomCenter,
          child: HazeHorizonBand(height: height),
        ),
      );
    },
  );
}

class _ConnectionChecklist extends StatelessWidget {
  const _ConnectionChecklist({
    required this.state,
    this.showSettingsAction = false,
  });
  final ConnectionStateController? state;
  final bool showSettingsAction;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([state]),
    builder: (context, _) {
      final observation =
          state?.observation ??
          const ConnectionObservation.unknown(ConnectionSupport.staticOnly);
      if (observation.support != ConnectionSupport.observed) {
        return const Text(
          'Check Airplane Mode, Wi-Fi, Bluetooth, cellular, and NFC in Settings before signing.',
        );
      }
      String label(ConnectionSetting setting) => switch (setting) {
        ConnectionSetting.on => 'On',
        ConnectionSetting.off => 'Off',
        ConnectionSetting.unknown => 'Check manually',
      };
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          for (final row in [
            (
              'Airplane Mode',
              label(observation.airplaneMode),
              observation.airplaneMode == ConnectionSetting.off,
            ),
            (
              'Wi-Fi',
              label(observation.wifi),
              observation.wifi == ConnectionSetting.on,
            ),
            (
              'Bluetooth',
              label(observation.bluetooth),
              observation.bluetooth == ConnectionSetting.on,
            ),
            (
              'USB debugging',
              observation.usbDebugging == UsbDebuggingSetting.on
                  ? 'On'
                  : 'Check manually',
              observation.usbDebugging == UsbDebuggingSetting.on,
            ),
          ])
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 4),
              child: HazeFactRow(
                label: row.$1,
                value: row.$2,
                valueStyle: Theme.of(context).textTheme.bodyMedium,
                valueChild: row.$3
                    ? Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            Icons.warning_amber_outlined,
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
          const SizedBox(height: 8),
          const Text(
            'Cellular, NFC, and USB connections are not fully checked. Confirm them in system settings.',
          ),
          if (showSettingsAction && state != null) ...[
            HazeSettingsRow(
              label: 'Open connection settings',
              onTap: state!.openSettings,
            ),
            if (state?.settingsFailure case final failure?) Text(failure),
          ],
        ],
      );
    },
  );
}

class _ConnectionWarning extends StatelessWidget {
  const _ConnectionWarning({required this.state});
  final ConnectionStateController? state;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([state]),
    builder: (context, _) {
      final warning = state?.observation.warning;
      if (warning == null) return const SizedBox.shrink();
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Semantics(
            liveRegion: true,
            child: HazeNotice(tone: HazeNoticeTone.caution, title: warning),
          ),
          HazeSettingsRow(
            label: 'Open connection settings',
            onTap: state!.openSettings,
          ),
          if (state?.settingsFailure case final failure?) Text(failure),
          const SizedBox(height: 16),
        ],
      );
    },
  );
}

String _profileLabel(String? id) => switch (id) {
  'android-strongbox' => 'StrongBox',
  'android-tee' => 'trusted environment',
  'ios-keychain-device-passcode' => 'device-only Keychain',
  _ => 'unverified protection',
};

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
  bool _editingName = false;
  bool _editingAvatar = false;
  _SettingsVisuals? _idleVisuals;
  // Native commit can release networkBusy before the successor account
  // presentation has loaded. Keep that tail account-neutral as well.
  int? _networkPaintOriginEpoch;
  bool _successorPresentationObserved = false;
  late final Future<AppVersionMetadata?> _version = AppVersionService().read();
  AppController get controller => widget.controller;

  @override
  void initState() {
    super.initState();
    controller.addListener(_observeNetworkPaintStart);
    controller.accountNames.addListener(_observeSuccessorPresentation);
    controller.accountAvatars.addListener(_observeSuccessorPresentation);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(controller.qrAutoClose.load());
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
    _clearNetworkPaint();
    controller.addListener(_observeNetworkPaintStart);
    controller.accountNames.addListener(_observeSuccessorPresentation);
    controller.accountAvatars.addListener(_observeSuccessorPresentation);
  }

  @override
  void dispose() {
    controller.removeListener(_observeNetworkPaintStart);
    controller.accountNames.removeListener(_observeSuccessorPresentation);
    controller.accountAvatars.removeListener(_observeSuccessorPresentation);
    super.dispose();
  }

  void _observeNetworkPaintStart() {
    if (controller.networkBusy) {
      _networkPaintOriginEpoch ??= signerNetworkState.epoch;
    }
  }

  void _observeSuccessorPresentation() {
    final origin = _networkPaintOriginEpoch;
    if (origin != null &&
        signerNetworkState.epoch != origin &&
        (controller.accountNames.busy || controller.accountAvatars.loading)) {
      _successorPresentationObserved = true;
    }
  }

  Widget _qrAutoCloseSetting(BuildContext context) => Stack(
    children: [
      _qrAutoCloseControl(context),
      if (controller.qrAutoClose.changing)
        PositionedDirectional(
          end: 14,
          bottom: 14,
          child: Semantics(
            label: 'Changing QR setting',
            liveRegion: true,
            child: const SizedBox.square(
              dimension: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
          ),
        ),
    ],
  );

  Widget _qrAutoCloseControl(BuildContext context) {
    const title = 'Close QR screens automatically';
    const description = 'Applies to new QR exchanges.';
    final value = controller.qrAutoClose.enabled;
    final switchTheme = _switchPaint(
      context,
      preserve: controller.networkBusy && !controller.qrAutoClose.changing,
    );
    final onChanged =
        !controller.busy &&
            !controller.qrAutoClose.busy &&
            controller.qrAutoClose.available
        ? (bool enabled) => unawaited(controller.setQrAutoClose(enabled))
        : null;
    if (MediaQuery.textScalerOf(context).scale(16) <= 24) {
      return SwitchListTile.adaptive(
        key: const ValueKey('qr-auto-close-switch'),
        contentPadding: EdgeInsets.zero,
        title: Text(title, style: Theme.of(context).textTheme.bodyMedium),
        subtitle: Text(
          description,
          style: Theme.of(context).textTheme.bodySmall,
        ),
        value: value,
        onChanged: onChanged,
        thumbColor: switchTheme.thumbColor,
        trackColor: switchTheme.trackColor,
        trackOutlineColor: switchTheme.trackOutlineColor,
      );
    }
    // At large text the label owns the full row width. Reserving a trailing
    // switch beside it would split the word "automatically" mid-word.
    return Semantics(
      key: const ValueKey('qr-auto-close-switch'),
      container: true,
      label: '$title. $description',
      toggled: value,
      enabled: onChanged != null,
      onTap: onChanged == null ? null : () => onChanged(!value),
      child: ExcludeSemantics(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 12),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Text(title),
              const SizedBox(height: 8),
              const Text(description),
              Align(
                alignment: Alignment.centerRight,
                child: Switch.adaptive(
                  value: value,
                  onChanged: onChanged,
                  thumbColor: switchTheme.thumbColor,
                  trackColor: switchTheme.trackColor,
                  trackOutlineColor: switchTheme.trackOutlineColor,
                ),
              ),
            ],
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
          version != controller.accountAvatars.contextVersion ||
          !controller.accountAvatars.available) {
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

  Widget _group(BuildContext context, String? title, List<Widget> rows) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (title != null) ...[
              Text(title, style: Theme.of(context).textTheme.labelMedium),
              const SizedBox(height: 4),
            ],
            HazeSurface(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: rows,
              ),
            ),
          ],
        ),
      );

  void _showProtection(BuildContext context) {
    unawaited(
      showHazeDetailsSheet<void>(
        context,
        title: 'Protection details',
        child: ListenableBuilder(
          listenable: controller,
          builder: (context, _) => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (controller.inventory?.profile case final profile?)
                Text(
                  'Protected by ${_profileLabel(profile)}. Every protected action uses this phone’s screen lock.',
                ),
              const SizedBox(height: 16),
              const Text('Keep this phone’s OS current.'),
              if (widget.connectionState?.observation.support ==
                  ConnectionSupport.observed) ...[
                const SizedBox(height: 16),
                _ConnectionChecklist(state: widget.connectionState),
              ],
              if (controller.signer.capability case final assessment?) ...[
                const SizedBox(height: 16),
                _CapabilityReport(assessment: assessment, framed: false),
              ],
              const SizedBox(height: 16),
              const Text(
                'A passphrase wallet is not saved. Leaving or locking the app closes it; recovery needs both your recovery words and the exact passphrase.',
              ),
              const SizedBox(height: 16),
              HazeButton(
                label: 'Check device protection',
                kind: HazeButtonKind.secondary,
                onPressed: controller.busy
                    ? null
                    : controller.runCapabilityProbe,
              ),
            ],
          ),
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
    final switchPaint = _switchPaint(
      context,
      preserve: controller.qrAutoClose.changing && !controller.networkBusy,
    );
    return _buildPage(
      context,
      visuals,
      switchPaint,
      networkPaintPending: networkPaintPending,
    );
  }

  bool _networkPaintPending() {
    if (controller.networkBusy) {
      _networkPaintOriginEpoch ??= signerNetworkState.epoch;
      return true;
    }
    final origin = _networkPaintOriginEpoch;
    if (origin == null) return false;
    if (signerNetworkState.epoch == origin) {
      _clearNetworkPaint();
      return false;
    }
    final presentationLoading =
        controller.accountNames.busy || controller.accountAvatars.loading;
    if (presentationLoading) {
      _successorPresentationObserved = true;
      return true;
    }
    if (_successorPresentationObserved ||
        (controller.accountNameAvailable &&
            (controller.accountAvatars.available ||
                !controller.accountAvatars.allowed))) {
      _clearNetworkPaint();
      return false;
    }
    return true;
  }

  void _clearNetworkPaint() {
    _networkPaintOriginEpoch = null;
    _successorPresentationObserved = false;
  }

  Widget _buildPage(
    BuildContext context,
    _SettingsVisuals visuals,
    SwitchThemeData switchPaint, {
    required bool networkPaintPending,
  }) => HazePage(
    child: ScrollAffordance(
      builder: (scroll) => ListView(
        controller: scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          _group(context, 'Account', [
            HazeSettingsRow(
              label: 'Name',
              value: networkPaintPending ? '—' : visuals.name,
              showChevron: visuals.nameAction,
              onTap:
                  controller.busy ||
                      controller.accountNames.busy ||
                      controller.hasPassphraseWallet ||
                      !controller.hasLockedVault
                  ? null
                  : _editName,
            ),
            HazeSettingsRow(
              key: const ValueKey('account-avatar-setting'),
              label: 'Profile image',
              value: networkPaintPending
                  ? '—'
                  : !controller.accountAvatars.allowed
                  ? controller.hasPassphraseWallet
                        ? 'Default'
                        : controller.hasLockedVault
                        ? 'Unavailable'
                        : 'No wallet'
                  : controller.accountAvatars.available
                  ? controller.accountAvatar?.label ?? 'Default'
                  : controller.accountAvatars.loading
                  ? 'Loading…'
                  : 'Image unavailable. Tap to retry.',
              trailing: networkPaintPending
                  ? const SizedBox.square(dimension: 36)
                  : AccountAvatarImage(
                      avatar: controller.accountAvatar,
                      size: 36,
                    ),
              showChevron: visuals.avatarAction,
              onTap: controller.canEditAccountAvatar ? _editAvatar : null,
            ),
            SwitchListTile.adaptive(
              key: const ValueKey('testnet-switch'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Testnet'),
              subtitle: visuals.hasVault
                  ? null
                  : const Text('Create or restore your wallet first.'),
              value: kSignerNetwork == 'testnet',
              thumbColor: switchPaint.thumbColor,
              trackColor: switchPaint.trackColor,
              trackOutlineColor: switchPaint.trackOutlineColor,
              onChanged: controller.canSwitchNetwork
                  ? (value) => unawaited(controller.switchNetwork(value))
                  : null,
            ),
            if (controller.networkMessage case final message?)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(message),
              ),
            if (controller.networkFailure case final failure?)
              HazeSettingsRow(
                label: 'Details for support',
                onTap: () => unawaited(
                  showHazeDetailsSheet<void>(
                    context,
                    title: 'Network switch',
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text('${controller.networkTargetLabel} network'),
                        const SizedBox(height: 12),
                        Text('Vault error: ${failure.code}'),
                        if (failure.diagnostic case final diagnostic?)
                          Text(
                            'Diagnostic: ${diagnostic.phase} / ${diagnostic.reason}',
                          ),
                      ],
                    ),
                  ),
                ),
              ),
          ]),
          if (AppAppearanceScope.maybeOf(context) case final appearance?)
            _group(context, 'Appearance', [
              HazeSettingsRow(
                label: 'Theme',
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
          _group(context, 'Protection', [
            HazeSettingsRow(
              label: 'Protected by',
              value: switch (controller.inventory?.profile) {
                'android-strongbox' || 'android-tee' => 'Secure chip',
                'ios-keychain-device-passcode' => 'Device passcode',
                _ => 'Not set up',
              },
              onTap: () => _showProtection(context),
            ),
            _qrAutoCloseSetting(context),
            if (controller.qrAutoClose.message case final message?)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Text(
                  message == 'Unlock your phone to turn automatic closing off.'
                      ? 'Use your screen lock to turn automatic closing off.'
                      : message,
                ),
              ),
            if (controller.qrAutoClose.retryRequired)
              HazeSettingsRow(
                label: 'Check setting again',
                onTap: controller.busy
                    ? null
                    : () => unawaited(controller.qrAutoClose.load()),
              ),
          ]),
          if (visuals.hasVault) ...[
            _group(context, null, [
              HazeSettingsRow(
                label: 'View recovery words',
                showChevron: visuals.wordsAction,
                onTap:
                    controller.canViewRecoveryWords &&
                        !controller.accountNames.busy
                    ? controller.openPhraseView
                    : null,
              ),
            ]),
            _group(context, null, [
              HazeSettingsRow(
                label: visuals.passphraseSelected
                    ? 'Close passphrase wallet'
                    : 'Open a passphrase wallet',
                showChevron: visuals.passphraseAction,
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
            ]),
            if (controller.passphraseMessage case final message?)
              Padding(
                padding: const EdgeInsets.only(bottom: 16),
                child: Text(message),
              ),
          ],
          _group(context, null, [
            FutureBuilder<AppVersionMetadata?>(
              future: _version,
              builder: (context, snapshot) => HazeSettingsRow(
                label: 'Version',
                value: snapshot.connectionState == ConnectionState.done
                    ? snapshot.data?.label ?? 'Unavailable'
                    : 'Loading…',
              ),
            ),
          ]),
          if (visuals.retirementVisible)
            _group(context, 'Danger', [
              HazeSettingsRow(
                label: 'Remove wallet from this phone',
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
  );

  SwitchThemeData _switchPaint(BuildContext context, {required bool preserve}) {
    final theme = SwitchTheme.of(context);
    if (!preserve) return theme;
    return theme.copyWith(
      thumbColor: _steadyPendingColor(theme.thumbColor),
      trackColor: _steadyPendingColor(theme.trackColor),
      trackOutlineColor: _steadyPendingColor(theme.trackOutlineColor),
    );
  }
}

/// Public paint only. Every callback still uses the current admission guards.
final class _SettingsVisuals {
  _SettingsVisuals(AppController controller)
    : hasVault = controller.hasLockedVault,
      passphraseSelected = controller.hasPassphraseWallet,
      nameAction =
          !controller.busy &&
          !controller.accountNames.busy &&
          !controller.hasPassphraseWallet &&
          controller.hasLockedVault,
      avatarAction = controller.canEditAccountAvatar,
      wordsAction =
          controller.canViewRecoveryWords && !controller.accountNames.busy,
      passphraseAction =
          controller.canManagePassphraseWallet && !controller.accountNames.busy,
      retirementVisible = controller.canOpenRetirement,
      retirementAction =
          controller.canOpenRetirement && !controller.accountNames.busy,
      name = controller.hasPassphraseWallet
          ? controller.accountDisplayName.signingLabel
          : controller.accountNames.busy
          ? 'Loading…'
          : controller.accountNameAvailable
          ? controller.accountDisplayName.customLabel ?? 'Account 0'
          : controller.settingsAccountNameLabel ??
                (controller.hasLockedVault
                    ? 'Couldn’t load. Tap to retry.'
                    : 'No wallet');

  final bool hasVault,
      passphraseSelected,
      nameAction,
      avatarAction,
      wordsAction,
      passphraseAction,
      retirementVisible,
      retirementAction;
  final String name;
}

class _CapabilityReport extends StatelessWidget {
  const _CapabilityReport({required this.assessment, this.framed = true});

  final CapabilityAssessment assessment;

  /// False inside a surface that already groups the report.
  final bool framed;

  @override
  Widget build(BuildContext context) {
    final report = _content(context);
    return framed ? HazeSurface(child: report) : report;
  }

  Widget _content(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          const Icon(Icons.phonelink_lock_outlined, size: 20),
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
            ? 'Physically checked'
            : 'Checked by the app',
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
              'Reported level: ${level.replaceAll('_', ' ')} · hardware authentication: ${profile.hardwareAuthentication == true ? 'yes' : 'no'}',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: context.secondaryText),
            ),
          ],
          const SizedBox(height: 14),
        ],
      ],
      for (final detail in assessment.details) ...[
        Text('• $detail', style: Theme.of(context).textTheme.bodySmall),
        const SizedBox(height: 6),
      ],
    ],
  );
}
