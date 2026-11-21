import 'dart:async';

import 'package:material_ui/material_ui.dart';

import '../data/connection_state_service.dart';
import '../data/capability.dart';
import '../data/recovery_service.dart';
import '../data/screen_lock_advice_service.dart';
import 'app_controller.dart';
import 'app_theme.dart';
import 'connection_state_controller.dart';
import 'copy/app_copy.dart';
import 'copy/app_messages.dart';
import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'setup_components.dart';
import 'vault_components.dart';
import 'vault_identified_semantics.dart';
import 'vault_icon.dart';
import 'vault_semantic_ids.dart';

class ReadinessResultScreen extends StatefulWidget {
  const ReadinessResultScreen({
    super.key,
    required this.controller,
    required this.setupMode,
    required this.onDetails,
    required this.onOtherOptions,
    this.connectionState,
    this.screenLockAdvice = const PlatformScreenLockAdviceService(),
  });
  final ScreenLockAdviceService screenLockAdvice;
  final AppController controller;
  final RecoveryMode setupMode;
  final ConnectionStateController? connectionState;
  final VoidCallback onDetails, onOtherOptions;

  @override
  State<ReadinessResultScreen> createState() => _ReadinessResultScreenState();
}

class _ReadinessResultScreenState extends State<ReadinessResultScreen> {
  late Future<ScreenLockAdvice> _lockAdvice;
  @override
  void initState() {
    super.initState();
    _lockAdvice = widget.screenLockAdvice.read();
  }

  Future<void> recheck() async {
    final advice = widget.screenLockAdvice.read();
    setState(() {
      _lockAdvice = advice;
    });
    await Future.wait([
      widget.controller.runCapabilityProbe(),
      if (widget.connectionState case final connection?) connection.refresh(),
    ]);
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.connectionState ?? const AlwaysStoppedAnimation(0),
    builder: (context, _) => FutureBuilder<ScreenLockAdvice>(
      future: _lockAdvice,
      builder: (context, snapshot) {
        final controller = widget.controller;
        final available = controller.recoveryProfiles.isNotEmpty;
        final observation =
            widget.connectionState?.observation ??
            const ConnectionObservation.unknown(ConnectionSupport.staticOnly);
        final profile =
            controller.selectedProfile ??
            controller.signer.capability?.preferredRecoveryProfile;
        final protection = profile != null
            ? ModelCopy.capabilityProfileName(profile.wireId)
            : ModelCopy.capabilityStatus(
                controller.signer.capability?.status ??
                    CapabilityStatus.unverified,
              );
        final lock = snapshot.connectionState == ConnectionState.done
            ? snapshot.data ?? ScreenLockAdvice.unknown
            : ScreenLockAdvice.unknown;
        final facts = <_ReadinessFact>[
          _ReadinessFact(
            label: ScreenCopy.phoneScreenLock,
            value: lock == ScreenLockAdvice.set
                ? ScreenCopy.enabled
                : ScreenCopy.disabled,
            attention: lock == ScreenLockAdvice.notSet,
            needsManualCheck: lock == ScreenLockAdvice.unknown,
          ),
          _ReadinessFact.connection(
            label: ScreenCopy.wifi,
            setting: observation.wifi,
          ),
          _ReadinessFact.connection(
            label: ScreenCopy.cellular,
            setting: observation.cellular,
          ),
          _ReadinessFact.connection(
            label: ScreenCopy.bluetooth,
            setting: observation.bluetooth,
          ),
          _ReadinessFact.airplane(observation.airplaneMode),
        ];
        final checkedFacts = facts
            .where((fact) => !fact.needsManualCheck)
            .toList(growable: false);
        final manualFacts = facts
            .where((fact) => fact.needsManualCheck)
            .toList(growable: false);
        return SetupPage(
          title: ScreenCopy.readinessResult,
          backdrop: DecorationImage(
            image: const AssetImage('assets/figma/readiness-light.webp'),
            alignment: Alignment.topCenter,
            fit: BoxFit.fitWidth,
            opacity: Theme.of(context).brightness == Brightness.dark ? .12 : 1,
          ),
          onBack: () => unawaited(controller.goBack()),
          action: SetupButton(
            key: const ValueKey('protection-primary-action-dock'),
            label: available
                ? (widget.setupMode == RecoveryMode.restore
                      ? ScreenCopy.importWalletAction
                      : ScreenCopy.createWalletAction)
                : ScreenCopy.checkAgain,
            identifier: available
                ? (widget.setupMode == RecoveryMode.restore
                      ? VaultSemanticIds.setupRestore
                      : VaultSemanticIds.setupCreate)
                : VaultSemanticIds.setupCheckProtection,
            onPressed: available
                ? (controller.canAttemptRecovery
                      ? () => unawaited(
                          controller.launchRecovery(widget.setupMode),
                        )
                      : null)
                : (controller.busy ? null : () => unawaited(recheck())),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (controller.recoveryMessage case final message?) ...[
                Semantics(
                  liveRegion: true,
                  child: Text(
                    AppCopy.message(message),
                    style: setupBodyStyle(context),
                  ),
                ),
                if (message == AppMessage.recoveryScreenshotExposure)
                  TextButton(
                    onPressed: controller.canOpenRecoveryGuide
                        ? controller.reviewRecoveryWordExposure
                        : null,
                    child: const Text(ScreenCopy.recoveryWordsMayBeExposed),
                  ),
                const SizedBox(height: 16),
              ],
              const Center(child: VaultBrandMark(size: 80)),
              const SizedBox(height: 24),
              Text(
                available
                    ? ScreenCopy.phoneCanBeVault
                    : ScreenCopy.phoneCannotBeVault,
                semanticsLabel: available
                    ? ScreenCopy.phoneCanBeVault.replaceAll('\n', ' ')
                    : null,
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontFamily: VaultType.brandFamily,
                  fontSize: 36,
                  height: 1,
                  letterSpacing: -1.35,
                  color: Theme.of(context).colorScheme.onSurface,
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  VaultIcon(
                    available ? VaultGlyph.shieldCheck : VaultGlyph.shieldAlert,
                    size: 20,
                    color: available
                        ? context.secondaryText
                        : context.warningMark,
                  ),
                  const SizedBox(width: 8),
                  Flexible(
                    child: Text(
                      protection,
                      style: setupHeadingStyle(context)
                          .copyWith(color: context.secondaryText),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 32),
              if (checkedFacts.isNotEmpty)
                _ReadinessSection(
                  label: ScreenCopy.checkedByPhone,
                  children: [
                    for (final fact in checkedFacts)
                      ReadinessValueRow(
                        label: fact.label,
                        value: fact.value,
                        color: fact.attention
                            ? context.warningMark
                            : context.positiveText,
                        attention: fact.attention,
                      ),
                  ],
                ),
              if (manualFacts.isNotEmpty) ...[
                const SizedBox(height: 16),
                _ReadinessSection(
                  label: ScreenCopy.checkManually,
                  children: [
                    for (final fact in manualFacts)
                      ReadinessValueRow(
                        label: fact.label,
                        value: ScreenCopy.checkInSettings,
                        color: context.secondaryText,
                      ),
                  ],
                ),
              ],
              const SizedBox(height: 16),
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                runSpacing: 8,
                children: [
                  if (available)
                    TextButton(
                      onPressed: controller.busy
                          ? null
                          : () => unawaited(recheck()),
                      child: const Text(ScreenCopy.checkAgain),
                    ),
                  VaultIdentifiedSemantics(
                    identifier: VaultSemanticIds.setupProtectionDetails,
                    child: TextButton(
                      onPressed: widget.onDetails,
                      child: const Text(ScreenCopy.aboutThisCheck),
                    ),
                  ),
                ],
              ),
              if (available && widget.setupMode == RecoveryMode.create)
                VaultIdentifiedSemantics(
                  identifier: VaultSemanticIds.setupOtherOptions,
                  child: TextButton(
                    onPressed: controller.canAttemptRecovery
                        ? widget.onOtherOptions
                        : null,
                    child: Padding(
                      padding: const EdgeInsets.symmetric(vertical: 8),
                      child: Row(
                        children: [
                          Expanded(
                            child: Text(
                              ScreenCopy.extraSecurityOptions,
                              style: setupHeadingStyle(context),
                            ),
                          ),
                          const VaultIcon(VaultGlyph.chevronRight, size: 24),
                        ],
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    ),
  );
}

final class _ReadinessFact {
  const _ReadinessFact({
    required this.label,
    required this.value,
    required this.attention,
    required this.needsManualCheck,
  });

  factory _ReadinessFact.connection({
    required String label,
    required ConnectionSetting setting,
  }) => _ReadinessFact(
    label: label,
    value: switch (setting) {
      ConnectionSetting.off => ScreenCopy.disabled,
      ConnectionSetting.on => ScreenCopy.settingOn,
      ConnectionSetting.unknown => ScreenCopy.checkInSettings,
    },
    attention: setting == ConnectionSetting.on,
    needsManualCheck: setting == ConnectionSetting.unknown,
  );

  factory _ReadinessFact.airplane(ConnectionSetting setting) => _ReadinessFact(
    label: ScreenCopy.airplaneMode,
    value: switch (setting) {
      ConnectionSetting.on => ScreenCopy.settingOn,
      ConnectionSetting.off => ScreenCopy.settingOff,
      ConnectionSetting.unknown => ScreenCopy.checkInSettings,
    },
    attention: setting == ConnectionSetting.off,
    needsManualCheck: setting == ConnectionSetting.unknown,
  );

  final String label;
  final String value;
  final bool attention;
  final bool needsManualCheck;
}

class _ReadinessSection extends StatelessWidget {
  const _ReadinessSection({required this.label, required this.children});

  final String label;
  final List<Widget> children;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Text(
        label,
        style: setupBodyStyle(
          context,
          secondary: true,
        ).copyWith(fontWeight: FontWeight.w500),
      ),
      const SizedBox(height: 8),
      for (var index = 0; index < children.length; index++) ...[
        children[index],
        if (index != children.length - 1) const SizedBox(height: 12),
      ],
    ],
  );
}

/// Overflow stacks a complete protection name rather than squeezing either fact.
class ReadinessValueRow extends StatelessWidget {
  const ReadinessValueRow({
    super.key,
    required this.label,
    required this.value,
    required this.color,
    this.attention = false,
  });
  final String label, value;
  final Color color;
  final bool attention;
  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final style = setupHeadingStyle(context);
      double measure(String text) {
        final painter = TextPainter(
          text: TextSpan(text: text, style: style),
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout();
        final width = painter.width;
        painter.dispose();
        return width;
      }

      final stack =
          VaultFactRow.stacks(context, bounds.maxWidth) ||
          measure(label) + measure(value) + 16 + (attention ? 24 : 0) >
              bounds.maxWidth;
      final valueWidget = Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (attention) ...[
            VaultIcon(VaultGlyph.warning, size: 16, color: color),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Text(
              value,
              style: style.copyWith(color: color, fontWeight: FontWeight.w500),
              textAlign: stack ? TextAlign.start : TextAlign.end,
            ),
          ),
        ],
      );
      return MergeSemantics(
        child: stack
            ? Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(label, style: style),
                  const SizedBox(height: 4),
                  valueWidget,
                ],
              )
            : Row(
                children: [
                  Expanded(child: Text(label, style: style)),
                  const SizedBox(width: 16),
                  valueWidget,
                ],
              ),
      );
    },
  );
}
