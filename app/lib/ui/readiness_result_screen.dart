import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../data/connection_state_service.dart';
import '../data/capability.dart';
import '../data/recovery_service.dart';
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

class ReadinessResultScreen extends StatelessWidget {
  const ReadinessResultScreen({
    super.key,
    required this.controller,
    required this.setupMode,
    required this.onDetails,
    required this.onOtherOptions,
    this.connectionState,
  });
  final AppController controller;
  final RecoveryMode setupMode;
  final ConnectionStateController? connectionState;
  final VoidCallback onDetails, onOtherOptions;

  Future<void> recheck() async => Future.wait([
    controller.runCapabilityProbe(),
    if (connectionState != null) connectionState!.refresh(),
  ]);

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: connectionState ?? const AlwaysStoppedAnimation(0),
    builder: (context, _) {
      final available = controller.recoveryProfiles.isNotEmpty;
      final observation =
          connectionState?.observation ??
          const ConnectionObservation.unknown(ConnectionSupport.staticOnly);
      final states = [
        observation.wifi,
        observation.cellular,
        observation.bluetooth,
      ];
      final confirmed =
          states.where((value) => value == ConnectionSetting.off).length +
          (available ? 1 : 0);
      final profile =
          controller.selectedProfile ??
          controller.signer.capability?.preferredRecoveryProfile;
      final protection = profile != null
          ? ModelCopy.capabilityProfileName(profile.wireId)
          : ModelCopy.capabilityStatus(
              controller.signer.capability?.status ??
                  CapabilityStatus.unverified,
            );
      return SetupPage(
        title: ScreenCopy.readinessResult,
        onBack: () => unawaited(controller.goBack()),
        action: SetupButton(
          key: const ValueKey('protection-primary-action-dock'),
          label: available
              ? (setupMode == RecoveryMode.restore
                    ? ScreenCopy.importWalletAction
                    : ScreenCopy.createWalletAction)
              : ScreenCopy.checkAgain,
          identifier: available
              ? (setupMode == RecoveryMode.restore
                    ? VaultSemanticIds.setupRestore
                    : VaultSemanticIds.setupCreate)
              : VaultSemanticIds.setupCheckProtection,
          onPressed: available
              ? (controller.canAttemptRecovery
                    ? () => unawaited(controller.launchRecovery(setupMode))
                    : null)
              : (controller.busy ? null : () => unawaited(recheck())),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Center(
              child: SizedBox(
                width: 176,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    SizedBox(
                      width: 176,
                      height: 88,
                      child: CustomPaint(
                        painter: ReadinessGauge(
                          share: available ? confirmed / 4 : .12,
                          color: available
                              ? context.positiveText
                              : context.warningMark,
                          track: context.raisedSurface,
                        ),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!available) ...[
                          VaultIcon(
                            VaultGlyph.warning,
                            size: 16,
                            color: context.warningMark,
                          ),
                          const SizedBox(width: 8),
                        ],
                        Flexible(
                          child: Text(
                            available
                                ? ScreenCopy.readinessGood
                                : ScreenCopy.readinessNotReady,
                            textAlign: TextAlign.center,
                            style: setupHeadingStyle(context).copyWith(
                              color: available
                                  ? context.positiveText
                                  : context.warningMark,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 8),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 260),
                child: Text(
                  available
                      ? ScreenCopy.phoneCanBeVault
                      : ScreenCopy.phoneCannotBeVault,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    fontFamily: VaultType.brandFamily,
                    fontSize: 36,
                    height: 1,
                    letterSpacing: -1.35,
                    color: Theme.of(context).colorScheme.onSurface,
                  ),
                ),
              ),
            ),
            const SizedBox(height: 44),
            for (var i = 0; i < states.length; i++)
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: ReadinessValueRow(
                  label: [
                    ScreenCopy.wifi,
                    ScreenCopy.cellular,
                    ScreenCopy.bluetooth,
                  ][i],
                  value: switch (states[i]) {
                    ConnectionSetting.off => ScreenCopy.disabled,
                    ConnectionSetting.on => ScreenCopy.settingOn,
                    _ => ScreenCopy.checkInSettings,
                  },
                  color: states[i] == ConnectionSetting.off
                      ? context.positiveText
                      : states[i] == ConnectionSetting.on
                      ? context.warningMark
                      : context.secondaryText,
                  attention: states[i] == ConnectionSetting.on,
                ),
              ),
            ReadinessValueRow(
              label: ScreenCopy.deviceProtected,
              value: protection,
              color: available ? context.positiveText : context.warningMark,
              attention: !available,
            ),
            const SizedBox(height: 40),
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
                    onPressed: onDetails,
                    child: const Text(ScreenCopy.seeDetails),
                  ),
                ),
              ],
            ),
            if (available && setupMode == RecoveryMode.create)
              VaultIdentifiedSemantics(
                identifier: VaultSemanticIds.setupOtherOptions,
                child: TextButton(
                  onPressed: controller.canAttemptRecovery
                      ? onOtherOptions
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
            if (controller.recoveryMessage case final message?) ...[
              const SizedBox(height: 16),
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
            ],
          ],
        ),
      );
    },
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

class ReadinessGauge extends CustomPainter {
  const ReadinessGauge({
    required this.share,
    required this.color,
    required this.track,
  });
  final double share;
  final Color color, track;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Rect.fromLTWH(10, 10, size.width - 20, (size.height - 10) * 2);
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 20
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(rect, math.pi, math.pi, false, paint..color = track);
    canvas.drawArc(
      rect,
      math.pi,
      math.pi * share.clamp(0, 1),
      false,
      paint..color = color,
    );
  }

  @override
  bool shouldRepaint(ReadinessGauge oldDelegate) =>
      share != oldDelegate.share ||
      color != oldDelegate.color ||
      track != oldDelegate.track;
}
