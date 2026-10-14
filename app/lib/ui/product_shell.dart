import 'dart:async';

import 'package:flutter/material.dart';

import '../data/capability.dart';
import '../data/recovery_service.dart';
import 'account_screen.dart';
import 'address_screen.dart';
import 'app_controller.dart';
import 'app_theme.dart';
import 'qr_camera.dart';
import 'request_screen.dart';
import 'phrase_screen.dart';
import 'seal_screen.dart';
import 'recovery_guide.dart';
import 'retirement_screen.dart';
import 'scroll_affordance.dart';
import 'vault_problem.dart';

class ProductShell extends StatelessWidget {
  const ProductShell({super.key, required this.controller, this.cameraBuilder});

  final AppController controller;
  final CameraBuilder? cameraBuilder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder:
        (context, _) => PopScope(
      canPop: controller.stage == AppStage.welcome,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) unawaited(controller.goBack());
      },
      child: switch (controller.stage) {
        AppStage.loading ||
        AppStage.storageBlocked => StorageScreen(controller: controller),
        AppStage.welcome => WelcomeScreen(
          onContinue: controller.begin,
          notice: controller.retirementMessage,
        ),
        AppStage.checklist => PreparationScreen(controller: controller),
        AppStage.protection => ProtectionScreen(controller: controller),
        AppStage.accountReveal => AccountScreen(controller: controller),
        AppStage.phraseView => PhraseScreen(controller: controller),
        AppStage.recoveryGuide => RecoveryGuide(controller: controller),
        AppStage.retirement => RetirementScreen(controller: controller),
        AppStage.shell => MainShell(controller: controller),
        AppStage.requestReview => RequestScreen(
          controller: controller.requests,
          cameraBuilder: cameraBuilder,
          onExit: controller.closeRequestReview,
        ),
        AppStage.addressCheck => AddressScreen(
          controller: controller.addresses,
          cameraBuilder: cameraBuilder,
          onExit: controller.closeAddressCheck,
        ),
        AppStage.syntheticReview => SealScreen(
          controller: controller.signer,
          cameraBuilder: cameraBuilder,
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
    return Scaffold(
      body: SafeArea(
        child: _Page(
          child: Center(
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    loading ? Icons.lock_outline : Icons.gpp_maybe_outlined,
                    size: 36,
                  ),
                  const SizedBox(height: 24),
                  Text(
                    loading ? 'Checking vault storage' : problem.title,
                    style: Theme.of(context).textTheme.headlineSmall,
                  ),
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
                      FilledButton(
                        onPressed:
                            controller.busy
                            ? null
                            : controller.refreshInventory,
                        child: const Text('Inspect storage again'),
                      ),
                    const SizedBox(height: 12),
                    if (problem.canInspect)
                      OutlinedButton(
                        onPressed:
                            controller.canOpenRecoveryGuide
                            ? controller.openRecoveryGuide
                            : null,
                        child: const Text('Review recovery steps'),
                      )
                    else
                      FilledButton(
                        onPressed:
                            controller.canOpenRecoveryGuide
                            ? controller.openRecoveryGuide
                            : null,
                        child: const Text('Review recovery steps'),
                      ),
                    if (controller.canOpenRetirement) ...[
                      const SizedBox(height: 24),
                      TextButton(
                        onPressed: controller.openRetirement,
                        child: const Text('Remove wallet from this phone'),
                      ),
                    ],
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({super.key, required this.onContinue, this.notice});

  final VoidCallback onContinue;
  final String? notice;

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: _Page(
        child: LayoutBuilder(
          builder:
              (context, constraints) => SingleChildScrollView(
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: constraints.maxHeight),
              child: IntrinsicHeight(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (notice case final message?) ...[
                      Semantics(liveRegion: true, child: Text(message)),
                      const SizedBox(height: 24),
                    ],
                    const Spacer(),
                    Text(
                      'Offline signer',
                      style: Theme.of(context).textTheme.labelMedium,
                    ),
                    const SizedBox(height: 20),
                    Text(
                      'Your signature,\nkept apart',
                      style: Theme.of(context).textTheme.displaySmall,
                    ),
                    const SizedBox(height: 16),
                    Text(
                      'Review requests received from Vizor by QR. This app never syncs, broadcasts, or shows online wallet activity.',
                      style: Theme.of(context).textTheme.bodyLarge,
                    ),
                    const SizedBox(height: 32),
                    const _InfoRow(
                      icon: Icons.wallet_outlined,
                      title: 'Prepare in Vizor',
                      detail: 'Your online wallet creates the request.',
                    ),
                    const SizedBox(height: 20),
                    const _InfoRow(
                      icon: Icons.key_outlined,
                      title: 'Sign on this phone',
                          detail:
                              'The key stays here. Only the response leaves.',
                    ),
                    const Spacer(),
                    FilledButton(
                      onPressed: onContinue,
                      child: const Text('Get started'),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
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
    appBar: AppBar(
      leading: IconButton(
        tooltip: 'Back',
        onPressed: widget.controller.goBack,
        icon: const Icon(Icons.arrow_back),
      ),
      title: const Text('Prepare this phone'),
    ),
    body: SafeArea(
      child: _Page(
        child: ListView(
          children: [
            Text(
              'These are operating steps, not proof of an air gap. The next check inspects this device’s available protection primitives.',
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
                onChanged:
                    (value) => widget.controller.setPreparationItem(
                  index,
                  checked: value ?? false,
                ),
              ),
            const SizedBox(height: 20),
            FilledButton(
              onPressed: _submit,
              child: const Text('Check device protection'),
            ),
          ],
        ),
      ),
    ),
  );
}

class ProtectionScreen extends StatelessWidget {
  const ProtectionScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final signer = controller.signer;
    final capability = signer.capability;
    return Scaffold(
      appBar: AppBar(
        leading: IconButton(
          tooltip: 'Back',
          onPressed: controller.goBack,
          icon: const Icon(Icons.arrow_back),
        ),
        title: const Text('Device protection'),
      ),
      body: SafeArea(
        child: _Page(
          child: ListView(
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
                    'The check uses a temporary key. It does not create a wallet or read a recovery phrase.',
              ),
              const SizedBox(height: 28),
              if (capability case final result?) ...[
                _CapabilityReport(assessment: result),
                const SizedBox(height: 20),
                if (controller.recoveryProfiles.isEmpty)
                  const _UnavailableNotice(
                    title: 'Required protection unavailable',
                    body:
                        'Vault setup needs an observed native protection profile on this phone.',
                  )
                else
                  _RecoveryControls(controller: controller),
                const SizedBox(height: 20),
              ],
              FilledButton.icon(
                onPressed:
                    controller.busy ? null : controller.runCapabilityProbe,
                icon:
                    controller.busy
                    ? const SizedBox.square(
                        dimension: 18,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.security_outlined),
                label: Text(
                  capability == null ? 'Inspect protection' : 'Check again',
                ),
              ),
              if (capability != null) ...[
                const SizedBox(height: 12),
                OutlinedButton(
                  onPressed:
                      controller.busy ? null : controller.openLimitedShell,
                  child: const Text('Open limited preview'),
                ),
                const SizedBox(height: 10),
                Text(
                  'The preview contains no active vault and cannot sign.',
                  textAlign: TextAlign.center,
                  style: Theme.of(
                    context,
                  ).textTheme.bodySmall?.copyWith(color: context.secondaryText),
                ),
              ],
            ],
          ),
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
      Text(
        'Protection for this vault',
        style: Theme.of(context).textTheme.titleMedium,
      ),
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
            ? 'You selected the trusted environment profile. It is evaluated separately from StrongBox. Native storage checks this exact profile again.'
            : 'Native storage checks the selected profile again before protecting your vault.',
        style: Theme.of(
          context,
        ).textTheme.bodySmall?.copyWith(color: context.secondaryText),
      ),
      const SizedBox(height: 20),
      FilledButton(
        onPressed:
            controller.canAttemptRecovery
            ? () => controller.launchRecovery(RecoveryMode.create)
            : null,
        child: const Text('Create vault'),
      ),
      const SizedBox(height: 10),
      OutlinedButton(
        onPressed:
            controller.canAttemptRecovery
            ? () => controller.launchRecovery(RecoveryMode.restore)
            : null,
        child: const Text('Restore recovery phrase'),
      ),
      if (controller.recoveryMessage case final message?) ...[
        const SizedBox(height: 16),
        Text(message, style: Theme.of(context).textTheme.bodyMedium),
      ],
    ],
  );
}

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
      body: SafeArea(
        bottom: false,
        child: IndexedStack(
          index: controller.section.index,
          children: sections,
        ),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: controller.section.index,
        onDestinationSelected:
            controller.busy
            ? null
            : (index) => controller.selectSection(AppSection.values[index]),
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.home_outlined),
            selectedIcon: Icon(Icons.home),
            label: 'Home',
          ),
          NavigationDestination(
            icon: Icon(Icons.shield_outlined),
            selectedIcon: Icon(Icons.shield),
            label: 'Security',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: 'Settings',
          ),
        ],
      ),
    );
  }
}

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) => _Page(
    child: ScrollAffordance(
      builder: (scroll) => ListView(
        controller: scroll,
        children: [
        const SizedBox(height: 12),
        Text('Vizor Offline', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 20),
        _HomeAccountLine(hasVault: controller.hasLockedVault),
        if (controller.recoveryMessage case final message?) ...[
          const SizedBox(height: 24),
          Text(message, style: Theme.of(context).textTheme.bodyMedium),
        ],
        const SizedBox(height: 48),
        if (controller.hasLockedVault) ...[
          const Center(child: _ScanAperture()),
          const SizedBox(height: 32),
          Text(
            'Review before\nyou sign.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.displaySmall,
          ),
          const SizedBox(height: 12),
          Text(
            'Scan a payment request from Vizor.',
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 24),
          FilledButton.icon(
            onPressed: controller.busy ? null : controller.openRequestReview,
            icon: const Icon(Icons.qr_code_scanner),
            label: const Text('Scan request'),
          ),
          const SizedBox(height: 40),
          _ActionRow(
            icon: Icons.qr_code_2,
            title: 'Show account QR',
            detail: 'Share viewing access with your intended companion',
            onTap: controller.busy ? null : controller.openAccountReveal,
          ),
          const Divider(height: 1),
          _ActionRow(
            icon: Icons.shield_outlined,
            title: 'Check receive address',
            detail: 'Compare it with this vault',
            onTap: controller.busy ? null : controller.openAddressCheck,
          ),
        ] else ...[
          Text(
            'Set up your signer.',
            style: Theme.of(context).textTheme.displaySmall,
          ),
          const SizedBox(height: 12),
          Text(
            'Create a new recovery phrase or restore your paper backup using protected native screens.',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 24),
          FilledButton(
            onPressed: controller.busy ? null : controller.goBack,
            child: const Text('Set up a vault'),
        ),
      ],
        ],
      ),
    ),
  );
}

class _HomeAccountLine extends StatelessWidget {
  const _HomeAccountLine({required this.hasVault});

  final bool hasVault;

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.only(bottom: 14),
    decoration: BoxDecoration(
      border: Border(bottom: BorderSide(color: Theme.of(context).dividerColor)),
    ),
    child: LayoutBuilder(
          builder: (context, constraints) {
            final compact =
                MediaQuery.textScalerOf(context).scale(14) >= 21 ||
                constraints.maxWidth < 280;
            final account = Row(
              mainAxisSize: MainAxisSize.min,
              children: [
            const Icon(Icons.account_balance_wallet_outlined, size: 16),
            const SizedBox(width: 7),
                Text(
              hasVault ? 'Account 0' : 'No vault',
                  style: Theme.of(context).textTheme.labelLarge,
                ),
              ],
            );
        final contextLabel = Text(
          hasVault ? 'Zcash testnet' : 'Setup required',
              textAlign: compact ? TextAlign.start : TextAlign.end,
          style: Theme.of(
            context,
          ).textTheme.labelMedium?.copyWith(color: context.secondaryText),
            );
        return compact
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.start,
              children: [account, const SizedBox(height: 8), contextLabel],
            )
            : Row(
              children: [
                Expanded(child: account),
                const SizedBox(width: 16),
                Flexible(child: contextLabel),
              ],
            );
          },
        ),
  );
}

class _ScanAperture extends StatelessWidget {
  const _ScanAperture();

  @override
  Widget build(BuildContext context) => Semantics(
    label: 'Scan payment request',
    image: true,
    excludeSemantics: true,
    child: SizedBox.square(
      dimension: 112,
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
          Icon(
            Icons.qr_code_scanner,
            size: 34,
            color: context.secondaryText,
          ),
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
    final paint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..strokeCap = StrokeCap.square;
    const arm = 25.0;
    final right = size.width;
    final bottom = size.height;
    canvas.drawPath(
      Path()..moveTo(0, arm)..lineTo(0, 0)..lineTo(arm, 0),
      paint,
    );
    canvas.drawPath(
      Path()..moveTo(right - arm, 0)..lineTo(right, 0)..lineTo(right, arm),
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
      Path()..moveTo(arm, bottom)..lineTo(0, bottom)..lineTo(0, bottom - arm),
      paint,
    );
  }

  @override
  bool shouldRepaint(_ScanAperturePainter oldDelegate) =>
      oldDelegate.color != color;
}

class SecurityScreen extends StatelessWidget {
  const SecurityScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final assessment = controller.signer.capability;
    return _Page(
      child: ScrollAffordance(
        builder: (scroll) => ListView(
          controller: scroll,
          children: [
          const SizedBox(height: 12),
          Text('Security', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 24),
          _SecurityLead(
            hasVault: controller.hasLockedVault,
            profile: controller.inventory?.profile,
          ),
          const SizedBox(height: 28),
          const _UnavailableNotice(
            title: 'Physical validation pending',
            body:
                'This phone has not passed physical-device validation. Use test accounts only.',
          ),
          const SizedBox(height: 28),
          Text('Vault access', style: Theme.of(context).textTheme.labelMedium),
          const SizedBox(height: 10),
          _SettingRow(
            label: 'Vault status',
            value: controller.hasLockedVault
                ? 'Stored on this phone'
                : 'Not set up',
          ),
          const Divider(height: 1),
          _SettingRow(
            label: 'Protection',
            value: controller.hasLockedVault
                ? _profileLabel(controller.inventory?.profile)
                : 'Unavailable until setup',
          ),
          const SizedBox(height: 28),
          if (controller.hasLockedVault) ...[
            Text(
              'Recovery backup',
              style: Theme.of(context).textTheme.labelMedium,
            ),
            const SizedBox(height: 10),
            const _SettingRow(
              label: 'Backup status',
              value: 'Not tracked by this app',
            ),
            const SizedBox(height: 8),
            Text(
              'Review the protected words privately and compare every word with your paper backup.',
              style: Theme.of(context).textTheme.bodySmall
                  ?.copyWith(color: context.secondaryText),
            ),
            const SizedBox(height: 20),
            _ActionRow(
              icon: Icons.key_outlined,
              title: 'View recovery words',
              detail: 'Authenticate in the protected native view',
              onTap: controller.busy ? null : controller.openPhraseView,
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
            const SizedBox(height: 28),
          ],
          Text(
            'Device checklist',
            style: Theme.of(context).textTheme.labelMedium,
          ),
          const SizedBox(height: 10),
          const _DeviceChecklist(),
          const SizedBox(height: 28),
          if (assessment != null) ...[
            Text(
              'Latest protection observation',
              style: Theme.of(context).textTheme.labelMedium,
            ),
            const SizedBox(height: 10),
            _CapabilityReport(assessment: assessment),
            const SizedBox(height: 24),
          ],
          OutlinedButton.icon(
            onPressed: controller.busy ? null : controller.runCapabilityProbe,
            icon: const Icon(Icons.refresh),
            label: const Text('Inspect again'),
          ),
          if (controller.canOpenRetirement) ...[
            const SizedBox(height: 28),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton(
                onPressed: controller.openRetirement,
                child: const Text('Remove wallet from this phone'),
              ),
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
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: context.secondaryText),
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
                  ? '${_profileLabel(profile)} · Keys stay on this phone'
                  : 'Create or restore a vault after checking this phone.',
              style: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(color: context.secondaryText),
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
  'ios-keychain-user-presence' => 'device-only Keychain',
  _ => 'unverified protection',
};

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) => _Page(
    child: ScrollAffordance(
      builder: (scroll) => ListView(
        controller: scroll,
        children: [
        const SizedBox(height: 12),
        Text('Settings', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 28),
        Text('Signer profile', style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: 10),
        const _SettingRow(label: 'Network', value: 'Zcash testnet'),
        const Divider(height: 1),
        const _SettingRow(label: 'Account', value: 'Account 0'),
        const Divider(height: 1),
        _SettingRow(
          label: 'Vault status',
          value: controller.hasLockedVault
              ? 'Stored on this phone'
              : 'Not set up',
        ),
        const Divider(height: 1),
        _SettingRow(
          label: 'Protection',
          value: controller.hasLockedVault
              ? _profileLabel(controller.inventory?.profile)
              : 'Unavailable until setup',
        ),
        const SizedBox(height: 28),
        Text('Signing', style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: 10),
        const _SettingRow(label: 'Transport', value: 'QR only'),
        const Divider(height: 1),
        const _SettingRow(
          label: 'Capability',
          value: 'Ordinary testnet signing',
        ),
        const Divider(height: 1),
        const _SettingRow(
          label: 'Key access',
          value: 'Device authentication for each protected action',
        ),
        const SizedBox(height: 28),
        Text('Privacy', style: Theme.of(context).textTheme.labelMedium),
        const SizedBox(height: 10),
        const _PrivacyAside(
          text:
              'Use this phone’s screen lock to restrict access. Leaving the app clears private presentations, and every protected action still requires device authentication.',
        ),
        const SizedBox(height: 28),
        const _UnavailableNotice(
          title: 'Offline updates are not configured',
          body:
              'Installation identity, update continuity, and rollback protection still require separate Android and iOS acceptance.',
        ),
        ],
      ),
    ),
  );
}

class _PrivacyAside extends StatelessWidget {
  const _PrivacyAside({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Icon(Icons.lock_outline, size: 17, color: context.secondaryText),
      const SizedBox(width: 8),
      Expanded(
        child: Text(
          text,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: context.secondaryText),
        ),
      ),
    ],
  );
}

class _Page extends StatelessWidget {
  const _Page({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Center(
    child: ConstrainedBox(
      constraints: const BoxConstraints(maxWidth: 640),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: child,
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
      Icon(icon, size: 42, color: context.secondaryText),
      const SizedBox(height: 22),
      Text(eyebrow, style: Theme.of(context).textTheme.labelMedium),
      const SizedBox(height: 8),
      Text(title, style: Theme.of(context).textTheme.headlineMedium),
      const SizedBox(height: 12),
      Text(body, style: Theme.of(context).textTheme.bodyLarge),
    ],
  );
}

class _CapabilityReport extends StatelessWidget {
  const _CapabilityReport({required this.assessment});

  final CapabilityAssessment assessment;

  @override
  Widget build(BuildContext context) => _SurfacePanel(
    child: Column(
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
    ),
  );
}

class _SurfacePanel extends StatelessWidget {
  const _SurfacePanel({required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: context.groupedSurface,
    borderRadius: BorderRadius.circular(12),
    clipBehavior: Clip.antiAlias,
    child: Padding(padding: const EdgeInsets.all(16), child: child),
  );
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.title,
    required this.detail,
  });

  final IconData icon;
  final String title;
  final String detail;

  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Icon(icon, size: 20, color: context.secondaryText),
      ),
      const SizedBox(width: 16),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 4),
            Text(detail),
          ],
        ),
      ),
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
      border: Border(left: BorderSide(color: AppColors.warning, width: 3)),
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
    required this.icon,
    required this.title,
    required this.detail,
    required this.onTap,
  });

  final IconData icon;
  final String title;
  final String detail;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 4),
    minTileHeight: 72,
    leading: Icon(icon),
    title: Text(title, style: Theme.of(context).textTheme.titleMedium),
    subtitle: Text(detail),
    trailing: const Icon(Icons.chevron_right),
    enabled: onTap != null,
    onTap: onTap,
  );
}

class _SettingRow extends StatelessWidget {
  const _SettingRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) {
    final largeText = MediaQuery.textScalerOf(context).scale(14) >= 21;
    final valueText = Text(
      value,
      textAlign: largeText ? TextAlign.start : TextAlign.end,
      style: Theme.of(context).textTheme.labelLarge,
    );
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 14),
      child:
          largeText
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [Text(label), const SizedBox(height: 6), valueText],
            )
          : Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(child: Text(label)),
                const SizedBox(width: 16),
                Flexible(child: valueText),
              ],
            ),
    );
  }
}
