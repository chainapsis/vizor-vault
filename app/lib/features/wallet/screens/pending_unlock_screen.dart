import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';
import '../../../core/design/motion/credential_page_motion.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_logo.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../widgets/credential_heading_layout.dart';
import '../widgets/credential_pin_layout.dart';
import '../widgets/pin_entry_widgets.dart';
import '../../../core/l10n/vault_l10n.dart';

/// Empty public paint while explicit Lock drains and native admits entry.
/// No editor, secret buffer, focus or credential operation exists here.
class PendingUnlockScreen extends StatefulWidget {
  const PendingUnlockScreen({super.key, this.onPresented, this.entryProgress});

  final VoidCallback? onPresented;
  final Animation<double>? entryProgress;

  @override
  State<PendingUnlockScreen> createState() => _PendingUnlockScreenState();
}

class _PendingUnlockScreenState extends State<PendingUnlockScreen> {
  @override
  void initState() {
    super.initState();
    // One frame has painted this opaque, value-free surface before another
    // frame boundary admits the optional foreground Lock optimization.
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      WidgetsBinding.instance.scheduleFrame();
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) widget.onPresented?.call();
    });
  }

  @override
  Widget build(BuildContext context) {
    final page = BlockSemantics(
      child: ExcludeSemantics(
        child: ExcludeFocus(
          child: IgnorePointer(
            child: StepScaffold(
              showBack: false,
              handlesSystemBack: false,
              body: CredentialPinLayout(
                unlock: true,
                heading: (context, width) => Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const VaultLogoMetal(size: VaultLogoMetal.promptSize),
                    const SizedBox(height: 28),
                    CredentialTitle('Vizor Vault', availableWidth: width),
                    const SizedBox(height: 10),
                    Text(
                      l10n.enterAVaultsPin,
                      textAlign: TextAlign.center,
                      style: context.type.body.copyWith(
                        color: context.colors.inkSecondary,
                      ),
                    ),
                  ],
                ),
                dots: const VaultPinDots(length: 0),
                status: Text('', style: context.type.footnote),
                keypad: VaultPinKeypad(
                  onDigit: (_) {},
                  onDelete: () {},
                  enabled: false,
                ),
                switches: [
                  ConstrainedBox(
                    constraints: const BoxConstraints(
                      minWidth: 96,
                      minHeight: 44,
                    ),
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 4,
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(
                              VaultIcons.password,
                              size: 16,
                              color: context.colors.inkTertiary,
                            ),
                            const SizedBox(width: 4),
                            Flexible(
                              child: Text(
                                l10n.useAPassword,
                                textAlign: TextAlign.center,
                                style: context.type.caption.copyWith(
                                  fontSize: 14,
                                  height: 16 / 14,
                                  fontWeight: FontWeight.w500,
                                  color: context.colors.inkTertiary,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ],
                switchExtent: (context, width) {
                  final text = TextPainter(
                    text: TextSpan(
                      text: l10n.useAPassword,
                      style: context.type.caption.copyWith(
                        fontSize: 14,
                        height: 16 / 14,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    textDirection: Directionality.of(context),
                    textScaler: MediaQuery.textScalerOf(context),
                  )..layout(maxWidth: (width - 44).clamp(1, double.infinity));
                  final extent = (text.height + 8)
                      .clamp(44, double.infinity)
                      .toDouble();
                  text.dispose();
                  return extent;
                },
                statusExtent: (_, _) => 96,
              ),
            ),
          ),
        ),
      ),
    );
    final progress = widget.entryProgress;
    // Keep the whole canvas opaque and the unused mark still. Only the empty
    // public keypad page follows the existing Lock animation.
    return VaultTaskFrame(
      backgroundColor: context.colors.canvas,
      // Three 44-point keys and two gaps. Reserve the bar, logo, status,
      // four keypad rows and password switch plus the scaled heading.
      minimum: Size(180, 574 + MediaQuery.textScalerOf(context).scale(54)),
      child: progress == null
          ? page
          : CredentialPagePose(
              opacity: progress,
              offset: Tween(
                begin: CredentialPageMotion.travel,
                end: 0.0,
              ).animate(progress),
              child: page,
            ),
    );
  }
}
