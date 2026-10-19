import 'dart:async';

import 'package:flutter/material.dart';

import '../data/capability.dart';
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
import 'shared_request_controller.dart';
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
import 'task_heading.dart';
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
      controller.selectSection(_parentSection(controller.section));
      return;
    }
    await controller.goBack();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder:
        (context, _) => PopScope(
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
                      onPressed:
                          controller.canViewRecoveryWords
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
                        onPressed:
                            controller.canOpenRecoveryGuide
                                ? () => controller.openRecoveryGuide(
                                  topic:
                                      locked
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
      bottomNavigationBar:
          loading
              ? null
              : HazeActionDock(
                key: const ValueKey('storage-primary-action-dock'),
                child:
                    problem.canInspect
                        ? FilledButton(
                          onPressed:
                              controller.busy
                                  ? null
                                  : controller.inspectStorage,
                          child: Text(
                            problem.kind ==
                                    VaultProblemKind.authenticationRequired
                                ? 'Unlock vault'
                                : 'Inspect storage again',
                          ),
                        )
                        : FilledButton(
                          onPressed:
                              controller.canOpenRecoveryGuide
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
          builder:
              (scroll) => ListView(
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
                      showError:
                          widget.controller.preparationErrorIndex == index,
                      onChanged:
                          (value) => widget.controller.setPreparationItem(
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
            builder:
                (scroll) => ListView(
                  controller: scroll,
                  padding: const EdgeInsets.only(bottom: 32),
                  children: [
                    _StatusLead(
                      icon:
                          capability == null
                              ? Icons.shield_outlined
                              : Icons.gpp_maybe_outlined,
                      eyebrow: 'Protection status',
                      title:
                          capability?.observationTitle ??
                          'Check this phone before continuing',
                      body:
                          capability?.custodyMessage ??
                          'Check whether this phone can protect your wallet with its screen lock.',
                    ),
                    const SizedBox(height: 28),
                    if (capability case final result?) ...[
                      if (controller.recoveryProfiles.isEmpty)
                        const _UnavailableNotice(
                          title: 'Required protection unavailable',
                          body:
                              'Check protection again. If it stays unavailable, use another phone.',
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
        child:
            capability == null
                ? FilledButton(
                  onPressed:
                      controller.busy ? null : controller.runCapabilityProbe,
                  child:
                      controller.busy
                          ? const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox.square(
                                dimension: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                              SizedBox(width: 12),
                              Flexible(child: Text('Inspect protection')),
                            ],
                          )
                          : const Text('Inspect protection'),
                )
                : controller.recoveryProfiles.isNotEmpty
                ? FilledButton(
                  onPressed:
                      controller.canAttemptRecovery
                          ? () => controller.launchRecovery(setupMode)
                          : null,
                  child: Text(
                    setupMode == RecoveryMode.create
                        ? 'Create wallet'
                        : 'Restore wallet',
                  ),
                )
                : FilledButton(
                  onPressed:
                      controller.busy ? null : controller.openLimitedShell,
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
      Wrap(
        spacing: 8,
        runSpacing: 8,
        children: [
          for (final profile in controller.recoveryProfiles)
            ChoiceChip(
              label: Text(profile.label),
              selected: controller.selectedProfile == profile,
              onSelected:
                  controller.busy
                      ? null
                      : (_) => controller.selectRecoveryProfile(profile),
            ),
        ],
      ),
      const SizedBox(height: 12),
      Text(
        controller.selectedProfile == RecoveryProfile.androidTee
            ? 'The app checks the trusted environment again before saving the wallet. It is evaluated separately from StrongBox.'
            : 'The app checks ${controller.selectedProfile?.label ?? 'this method'} again before saving the wallet.',
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: context.secondaryText),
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
          onTap:
              controller.canAttemptRecovery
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
          onTap:
              controller.canAttemptRecovery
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
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: context.secondaryText),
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

AppSection _parentSection(AppSection section) =>
    section == AppSection.security ? AppSection.settings : AppSection.home;

class MainShell extends StatelessWidget {
  const MainShell({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final sections = <Widget>[
      HomeScreen(controller: controller),
      SecurityScreen(controller: controller),
      SettingsScreen(controller: controller),
    ];
    return Scaffold(
      appBar:
          controller.section == AppSection.home
              ? null
              : hazeAppBar(
                context,
                leading: IconButton(
                  tooltip: 'Back',
                  onPressed:
                      controller.busy
                          ? null
                          : () => controller.selectSection(
                            _parentSection(controller.section),
                          ),
                  icon: const Icon(Icons.arrow_back),
                ),
                title: Text(
                  controller.section == AppSection.security
                      ? 'Protection'
                      : 'Settings',
                ),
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
      // The page inset lives inside the scroll view so the horizon band can
      // reach both screen edges while content keeps HazePage geometry.
      final contentWidth =
          bounds.maxWidth.clamp(0, HazeSizing.contentWidth).toDouble();
      final side =
          (bounds.maxWidth - contentWidth) / 2 +
          HazeSpacing.pageInset(contentWidth);
      return Padding(
        padding: const EdgeInsets.symmetric(vertical: HazeSpacing.md),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: EdgeInsets.symmetric(horizontal: side),
              child: Row(
                children: [
                  // A logo keeps its size; it only scales down when the
                  // viewport cannot hold it beside the settings control.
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
                    onPressed:
                        controller.busy
                            ? null
                            : () =>
                                controller.selectSection(AppSection.settings),
                    icon: const Icon(Icons.settings_outlined),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 24),
            Expanded(
              child: ScrollAffordance(
                builder:
                    (scroll) => CustomScrollView(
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
          ],
        ),
      );
    },
  );

  List<Widget> _content(BuildContext context) => [
    _HomeAccountLine(
      hasVault: controller.hasLockedVault,
      accountLabel: controller.homeAccountLabel,
    ),
    const SizedBox(height: 24),
    if (controller.recoveryMessage case final message?) ...[
      Semantics(liveRegion: true, child: Text(message)),
      const SizedBox(height: 24),
    ],
    if (controller.requests.hasUnconfirmedResponse) ...[
      Semantics(
        liveRegion: true,
        child: const Text(SharedRequestController.unconfirmedResponseMessage),
      ),
      const SizedBox(height: 24),
    ],
    if (controller.hasLockedVault) ...[
      if (!controller.hasViewingContext) ...[
        const Text(
          'The wallet could not be checked. Check it again before continuing.',
        ),
        Align(
          alignment: Alignment.centerLeft,
          child: TextButton(
            onPressed: controller.busy ? null : controller.refreshInventory,
            child: const Text('Check wallet'),
          ),
        ),
        const SizedBox(height: 16),
      ],
      _HomePrimaryTask(controller: controller),
      const SizedBox(height: 16),
      HazeSurface(
        padding: const EdgeInsets.symmetric(horizontal: 16),
        child: Column(
          children: [
            _ActionRow(
              icon:
                  controller.connectionIntroductionPending
                      ? Icons.qr_code_scanner
                      : Icons.qr_code_2,
              title:
                  controller.connectionIntroductionPending
                      ? 'Scan request'
                      : 'Connect a wallet app',
              detail:
                  controller.connectionIntroductionPending
                      ? 'Sign a payment from your wallet app'
                      : 'Your wallet app scans this account’s QR',
              onTap:
                  controller.busy || !controller.hasViewingContext
                      ? null
                      : controller.connectionIntroductionPending
                      ? controller.openRequestReview
                      : controller.openAccountReveal,
            ),
            const Divider(height: 1),
            _ActionRow(
              icon: Icons.shield_outlined,
              title: 'Check receive address',
              detail: 'Verify it belongs to this wallet',
              onTap:
                  controller.busy || !controller.hasViewingContext
                      ? null
                      : controller.openAddressCheck,
            ),
          ],
        ),
      ),
    ] else ...[
      const TaskHeading(
        icon: Icons.key_outlined,
        title: 'Set up your signer.',
        description:
            'Create a new recovery phrase or restore your paper backup using protected native screens.',
      ),
      const SizedBox(height: 24),
      FilledButton(
        onPressed: controller.busy ? null : controller.goBack,
        child: const Text('Set up a vault'),
      ),
    ],
  ];
}

class _HomePrimaryTask extends StatelessWidget {
  const _HomePrimaryTask({required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final connecting = controller.connectionIntroductionPending;
    final compact =
        MediaQuery.sizeOf(context).height < 640 ||
        MediaQuery.textScalerOf(context).scale(16) >= 21;
    return HazeSurface(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (!compact) ...[const _ScanAperture(), const SizedBox(height: 24)],
          Semantics(
            header: true,
            child: Text(
              connecting ? 'Connect your wallet app' : 'Sign a payment',
              style: HazeType.task.copyWith(
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
          const SizedBox(height: 8),
          Text(
            connecting
                ? controller.setupMetadata?.origin == VaultSetupOrigin.restored
                    ? 'In your wallet app, choose to connect Vizor Vault and scan this phone’s account QR. If your wallet app already shows this account, scan a request right away.'
                    : 'In your wallet app, choose to connect Vizor Vault and scan this phone’s account QR.'
                : 'Scan a payment request from your wallet app.',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed:
                controller.busy || !controller.hasViewingContext
                    ? null
                    : connecting
                    ? controller.openAccountReveal
                    : controller.openRequestReview,
            child: Text(connecting ? 'Connect a wallet app' : 'Scan request'),
          ),
        ],
      ),
    );
  }
}

class _ScanAperture extends StatelessWidget {
  const _ScanAperture();

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox.square(
      dimension: 56,
      child: Stack(
        alignment: Alignment.center,
        children: [
          Positioned.fill(
            child: CustomPaint(
              painter: _ScanAperturePainter(
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
          Icon(Icons.qr_code_scanner, size: 22, color: context.secondaryText),
        ],
      ),
    ),
  );
}

class _ScanAperturePainter extends CustomPainter {
  const _ScanAperturePainter({required this.color});

  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint =
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2
          ..strokeCap = StrokeCap.square;
    final arm = size.width * .22;
    final right = size.width;
    final bottom = size.height;
    canvas.drawPath(
      Path()
        ..moveTo(0, arm)
        ..lineTo(0, 0)
        ..lineTo(arm, 0),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(right - arm, 0)
        ..lineTo(right, 0)
        ..lineTo(right, arm),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(right, bottom - arm)
        ..lineTo(right, bottom)
        ..lineTo(right - arm, bottom),
      paint,
    );
    canvas.drawPath(
      Path()
        ..moveTo(arm, bottom)
        ..lineTo(0, bottom)
        ..lineTo(0, bottom - arm),
      paint,
    );
  }

  @override
  bool shouldRepaint(_ScanAperturePainter oldDelegate) =>
      oldDelegate.color != color;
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
      final height =
          remaining < HazeHorizonBand.maxHeight(context)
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

class _HomeAccountLine extends StatelessWidget {
  const _HomeAccountLine({required this.hasVault, required this.accountLabel});

  final bool hasVault;
  final String accountLabel;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final stacked =
          MediaQuery.textScalerOf(context).scale(14) >= 21 ||
          constraints.maxWidth < 280;
      final text = Theme.of(context).textTheme;
      final secondary = text.labelLarge?.copyWith(color: context.secondaryText);
      final account = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          const Icon(Icons.account_balance_wallet_outlined, size: 16),
          const SizedBox(width: 7),
          Flexible(
            child: Text(
              hasVault
                  ? accountLabel.replaceAll('Account 0', 'Account\u00A00')
                  : 'No\u00A0vault',
              style: text.labelLarge?.copyWith(
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ],
      );
      final network = Text(
        hasVault
            ? kSignerNetworkLabel.replaceAll(' ', '\u00A0')
            : 'Setup\u00A0required',
        style: secondary,
      );
      return MergeSemantics(
        child:
            stacked
                ? Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [account, const SizedBox(height: 4), network],
                )
                : Row(
                  children: [
                    Flexible(child: account),
                    ExcludeSemantics(child: Text(' · ', style: secondary)),
                    Flexible(child: network),
                  ],
                ),
      );
    },
  );
}

class SecurityScreen extends StatelessWidget {
  const SecurityScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final assessment = controller.signer.capability;
    return HazePage(
      child: ScrollAffordance(
        builder:
            (scroll) => ListView(
              controller: scroll,
              children: [
                const SizedBox(height: 8),
                HazeSurface(
                  child: _SecurityLead(
                    hasVault: controller.hasLockedVault,
                    profile: controller.inventory?.profile,
                  ),
                ),
                const SizedBox(height: 28),
                const HazeNotice(
                  tone: HazeNoticeTone.info,
                  title: 'Keep this phone offline',
                  body:
                      'Keep Wi-Fi, Bluetooth and mobile data off in system settings. This app cannot check their state.',
                ),
                const SizedBox(height: 28),
                ExpansionTile(
                  tilePadding: EdgeInsets.zero,
                  childrenPadding: const EdgeInsets.only(bottom: 12),
                  title: const Text('Protection details'),
                  children: [
                    const _DeviceChecklist(),
                    const SizedBox(height: 20),
                    if (assessment != null)
                      _CapabilityReport(assessment: assessment)
                    else
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Text(
                          'Run a check to see the storage methods this phone offers. Your wallet’s current protection is shown above.',
                          style: Theme.of(context).textTheme.bodyMedium
                              ?.copyWith(color: context.secondaryText),
                        ),
                      ),
                    const SizedBox(height: 8),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton.icon(
                        onPressed:
                            controller.busy
                                ? null
                                : controller.runCapabilityProbe,
                        icon: const Icon(Icons.refresh),
                        label: const Text('Check device protection'),
                      ),
                    ),
                  ],
                ),
                if (controller.hasLockedVault) ...[
                  const SizedBox(height: 28),
                  Text(
                    'Passphrase wallet',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  const SizedBox(height: 10),
                  HazeSurface(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: _ActionRow(
                      icon: Icons.key_outlined,
                      title:
                          controller.hasPassphraseWallet
                              ? 'Close passphrase wallet'
                              : 'Open a passphrase wallet',
                      detail:
                          controller.hasPassphraseWallet
                              ? 'Return to your base wallet'
                              : 'Uses your recovery words and a separate passphrase',
                      onTap:
                          controller.canManagePassphraseWallet
                              ? () => unawaited(
                                controller.hasPassphraseWallet
                                    ? controller.closePassphraseWallet()
                                    : controller.openPassphraseWallet(),
                              )
                              : null,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Text(
                    'The passphrase is never saved. The wallet closes when you lock, leave or close this app. To recover it, you need both your recovery words and the exact passphrase.',
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                      color: context.secondaryText,
                    ),
                  ),
                  if (controller.passphraseMessage case final message?) ...[
                    const SizedBox(height: 10),
                    Text(
                      message,
                      style: Theme.of(context).textTheme.bodyMedium,
                    ),
                  ],
                  const SizedBox(height: 28),
                  Text(
                    'Recovery backup',
                    style: Theme.of(context).textTheme.labelMedium,
                  ),
                  const SizedBox(height: 10),
                  HazeSurface(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      children: [
                        _ActionRow(
                          icon: Icons.key_outlined,
                          title: 'View recovery words',
                          detail: 'Compare with your paper backup',
                          onTap:
                              controller.canViewRecoveryWords
                                  ? controller.openPhraseView
                                  : null,
                        ),
                        const Divider(height: 1),
                        _ActionRow(
                          icon: Icons.warning_amber_outlined,
                          title: 'My recovery words may be exposed',
                          detail: 'Review the safe recovery path',
                          onTap:
                              controller.canOpenRecoveryGuide
                                  ? () => controller.openRecoveryGuide(
                                    topic: RecoveryTopic.phraseExposure,
                                  )
                                  : null,
                        ),
                      ],
                    ),
                  ),
                ],
                if (controller.canOpenRetirement) ...[
                  const SizedBox(height: 32),
                  _ActionRow(
                    icon: Icons.delete_outline,
                    title: 'Remove wallet from this phone',
                    detail: 'Stops this phone from signing for Account 0',
                    destructive: true,
                    onTap: controller.openRetirement,
                  ),
                ],
              ],
            ),
      ),
    );
  }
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
          style: Theme.of(
            context,
          ).textTheme.bodyMedium?.copyWith(color: context.secondaryText),
        ),
      ),
    ],
  );
}

class _SecurityLead extends StatelessWidget {
  const _SecurityLead({required this.hasVault, required this.profile});

  final bool hasVault;
  final String? profile;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(
        hasVault ? Icons.shield_outlined : Icons.shield_moon_outlined,
        size: 30,
      ),
      const SizedBox(width: 14),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              hasVault ? 'Vault protected' : 'Vault not set up',
              style: Theme.of(context).textTheme.titleLarge,
            ),
            const SizedBox(height: 5),
            Text(
              hasVault
                  ? '${_profileLabel(profile)} · Authentication on access'
                  : 'Create or restore a vault after checking this phone.',
              style: Theme.of(
                context,
              ).textTheme.bodyMedium?.copyWith(color: context.secondaryText),
            ),
          ],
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

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.controller});

  final AppController controller;

  Future<void> _editAccountName(BuildContext context) async {
    if (controller.hasPassphraseWallet) return;
    if (!controller.accountNameAvailable) {
      await controller.refreshAccountName();
    }
    if (!context.mounted ||
        !controller.accountNameAvailable ||
        controller.busy ||
        controller.stage != AppStage.shell ||
        controller.section != AppSection.settings) {
      return;
    }
    final saved = await showAccountNameEditor(
      context,
      controller: controller.accountNames,
    );
    if (saved == true && !controller.accountNameAvailable) {
      await controller.refreshAccountName();
    }
  }

  @override
  Widget build(BuildContext context) => HazePage(
    child: ScrollAffordance(
      builder:
          (scroll) => ListView(
            controller: scroll,
            children: [
              const SizedBox(height: 8),
              HazeSurface(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _ActionRow(
                  icon: Icons.shield_outlined,
                  title: 'Security',
                  detail: 'Vault protection and recovery',
                  onTap:
                      controller.busy
                          ? null
                          : () => controller.selectSection(AppSection.security),
                ),
              ),
              const SizedBox(height: 28),
              Text(
                'This wallet',
                style: Theme.of(context).textTheme.labelMedium,
              ),
              const SizedBox(height: 10),
              HazeSurface(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: _ActionRow(
                  icon: Icons.edit_outlined,
                  title: 'Account name',
                  detail:
                      controller.hasPassphraseWallet
                          ? controller.accountDisplayName.signingLabel
                          : controller.accountNames.busy
                          ? 'Loading account name…'
                          : controller.accountNameAvailable
                          ? controller.accountDisplayName.customLabel ??
                              'Account 0'
                          : 'Tap to try again',
                  onTap:
                      controller.busy ||
                              controller.accountNames.busy ||
                              controller.hasPassphraseWallet ||
                              !controller.hasLockedVault
                          ? null
                          : () => _editAccountName(context),
                ),
              ),
              const SizedBox(height: 28),
              Text(
                'App information',
                style: Theme.of(context).textTheme.labelMedium,
              ),
              const SizedBox(height: 10),
              for (final (index, (label, value))
                  in const [
                    ('Account', 'Account 0'),
                    ('Network', kSignerNetworkLabel),
                    ('Connection', 'QR only'),
                  ].indexed) ...[
                if (index > 0) const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 14),
                  child: HazeFactRow(label: label, value: value),
                ),
              ],
              const SizedBox(height: 28),
              Text('Privacy', style: Theme.of(context).textTheme.labelMedium),
              const SizedBox(height: 10),
              Text(
                'Use this phone’s screen lock to restrict access. Every protected operation requires device authentication, and leaving the app hides private screens.',
                style: Theme.of(
                  context,
                ).textTheme.bodyMedium?.copyWith(color: context.secondaryText),
              ),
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
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
              color: Theme.of(context).colorScheme.error,
            ),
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
            style: Theme.of(
              context,
            ).textTheme.bodySmall?.copyWith(color: context.secondaryText),
          ),
          if (profile.securityLevel case final level?) ...[
            const SizedBox(height: 4),
            Text(
              'Reported level: ${level.replaceAll('_', ' ')} · hardware authentication: ${profile.hardwareAuthentication == true ? 'yes' : 'no'}',
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: context.secondaryText),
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
    this.destructive = false,
  });

  final IconData? icon;
  final String title;
  final String? detail;
  final IconData trailingIcon;
  final double minTileHeight;
  final double verticalPadding;
  final VoidCallback? onTap;
  final bool destructive;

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
      leading:
          icon == null || large
              ? null
              : Icon(
                icon,
                color: destructive ? Theme.of(context).colorScheme.error : null,
              ),
      title: Text(
        title,
        style:
            destructive
                ? titleStyle.copyWith(
                  color: Theme.of(context).colorScheme.error,
                )
                : titleStyle,
      ),
      subtitle:
          detail == null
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
