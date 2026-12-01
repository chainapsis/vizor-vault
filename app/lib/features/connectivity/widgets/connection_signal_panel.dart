import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/ascii_field.dart';

enum ConnectionSignal { active, observedOff, manual }

/// The decorative signal used in the Home warning and the offline check.
/// The caller supplies the state using the same facts as the visible text.
class ConnectionSignalPanel extends StatelessWidget {
  const ConnectionSignalPanel({
    super.key,
    required this.signal,
    this.height = 164,
  });

  final ConnectionSignal signal;
  final double height;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final (surface, ink, icon) = switch (signal) {
      ConnectionSignal.active => (
        colors.surface,
        colors.onWarn,
        VaultIcons.wifiAlert,
      ),
      ConnectionSignal.observedOff => (
        VaultColors.light.ok,
        Colors.white,
        VaultIcons.wifiOff,
      ),
      ConnectionSignal.manual => (
        colors.surfaceSunken,
        colors.inkSecondary,
        VaultIcons.info,
      ),
    };
    return ExcludeSemantics(
      child: ClipRSuperellipse(
        borderRadius: BorderRadius.circular(VaultRadius.card),
        child: AnimatedContainer(
          duration: VaultMotion.reduced(context)
              ? Duration.zero
              : VaultMotion.entrance,
          height: height,
          width: double.infinity,
          color: surface,
          child: Stack(
            alignment: Alignment.center,
            children: [
              if (signal == ConnectionSignal.observedOff)
                Positioned.fill(
                  child: OverflowBox(
                    alignment: Alignment.topCenter,
                    minHeight: height * 1.6,
                    maxHeight: height * 1.6,
                    child: AsciiField(
                      color: Colors.white.withValues(alpha: .37),
                      cell: 17,
                      threshold: .33,
                    ),
                  ),
                ),
              if (signal == ConnectionSignal.active)
                for (final (diameter, alpha) in [
                  (height * 1.34, .08),
                  (height * 1.0, .13),
                  (height * .73, .21),
                  (height * .50, .85),
                ])
                  Container(
                    width: diameter,
                    height: diameter,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: colors.warn.withValues(alpha: alpha),
                    ),
                  ),
              Icon(icon, color: ink, size: height < 150 ? 36 : 56),
            ],
          ),
        ),
      ),
    );
  }
}
