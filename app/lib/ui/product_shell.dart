import 'dart:async';

import 'package:flutter/material.dart';

import '../data/capability.dart';
import '../data/app_version_service.dart';
import '../data/recovery_service.dart';
import '../data/signer_network.dart';
import '../data/setup_metadata_service.dart';
import 'account_screen.dart';
import 'account_name_editor.dart';
import 'action_dock.dart';
import 'address_screen.dart';
import 'app_controller.dart';
import 'app_theme.dart';
import 'qr_camera.dart';
import 'shared_request_screen.dart';
import 'phrase_screen.dart';
import 'seal_screen.dart';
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

class ProductShell extends StatefulWidget {
  const ProductShell({super.key, required this.controller, this.cameraBuilder});

  final AppController controller;
  final CameraBuilder? cameraBuilder;

  @override
  State<ProductShell> createState() => _ProductShellState();
}

class _ProductShellState extends State<ProductShell> {
  RecoveryMode _setupMode = RecoveryMode.create;
  late int _seenSetupSerial;
  int _entrySerial = 0;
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
    if (controller.stage == AppStage.shell &&
        controller.section != AppSection.home) {
      if (controller.accountNames.busy) return;
      FocusManager.instance.primaryFocus?.unfocus();
      controller.selectSection(AppSection.home);
      return;
    }
    await controller.goBack();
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
        AppStage.loading ||
        AppStage.storageBlocked => StorageScreen(controller: controller),
        AppStage.welcome => WelcomeScreen(
          onCreate: () => _begin(RecoveryMode.create),
          onRestore: () => _begin(RecoveryMode.restore),
          notice: controller.retirementMessage,
        ),
        AppStage.checklist => PreparationScreen(controller: controller),
        AppStage.protection => ProtectionScreen(
          controller: controller,
          setupMode: _setupMode,
        ),
        AppStage.accountReveal => AccountScreen(controller: controller),
        AppStage.phraseView => PhraseScreen(controller: controller),
        AppStage.recoveryGuide => RecoveryGuide(controller: controller),
        AppStage.retirement => RetirementScreen(controller: controller),
        AppStage.shell => VaultEntryTransition(
          completionSerial: _entrySerial,
          child: MainShell(controller: controller),
        ),
        AppStage.requestReview => SharedRequestScreen(
          controller: controller.requests,
          accountName: controller.accountDisplayName,
          cameraBuilder: widget.cameraBuilder,
          onExit: controller.closeRequestReview,
          onResponseDone: controller.hideRequestResponse,
        ),
        AppStage.addressCheck => AddressScreen(
          controller: controller.addresses,
          cameraBuilder: widget.cameraBuilder,
          onExit: controller.closeAddressCheck,
        ),
        AppStage.syntheticReview => SealScreen(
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
    final loading =
        controller.stage == AppStage.loading || controller.inventoryBusy;
    final problem = controller.storageProblem;
    final locked = problem.kind == VaultProblemKind.authenticationRequired;
    return Scaffold(
      body: SafeArea(
        child: HazePage(
          child: Center(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    loading ||
                            problem.kind ==
                                VaultProblemKind.authenticationRequired
                        ? Icons.lock_outline
                        : Icons.gpp_maybe_outlined,
                    size: 36,
                  ),
                  const SizedBox(height: 24),
                  Text(
                    loading ? 'Checking vault storage' : problem.title,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
                  if (!loading &&
                      controller.inventory?.recoveryEligible == true) ...[
                    const SizedBox(height: 16),
                    const Text(
                      'Recovery words remain protected by device authentication. Viewing them does not change the stored network or enable signing.',
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: controller.canViewRecoveryWords
                          ? controller.openPhraseView
                          : null,
                      icon: const Icon(Icons.key_outlined),
                      label: const Text('View recovery words'),
                    ),
                  ],
                  const SizedBox(height: 12),
                  Text(
                    loading
                        ? 'Inspecting this phone’s stored vault metadata.'
                        : problem.description,
                    style: Theme.of(context).textTheme.bodyLarge,
                  ),
                  const SizedBox(height: 24),
                  if (loading)
                    const CircularProgressIndicator()
                  else ...[
                    if (problem.canInspect)
                      OutlinedButton(
                        onPressed: controller.canOpenRecoveryGuide
                            ? () => controller.openRecoveryGuide(
                                topic: locked
                                    ? RecoveryTopic.unlockHelp
                                    : RecoveryTopic.deviceFault,
                              )
                            : null,
                        child: Text(
                          locked
                              ? 'Trouble unlocking?'
                              : 'Review recovery steps',
                        ),
                      ),
                    if (!locked && controller.canOpenRetirement) ...[
                      const SizedBox(height: 24),
                      _RemoveWalletButton(onPressed: controller.openRetirement),
                    ],
                  ],
                  if (!loading) VaultProblemDetails(problem: problem),
                ],
              ),
            ),
          ),
        ),
      ),
      bottomNavigationBar: loading
          ? null
          : HazeActionDock(
              key: const ValueKey('storage-primary-action-dock'),
              child: problem.canInspect
                  ? FilledButton(
                      onPressed: controller.busy
                          ? null
                          : controller.inspectStorage,
                      child: Text(
                        problem.kind == VaultProblemKind.authenticationRequired
                            ? 'Unlock vault'
                            : 'Inspect storage again',
                      ),
                    )
                  : FilledButton(
                      onPressed: controller.canOpenRecoveryGuide
                          ? controller.openRecoveryGuide
                          : null,
                      child: const Text('Review recovery steps'),
                    ),
            ),
    );
  }
}

class PreparationScreen extends StatefulWidget {
  const PreparationScreen({super.key, required this.controller});

  final AppController controller;

  @override
  State<PreparationScreen> createState() => _PreparationScreenState();
}

class _PreparationScreenState extends State<PreparationScreen> {
  final _focusNodes = List.generate(4, (_) => FocusNode());

  static const items = <(String, String)>[
    (
      'Use a dedicated phone',
      'Keep this signer separate from the phone you use every day.',
    ),
    (
      'Install current OS updates',
      'Update before creating a vault, then return the phone offline.',
    ),
    (
      'Turn off radios',
      'Disable Wi-Fi, Bluetooth, cellular service, and NFC in system settings.',
    ),
    (
      'Prepare a private space',
      'Recovery words require a private room and a durable paper backup.',
    ),
  ];

  void _submit() {
    widget.controller.inspectProtection();
    final errorIndex = widget.controller.preparationErrorIndex;
    if (errorIndex != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _focusNodes[errorIndex].requestFocus();
      });
    }
  }

  @override
  void dispose() {
    for (final node in _focusNodes) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: hazeAppBar(
      context,
      leading: IconButton(
        tooltip: 'Back',
        onPressed: widget.controller.goBack,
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
                'Complete these steps before this phone stores recovery words. They reduce exposure, but do not prove the phone is air-gapped.',
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              const SizedBox(height: 24),
              for (var index = 0; index < items.length; index++)
                _ChecklistRow(
                  title: items[index].$1,
                  detail: items[index].$2,
                  value: widget.controller.isPreparationChecked(index),
                  focusNode: _focusNodes[index],
                  showError: widget.controller.preparationErrorIndex == index,
                  onChanged: (value) => widget.controller.setPreparationItem(
                    index,
                    checked: value ?? false,
                  ),
                ),
            ],
          ),
        ),
      ),
    ),
    bottomNavigationBar: HazeActionDock(
      key: const ValueKey('preparation-primary-action-dock'),
      child: FilledButton(
        onPressed: _submit,
        child: const Text('Check device protection'),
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

  @override
  Widget build(BuildContext context) {
    final signer = controller.signer;
    final capability = signer.capability;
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
          child: ScrollAffordance(
            builder: (scroll) => ListView(
              controller: scroll,
              padding: const EdgeInsets.only(bottom: 32),
              children: [
                _StatusLead(
                  icon: capability == null
                      ? Icons.shield_outlined
                      : Icons.gpp_maybe_outlined,
                  eyebrow: 'Protection status',
                  title:
                      capability?.observationTitle ??
                      'Check this phone before continuing',
                  body: capability?.custodyMessage ?? 'Check whether this phone can protect your wallet with its screen lock.',
                ),
                const SizedBox(height: 28),
                if (capability case final result?) ...[
                  if (controller.recoveryProfiles.isEmpty)
                    const _UnavailableNotice(
                      title: 'Required protection unavailable',
                      body: 'Check protection again. If it stays unavailable, use another phone.',
                    )
                  else
                    _RecoveryControls(controller: controller),
                  const SizedBox(height: 28),
                  _ProtectionOptions(
                    controller: controller,
                    setupMode: setupMode,
                    assessment: result,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
      bottomNavigationBar: HazeActionDock(
        key: const ValueKey('protection-primary-action-dock'),
        child: capability == null
            ? FilledButton(
                onPressed: controller.busy
                    ? null
                    : controller.runCapabilityProbe,
                child: controller.busy
                    ? const Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          SizedBox.square(
                            dimension: 18,
                            child: CircularProgressIndicator(strokeWidth: 2),
                          ),
                          SizedBox(width: 12),
                          Flexible(child: Text('Inspect protection')),
                        ],
                      )
                    : const Text('Inspect protection'),
              )
            : controller.recoveryProfiles.isNotEmpty
            ? FilledButton(
                onPressed: controller.canAttemptRecovery
                    ? () => controller.launchRecovery(setupMode)
                    : null,
                child: Text(
                  setupMode == RecoveryMode.create
                      ? 'Create wallet'
                      : 'Restore wallet',
                ),
              )
            : FilledButton(
                onPressed: controller.busy ? null : controller.openLimitedShell,
                child: const Text('Open limited preview'),
              ),
      ),
    );
  }
}

class _RecoveryControls extends StatelessWidget {
  const _RecoveryControls({required this.controller});
  final AppController controller;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text('Protection method', style: Theme.of(context).textTheme.titleMedium),
      const SizedBox(height: 12),
      Text(controller.selectedProfile?.label ?? 'Checking protection…'),
      const SizedBox(height: 12),
      Text(
        'The app checks this phone’s protected storage again before saving the wallet.',
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: context.secondaryText),
      ),
      if (controller.recoveryMessage case final message?) ...[
        const SizedBox(height: 16),
        Text(message, style: Theme.of(context).textTheme.bodyMedium),
      ],
    ],
  );
}

/// Every secondary protection action as one grouped list, so the docked
/// create or restore action reads as the single next step.
class _ProtectionOptions extends StatelessWidget {
  const _ProtectionOptions({
    required this.controller,
    required this.setupMode,
    required this.assessment,
  });

  final AppController controller;
  final RecoveryMode setupMode;
  final CapabilityAssessment assessment;

  static const _previewCaption =
      'The preview contains no active vault and cannot sign.';

  @override
  Widget build(BuildContext context) {
    final hasProfiles = controller.recoveryProfiles.isNotEmpty;
    final rows = <Widget>[
      if (hasProfiles && setupMode == RecoveryMode.create)
        _ActionRow(
          title: 'Use a recovery phrase instead',
          minTileHeight: 48,
          verticalPadding: 4,
          onTap: controller.canAttemptRecovery
              ? () => controller.launchRecovery(RecoveryMode.restore)
              : null,
        ),
      if (hasProfiles && setupMode == RecoveryMode.create)
        _ActionRow(
          icon: Icons.casino_outlined,
          title: 'Create with physical dice',
          detail: 'Add rolls from your own six-sided die.',
          minTileHeight: 48,
          verticalPadding: 4,
          onTap: controller.canAttemptRecovery
              ? () => controller.launchRecovery(RecoveryMode.createDice)
              : null,
        ),
      _ActionRow(
        title: 'Check protection again',
        trailingIcon: Icons.refresh,
        minTileHeight: 48,
        verticalPadding: 4,
        onTap: controller.busy ? null : controller.runCapabilityProbe,
      ),
      if (hasProfiles)
        _ActionRow(
          title: 'Open limited preview',
          detail: _previewCaption,
          minTileHeight: 48,
          verticalPadding: 4,
          onTap: controller.busy ? null : controller.openLimitedShell,
        ),
      _ObservationRow(assessment: assessment),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Other options', style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: 10),
        HazeSurface(
          padding: const EdgeInsets.symmetric(horizontal: 16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              for (final (index, row) in rows.indexed) ...[
                if (index > 0) const Divider(height: 1),
                row,
              ],
            ],
          ),
        ),
        // Without a protection profile the preview is the docked action; its
        // limit stays stated next to the group.
        if (!hasProfiles) ...[
          const SizedBox(height: 10),
          Text(
            _previewCaption,
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: context.secondaryText),
          ),
        ],
      ],
    );
  }
}

/// The device observation as an expandable row of the options group.
class _ObservationRow extends StatelessWidget {
  const _ObservationRow({required this.assessment});

  final CapabilityAssessment assessment;

  @override
  Widget build(BuildContext context) {
    final tile = ExpansionTile(
      tilePadding: const EdgeInsets.symmetric(vertical: 4),
      minTileHeight: 48,
      shape: const Border(),
      collapsedShape: const Border(),
      expandedAlignment: AlignmentDirectional.centerStart,
      expandedCrossAxisAlignment: CrossAxisAlignment.start,
      childrenPadding: const EdgeInsets.only(bottom: 16),
      title: Text(
        'Device observation',
        style: Theme.of(context).textTheme.titleMedium,
      ),
      children: [_CapabilityReport(assessment: assessment, framed: false)],
    );
    if (!_ActionRow.largeText(context)) return tile;
    // Match the action rows: the expand mark stays on the title's first line.
    return ListTileTheme.merge(
      titleAlignment: ListTileTitleAlignment.top,
      child: tile,
    );
  }
}

class MainShell extends StatelessWidget {
  const MainShell({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final sections = <Widget>[
      HomeScreen(controller: controller),
      SettingsScreen(controller: controller),
    ];
    return Scaffold(
      appBar: controller.section == AppSection.home
          ? null
          : hazeAppBar(
              context,
              leading: IconButton(
                tooltip: 'Back',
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
  const HomeScreen({super.key, required this.controller});
  final AppController controller;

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
                    : controller.openRequestReview,
              ),
            ),
        ],
      );
    },
  );

  List<Widget> _content(BuildContext context) => [
    HazeScopeLine(
      labels: [
        controller.hasLockedVault
            ? controller.homeAccountLabel.replaceAll(
                'Account 0',
                'Account\u00a00',
              )
            : 'No wallet',
        kSignerNetworkLabel,
        if (controller.hasLockedVault)
          controller.hasViewingContext
              ? 'Viewing access'
              : 'Access unavailable',
      ],
      cautionLabels: {
        if (kSignerNetwork == 'testnet') kSignerNetworkLabel,
        if (controller.hasLockedVault && !controller.hasViewingContext)
          'Access unavailable',
      },
    ),
    const SizedBox(height: 16),
    if (controller.recoveryMessage case final message?) ...[
      Semantics(liveRegion: true, child: Text(message)),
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
      if (!controller.hasViewingContext) ...[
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
                controller.connectionIntroductionPending
                    ? 'Connect your wallet app'
                    : 'Ready to sign',
                style: Theme.of(context).textTheme.headlineSmall,
              ),
              const SizedBox(height: 8),
              Text(
                controller.connectionIntroductionPending
                    ? controller.setupMetadata?.origin ==
                              VaultSetupOrigin.restored
                          ? 'Connect Vizor Vault in your wallet app. If this account is already connected, scan a request right away.'
                          : 'Choose to connect Vizor Vault in your wallet app, then scan this phone’s account QR.'
                    : 'Start a payment in your wallet app, then scan its QR here.',
              ),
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
            const Divider(height: 1),
            HazeSettingsRow(
              label: 'Check receive address',
              onTap: controller.busy || !controller.hasViewingContext
                  ? null
                  : controller.openAddressCheck,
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

class _DeviceChecklist extends StatelessWidget {
  const _DeviceChecklist();

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(Icons.check_circle_outline, size: 18, color: context.secondaryText),
      const SizedBox(width: 9),
      Expanded(
        child: Text(
          'Keep the OS current and confirm the phone stays offline in system settings. This app cannot verify either condition.',
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: context.secondaryText),
        ),
      ),
    ],
  );
}

String _profileLabel(String? id) => switch (id) {
  'android-strongbox' => 'StrongBox',
  'android-tee' => 'trusted environment',
  'ios-keychain-device-passcode' => 'device-only Keychain',
  _ => 'unverified protection',
};

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key, required this.controller});
  final AppController controller;
  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  bool _editingName = false;
  late final Future<AppVersionMetadata?> _version = AppVersionService().read();
  AppController get controller => widget.controller;

  Future<void> _editName() async {
    if (!controller.accountNameAvailable) {
      await controller.refreshAccountName();
    }
    if (!mounted ||
        controller.busy ||
        controller.accountNames.busy ||
        !controller.accountNameAvailable ||
        !controller.hasViewingContext ||
        controller.hasPassphraseWallet ||
        controller.stage != AppStage.shell ||
        controller.section != AppSection.settings) {
      return;
    }
    setState(() => _editingName = true);
  }

  Future<void> _finishName(bool saved) async {
    if (saved && !controller.accountNameAvailable) {
      await controller.refreshAccountName();
    }
    if (!mounted) return;
    FocusScope.of(context).unfocus();
    setState(() => _editingName = false);
  }

  Widget _group(BuildContext context, String title, List<Widget> rows) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(title, style: Theme.of(context).textTheme.labelMedium),
            const SizedBox(height: 4),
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
              const _DeviceChecklist(),
              const SizedBox(height: 16),
              const Text(
                'This app exchanges wallet data through QR codes. Check Wi-Fi, Bluetooth and mobile data in system settings; this app cannot verify their state.',
              ),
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
  Widget build(BuildContext context) => HazePage(
    child: ScrollAffordance(
      builder: (scroll) => ListView(
        controller: scroll,
        keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
        children: [
          _group(context, 'Account', [
            if (_editingName &&
                controller.hasLockedVault &&
                controller.hasViewingContext &&
                !controller.hasPassphraseWallet)
              AccountNameEditor(
                controller: controller.accountNames,
                onFinished: _finishName,
              )
            else
              HazeSettingsRow(
                label: 'Name',
                value: controller.hasPassphraseWallet
                    ? controller.accountDisplayName.signingLabel
                    : controller.accountNames.busy
                    ? 'Loading…'
                    : controller.accountNameAvailable
                    ? controller.accountDisplayName.customLabel ?? 'Account 0'
                    : controller.hasLockedVault
                    ? 'Couldn’t load. Tap to retry.'
                    : 'No wallet',
                onTap:
                    controller.busy ||
                        controller.accountNames.busy ||
                        controller.hasPassphraseWallet ||
                        !controller.hasLockedVault
                    ? null
                    : _editName,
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
          ]),
          if (controller.hasLockedVault) ...[
            _group(context, 'Recovery backup', [
              HazeSettingsRow(
                label: 'View recovery words',
                onTap:
                    controller.canViewRecoveryWords &&
                        !controller.accountNames.busy
                    ? controller.openPhraseView
                    : null,
              ),
            ]),
            _group(context, 'Passphrase wallet', [
              HazeSettingsRow(
                label: controller.hasPassphraseWallet
                    ? 'Close passphrase wallet'
                    : 'Open a passphrase wallet',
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
          _group(context, 'About', [
            const HazeSettingsRow(label: 'Network', value: kSignerNetworkLabel),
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
          if (controller.canOpenRetirement)
            _group(context, 'Danger', [
              HazeSettingsRow(
                label: 'Remove wallet from this phone',
                destructive: true,
                onTap: controller.accountNames.busy
                    ? null
                    : controller.openRetirement,
              ),
            ]),
        ],
      ),
    ),
  );
}

class _ChecklistRow extends StatelessWidget {
  const _ChecklistRow({
    required this.title,
    required this.detail,
    required this.value,
    required this.focusNode,
    required this.showError,
    required this.onChanged,
  });

  final String title;
  final String detail;
  final bool value;
  final FocusNode focusNode;
  final bool showError;
  final ValueChanged<bool?> onChanged;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      CheckboxListTile(
        value: value,
        onChanged: onChanged,
        focusNode: focusNode,
        isError: showError,
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        title: Text(title, style: Theme.of(context).textTheme.titleMedium),
        subtitle: Padding(
          padding: const EdgeInsets.only(top: 5),
          child: Text(detail),
        ),
      ),
      if (showError)
        Padding(
          padding: const EdgeInsets.only(left: 56, bottom: 8),
          child: Text(
            'Confirm this preparation step to continue.',
            style: Theme.of(context).textTheme.bodySmall
                ?.copyWith(color: Theme.of(context).colorScheme.error),
          ),
        ),
    ],
  );
}

class _StatusLead extends StatelessWidget {
  const _StatusLead({
    required this.icon,
    required this.eyebrow,
    required this.title,
    required this.body,
  });

  final IconData icon;
  final String eyebrow;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      // The same bordered tile as TaskHeading: this is a task page, not a
      // fault status.
      Container(
        key: const ValueKey('protection-heading-mark'),
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          border: Border.all(color: Theme.of(context).colorScheme.outline),
          borderRadius: BorderRadius.circular(HazeRadii.control),
        ),
        child: Icon(icon, size: 22, color: context.secondaryText),
      ),
      const SizedBox(height: 24),
      Text(eyebrow, style: Theme.of(context).textTheme.labelMedium),
      const SizedBox(height: 8),
      Text(title, style: Theme.of(context).textTheme.headlineMedium),
      const SizedBox(height: 12),
      Text(body, style: Theme.of(context).textTheme.bodyLarge),
    ],
  );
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
            : 'Software observation',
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

class _UnavailableNotice extends StatelessWidget {
  const _UnavailableNotice({required this.title, required this.body});

  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      border: Border(left: BorderSide(color: context.warningMark, width: 3)),
    ),
    child: Padding(
      padding: const EdgeInsets.fromLTRB(14, 3, 0, 3),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title, style: Theme.of(context).textTheme.titleMedium),
          const SizedBox(height: 6),
          Text(body),
        ],
      ),
    ),
  );
}

class _ActionRow extends StatelessWidget {
  const _ActionRow({
    required this.title,
    required this.onTap,
    this.icon,
    this.detail,
    this.trailingIcon = Icons.chevron_right,
    this.minTileHeight = 72,
    this.verticalPadding = 12,
  });

  final IconData? icon;
  final String title;
  final String? detail;
  final IconData trailingIcon;
  final double minTileHeight;
  final double verticalPadding;
  final VoidCallback? onTap;

  /// The large-text threshold shared with fact rows and the account line.
  static bool largeText(BuildContext context) =>
      MediaQuery.textScalerOf(context).scale(14) >= 21;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final titleStyle = text.titleMedium!;
    final large = largeText(context);
    Widget trailing = Icon(trailingIcon, size: HazeSizing.icon);
    if (large) {
      // Rows wrap at large text: the leading glyph yields its width to the
      // title, and the trailing mark centres on the title's first line.
      final firstLine =
          MediaQuery.textScalerOf(context).scale(titleStyle.fontSize!) *
          titleStyle.height!;
      final top = (firstLine - HazeSizing.icon) / 2;
      trailing = Padding(
        padding: EdgeInsets.only(top: top > 0 ? top : 0),
        child: trailing,
      );
    }
    return ListTile(
      contentPadding: EdgeInsets.symmetric(vertical: verticalPadding),
      minTileHeight: minTileHeight,
      titleAlignment: large ? ListTileTitleAlignment.top : null,
      leading: icon == null || large ? null : Icon(icon),
      title: Text(title, style: titleStyle),
      subtitle: detail == null
          ? null
          : Text(
              detail!,
              style: text.bodyMedium?.copyWith(color: context.secondaryText),
            ),
      trailing: trailing,
      enabled: onTap != null,
      onTap: onTap,
    );
  }
}

/// A quiet destructive entry whose label aligns with the page inset.
class _RemoveWalletButton extends StatelessWidget {
  const _RemoveWalletButton({required this.onPressed});

  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onPressed,
    style: TextButton.styleFrom(
      padding: EdgeInsets.zero,
      minimumSize: const Size(48, 48),
      alignment: AlignmentDirectional.centerStart,
    ),
    child: const Text('Remove wallet from this phone'),
  );
}
