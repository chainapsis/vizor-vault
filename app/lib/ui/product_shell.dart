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
import 'vault_problem.dart';

class ProductShell extends StatelessWidget {
  const ProductShell({super.key, required this.controller, this.cameraBuilder});

  final AppController controller;
  final CameraBuilder? cameraBuilder;

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: controller,
    builder: (context, _) => PopScope(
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
                        onPressed: controller.busy
                            ? null
                            : controller.refreshInventory,
                        child: const Text('Inspect storage again'),
                      ),
                    const SizedBox(height: 12),
                    if (problem.canInspect)
                      OutlinedButton(
                        onPressed: controller.canOpenRecoveryGuide
                            ? controller.openRecoveryGuide
                            : null,
                        child: const Text('Review recovery steps'),
                      )
                    else
                      FilledButton(
                        onPressed: controller.canOpenRecoveryGuide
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
          builder: (context, constraints) => SingleChildScrollView(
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
                    const _SignetMark(size: 108),
                    const SizedBox(height: 32),
                    Text(
                      'Your signature,\nkept apart',
                      style: Theme.of(context).textTheme.displaySmall,
                    ),
                    const SizedBox(height: 18),
                    Text(
                      'Review requests received from Vizor by QR. This app never syncs, broadcasts, or shows online wallet activity.',
                      style: Theme.of(context).textTheme.bodyLarge,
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
                onChanged: (value) => widget.controller.setPreparationItem(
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
                icon: capability == null
                    ? Icons.shield_outlined
                    : Icons.gpp_maybe_outlined,
                eyebrow: 'Protection status',
                title:
                    capability?.observationTitle ??
                    'Check this phone before continuing',
                body: capability?.custodyMessage ?? 'The check uses a temporary key. It does not create a wallet or read a recovery phrase.',
              ),
              const SizedBox(height: 28),
              if (capability case final result?) ...[
                _CapabilityReport(assessment: result),
                const SizedBox(height: 20),
                if (controller.recoveryProfiles.isEmpty)
                  const _UnavailableNotice(
                    title: 'Required protection unavailable',
                    body: 'Vault setup needs an observed native protection profile on this phone.',
                  )
                else
                  _RecoveryControls(controller: controller),
                const SizedBox(height: 20),
              ],
              FilledButton.icon(
                onPressed: controller.busy
                    ? null
                    : controller.runCapabilityProbe,
                icon: controller.busy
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
                  onPressed: controller.busy
                      ? null
                      : controller.openLimitedShell,
                  child: const Text('Open limited preview'),
                ),
                const SizedBox(height: 10),
                Text(
                  'The preview contains no active vault and cannot sign.',
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.bodySmall
                      ?.copyWith(color: context.secondaryText),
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
              onSelected: controller.busy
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
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(color: context.secondaryText),
      ),
      const SizedBox(height: 20),
      FilledButton(
        onPressed: controller.canAttemptRecovery
            ? () => controller.launchRecovery(RecoveryMode.create)
            : null,
        child: const Text('Create vault'),
      ),
      const SizedBox(height: 10),
      OutlinedButton(
        onPressed: controller.canAttemptRecovery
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
      const SettingsScreen(),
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
        onDestinationSelected: controller.busy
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
    child: ListView(
      children: [
        const SizedBox(height: 12),
        Text(
          'Offline signer',
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 48),
        Center(
          child: _SignetMark(size: 132, muted: !controller.hasLockedVault),
        ),
        const SizedBox(height: 26),
        Text(
          controller.hasLockedVault
              ? 'Vault locked'
              : 'Set up your offline vault',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.headlineSmall,
        ),
        const SizedBox(height: 10),
        Text(
          controller.hasLockedVault
              ? 'Stored with ${_profileLabel(controller.inventory?.profile)}. Protected access uses native controls. Physical-device validation is pending. Use test accounts only.'
              : 'Create a new recovery phrase or restore your backup using this phone’s native controls.',
          textAlign: TextAlign.center,
          style: Theme.of(context).textTheme.bodyLarge,
        ),
        const SizedBox(height: 38),
        if (!controller.hasLockedVault) ...[
          OutlinedButton(
            onPressed: controller.busy ? null : controller.goBack,
            child: const Text('Set up a vault'),
          ),
          const SizedBox(height: 20),
        ],
        if (controller.recoveryMessage case final message?) ...[
          Text(message, style: Theme.of(context).textTheme.bodyMedium),
          const SizedBox(height: 20),
        ],
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.qr_code_scanner),
          title: const Text('Scan signing request'),
          subtitle: const Text('Review a request for this account from Vizor'),
          trailing: const Icon(Icons.chevron_right),
          enabled: controller.hasLockedVault && !controller.busy,
          onTap: controller.hasLockedVault && !controller.busy
              ? controller.openRequestReview
              : null,
        ),
        const Divider(height: 1),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.qr_code_2),
          title: const Text('Show account QR'),
          subtitle: const Text(
            'Share viewing access with your intended companion',
          ),
          trailing: const Icon(Icons.chevron_right),
          enabled: controller.hasLockedVault && !controller.busy,
          onTap: controller.hasLockedVault && !controller.busy
              ? controller.openAccountReveal
              : null,
        ),
        const Divider(height: 1),
        ListTile(
          contentPadding: EdgeInsets.zero,
          leading: const Icon(Icons.shield_outlined),
          title: const Text('Check receive address'),
          subtitle: const Text('Verify a receive address against this vault'),
          trailing: const Icon(Icons.chevron_right),
          enabled: controller.hasLockedVault && !controller.busy,
          onTap: controller.hasLockedVault && !controller.busy
              ? controller.openAddressCheck
              : null,
        ),
        const SizedBox(height: 28),
        Text(
          'Development evidence',
          style: Theme.of(context).textTheme.labelMedium,
        ),
        const SizedBox(height: 10),
        _ActionRow(
          icon: Icons.science_outlined,
          title: 'Open synthetic review',
          detail: 'Exercise the bounded QR and immutable review path',
          onTap: controller.openSyntheticReview,
        ),
      ],
    ),
  );
}

class SecurityScreen extends StatelessWidget {
  const SecurityScreen({super.key, required this.controller});

  final AppController controller;

  @override
  Widget build(BuildContext context) {
    final assessment = controller.signer.capability;
    return _Page(
      child: ListView(
        children: [
          const SizedBox(height: 12),
          Text('Security', style: Theme.of(context).textTheme.headlineSmall),
          const SizedBox(height: 8),
          Text(
            'This phone has not passed physical-device validation. Use test accounts only.',
            style: Theme.of(context).textTheme.bodyLarge,
          ),
          const SizedBox(height: 28),
          if (assessment != null) _CapabilityReport(assessment: assessment),
          const SizedBox(height: 20),
          _UnavailableNotice(
            title: controller.hasLockedVault
                ? 'Vault stored on this phone'
                : 'No confirmed vault',
            body: controller.hasLockedVault
                ? 'Protection: ${_profileLabel(controller.inventory?.profile)}. Authenticate separately to view recovery words.'
                : 'Create or restore a vault from Device protection. Recovery words stay in native controls.',
          ),
          const SizedBox(height: 16),
          if (controller.hasLockedVault) ...[
            OutlinedButton.icon(
              onPressed: controller.busy ? null : controller.openPhraseView,
              icon: const Icon(Icons.key_outlined),
              label: const Text('View recovery words'),
            ),
            const SizedBox(height: 16),
            TextButton(
              onPressed: controller.canOpenRecoveryGuide
                  ? () => controller.openRecoveryGuide(
                      topic: RecoveryTopic.phraseExposure,
                    )
                  : null,
              child: const Text('My recovery words may be exposed'),
            ),
            const SizedBox(height: 16),
          ],
          OutlinedButton(
            onPressed: controller.busy ? null : controller.runCapabilityProbe,
            child: const Text('Inspect again'),
          ),
          if (controller.canOpenRetirement) ...[
            const SizedBox(height: 28),
            TextButton(
              onPressed: controller.openRetirement,
              child: const Text('Remove wallet from this phone'),
            ),
          ],
        ],
      ),
    );
  }
}

String _profileLabel(String? id) => switch (id) {
  'android-strongbox' => 'StrongBox',
  'android-tee' => 'trusted environment',
  'ios-keychain-user-presence' => 'device-only Keychain',
  _ => 'unverified protection',
};

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) => _Page(
    child: ListView(
      children: [
        const SizedBox(height: 12),
        Text('Settings', style: Theme.of(context).textTheme.headlineSmall),
        const SizedBox(height: 28),
        const _SettingRow(label: 'Network', value: 'Testnet fixture only'),
        const Divider(height: 1),
        const _SettingRow(label: 'Product transport', value: 'QR only'),
        const Divider(height: 1),
        const _SettingRow(
          label: 'App capability',
          value: 'Ordinary testnet signing',
        ),
        const Divider(height: 1),
        const _SettingRow(
          label: 'Key access',
          value: 'Device authentication for each protected action',
        ),
        const SizedBox(height: 20),
        const Text(
          'Use this phone’s screen lock to restrict access to the app. There is no separate app PIN. Leaving the app clears private presentations; device authentication is still required for each protected action.',
        ),
        const SizedBox(height: 28),
        const _UnavailableNotice(
          title: 'Offline updates are not configured',
          body: 'Installation identity, update continuity, and rollback protection still require separate Android and iOS acceptance.',
        ),
      ],
    ),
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

class _SignetMark extends StatelessWidget {
  const _SignetMark({required this.size, this.muted = false});

  final double size;
  final bool muted;

  @override
  Widget build(BuildContext context) {
    final border = Theme.of(context).colorScheme.outline;
    return Semantics(
      label: muted ? 'Signing unavailable' : 'Offline signer mark',
      child: SizedBox.square(
        dimension: size,
        child: CustomPaint(
          painter: _SignetPainter(
            border: border,
            face: context.groupedSurface,
            muted: muted,
          ),
        ),
      ),
    );
  }
}

class _SignetPainter extends CustomPainter {
  const _SignetPainter({
    required this.border,
    required this.face,
    required this.muted,
  });

  final Color border;
  final Color face;
  final bool muted;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide / 2;
    canvas.drawCircle(center, radius - 2, Paint()..color = face);
    canvas.drawCircle(
      center,
      radius - 3,
      Paint()
        ..color = border
        ..style = PaintingStyle.stroke
        ..strokeWidth = 2,
    );
    canvas.drawCircle(
      center,
      radius * .66,
      Paint()
        ..color = border.withValues(alpha: .72)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
    canvas.drawLine(
      Offset(center.dx - radius * .27, center.dy),
      Offset(center.dx + radius * .27, center.dy),
      Paint()
        ..color = border
        ..strokeWidth = 2.2
        ..strokeCap = StrokeCap.round,
    );
    if (!muted) {
      canvas.drawArc(
        Rect.fromCircle(center: center, radius: radius - 3),
        -1.15,
        .72,
        false,
        Paint()
          ..color = AppColors.accent
          ..style = PaintingStyle.stroke
          ..strokeWidth = 4
          ..strokeCap = StrokeCap.round,
      );
    }
  }

  @override
  bool shouldRepaint(_SignetPainter oldDelegate) =>
      border != oldDelegate.border ||
      face != oldDelegate.face ||
      muted != oldDelegate.muted;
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
  Widget build(BuildContext context) => Card(
    child: Padding(
      padding: const EdgeInsets.all(18),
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
      ),
    ),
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
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => ListTile(
    contentPadding: EdgeInsets.zero,
    minTileHeight: 64,
    leading: Icon(icon),
    title: Text(title, style: Theme.of(context).textTheme.titleMedium),
    subtitle: Text(detail),
    trailing: const Icon(Icons.chevron_right),
    onTap: onTap,
  );
}

class _SettingRow extends StatelessWidget {
  const _SettingRow({required this.label, required this.value});

  final String label;
  final String value;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 18),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(child: Text(label)),
        const SizedBox(width: 16),
        Flexible(
          child: Text(
            value,
            textAlign: TextAlign.end,
            style: Theme.of(context).textTheme.labelLarge,
          ),
        ),
      ],
    ),
  );
}
