// Layout adapted from Nikita's lib/features/home/home_screen.dart.
import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/ascii_field.dart';
import '../../../core/design/motion/reveal.dart';
import '../../../core/design/motion/swap.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

/// The ordinary Home composition. The scanner still owns its native
/// admission, privacy and closing outside this presentation.
class HomeContent extends StatelessWidget {
  const HomeContent({
    super.key,
    required this.name,
    required this.avatar,
    required this.onSettings,
    required this.onScan,
    required this.onConnect,
    required this.onAddress,
    this.animateEntrance = true,
    this.scanBusy = false,
    this.scrollStorageKey,
    this.passphraseClose,
    this.testnet = false,
    this.warning,
    this.admittedWithRisk = false,
    this.hasNetworkPath = false,
    this.reminder,
    this.unavailable,
  });

  final String name;
  final Widget avatar;
  final VoidCallback? onSettings;
  final VoidCallback? onScan;
  final VoidCallback? onConnect;
  final VoidCallback? onAddress;
  final VoidCallback? passphraseClose;
  final bool testnet, animateEntrance, scanBusy;
  final PageStorageKey<Object>? scrollStorageKey;
  final VoidCallback? warning;
  final bool admittedWithRisk;
  final bool hasNetworkPath;
  final Widget? reminder;
  final Widget? unavailable;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final type = context.type;
    final availableHeight =
        MediaQuery.sizeOf(context).height -
        MediaQuery.paddingOf(context).vertical;
    final compactNotices =
        availableHeight <= 812 && (warning != null || reminder != null);
    final bothNotices = compactNotices && warning != null && reminder != null;
    return ColoredBox(
      color: colors.canvas,
      child: Stack(
        children: [
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            height: MediaQuery.sizeOf(context).height * .36,
            child: AsciiField(
              color: colors.ink.withValues(alpha: .14),
              quietTop: MediaQuery.paddingOf(context).top + VaultSpace.md,
            ),
          ),
          SafeArea(
            child: LayoutBuilder(
              builder: (context, bounds) => SingleChildScrollView(
                key: scrollStorageKey,
                physics: const ClampingScrollPhysics(),
                child: ConstrainedBox(
                  constraints: BoxConstraints(minHeight: bounds.maxHeight),
                  child: Padding(
                    padding: EdgeInsets.fromLTRB(
                      24,
                      bothNotices
                          ? 16
                          : compactNotices
                          ? 23
                          : 39,
                      24,
                      16,
                    ),
                    child: Column(
                      mainAxisAlignment: MainAxisAlignment.spaceBetween,
                      children: [
                        Column(
                          children: [
                            Reveal(
                              enabled: animateEntrance,
                              child: Column(
                                children: [
                                  Stack(
                                    alignment: Alignment.topCenter,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 52,
                                        ),
                                        child: Column(
                                          mainAxisSize: MainAxisSize.min,
                                          children: [
                                            SizedBox.square(
                                              dimension: 40,
                                              child: avatar,
                                            ),
                                            const SizedBox(height: 12),
                                            Semantics(
                                              identifier: VaultSemanticIds
                                                  .homeWalletName,
                                              label: name,
                                              excludeSemantics: true,
                                              child: Swap(
                                                child: Text(
                                                  name,
                                                  key: ValueKey(name),
                                                  textAlign: TextAlign.center,
                                                  style: type.headline,
                                                ),
                                              ),
                                            ),
                                            if (testnet) ...[
                                              const SizedBox(height: 4),
                                              Text(
                                                'Testnet',
                                                style: type.footnote.copyWith(
                                                  color: colors.warnInk,
                                                ),
                                              ),
                                            ],
                                          ],
                                        ),
                                      ),
                                      Positioned(
                                        top: 13,
                                        right: -4,
                                        child: Pressable(
                                          identifier:
                                              VaultSemanticIds.settingsEntry,
                                          semanticLabel: 'Settings',
                                          scale: .92,
                                          onPressed: onSettings,
                                          builder: (context, pressed) =>
                                              SizedBox.square(
                                                dimension: 48,
                                                child: Center(
                                                  child: AnimatedContainer(
                                                    duration: const Duration(
                                                      milliseconds: 140,
                                                    ),
                                                    width: 40,
                                                    height: 40,
                                                    decoration: BoxDecoration(
                                                      color: colors.isDark
                                                          ? (pressed
                                                                ? colors
                                                                      .surfacePressed
                                                                : colors
                                                                      .surface)
                                                          : (pressed
                                                                ? colors.surface
                                                                : colors
                                                                      .canvas),
                                                      shape: BoxShape.circle,
                                                      boxShadow: colors.isDark
                                                          ? null
                                                          : VaultShadows
                                                                .surface,
                                                    ),
                                                    child: Icon(
                                                      VaultIcons.settings,
                                                      size: 22,
                                                      color: colors.ink,
                                                    ),
                                                  ),
                                                ),
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (passphraseClose != null)
                                    Wrap(
                                      alignment: WrapAlignment.center,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      children: [
                                        Text(
                                          'Closes when Vault locks.',
                                          style: type.callout.copyWith(
                                            color: colors.inkSecondary,
                                          ),
                                        ),
                                        Pressable(
                                          semanticLabel:
                                              'Close hidden vault now',
                                          onPressed: passphraseClose,
                                          child: Padding(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 8,
                                            ),
                                            child: Text(
                                              'Close now',
                                              style: type.callout.copyWith(
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  if (warning != null) ...[
                                    SizedBox(
                                      height: admittedWithRisk ? 14 : 16,
                                    ),
                                    _NetworkNotice(
                                      onPressed: warning!,
                                      admitted: admittedWithRisk,
                                      hasNetworkPath: hasNetworkPath,
                                    ),
                                  ],
                                ],
                              ),
                            ),
                            SizedBox(
                              height: bothNotices
                                  ? 12
                                  : compactNotices
                                  ? 16
                                  : warning == null
                                  ? 36
                                  : 24,
                            ),
                            if (unavailable != null)
                              SizedBox(height: 320, child: unavailable)
                            else
                              ExcludeSemantics(
                                child: SizedBox(
                                  key: const ValueKey('home-lock-artwork'),
                                  width: bothNotices
                                      ? 150
                                      : compactNotices
                                      ? 186
                                      : 228,
                                  height: bothNotices
                                      ? 188
                                      : compactNotices
                                      ? 234
                                      : 286,
                                  child: const CustomPaint(
                                    painter: _FlatLock(),
                                  ),
                                ),
                              ),
                            if (unavailable == null) ...[
                              SizedBox(
                                height: bothNotices
                                    ? 22
                                    : compactNotices
                                    ? 47
                                    : 71,
                              ),
                              Reveal(
                                enabled: animateEntrance,
                                index: 1,
                                child: SizedBox(
                                  width: 243,
                                  child: Stack(
                                    alignment: Alignment.centerRight,
                                    children: [
                                      VaultButton(
                                        label: 'Scan request',
                                        identifier:
                                            VaultSemanticIds.actionScanRequest,
                                        onPressed: onScan,
                                      ),
                                      if (scanBusy)
                                        const PositionedDirectional(
                                          end: 12,
                                          child: IgnorePointer(
                                            child: SizedBox.square(
                                              dimension: 16,
                                              child: CircularProgressIndicator(
                                                key: ValueKey(
                                                  'home-scan-progress',
                                                ),
                                                strokeWidth: 2,
                                              ),
                                            ),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                            if (reminder != null)
                              Padding(
                                padding: const EdgeInsets.only(top: 16),
                                child: reminder!,
                              ),
                          ],
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 16),
                          child: Reveal(
                            enabled: animateEntrance,
                            index: 2,
                            child: Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Expanded(
                                  child: _ActionCard(
                                    icon: VaultIcons.qrCode,
                                    label: 'Connect Vizor Wallet',
                                    identifier:
                                        VaultSemanticIds.homeConnectWallet,
                                    onPressed: onConnect,
                                  ),
                                ),
                                const SizedBox(width: 11),
                                Expanded(
                                  child: _ActionCard(
                                    icon: VaultIcons.download,
                                    label: 'My address',
                                    identifier:
                                        VaultSemanticIds.homeShowMyAddress,
                                    onPressed: onAddress,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _ActionCard extends StatelessWidget {
  const _ActionCard({
    required this.icon,
    required this.label,
    required this.identifier,
    required this.onPressed,
  });

  final IconData icon;
  final String label;
  final String identifier;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final enabled = onPressed != null;
    final foreground = enabled ? c.ink : c.inkSecondary;
    return Pressable(
      identifier: identifier,
      semanticLabel: label,
      onPressed: onPressed,
      builder: (context, pressed) => AnimatedContainer(
        duration: const Duration(milliseconds: 140),
        constraints: const BoxConstraints(minHeight: 134),
        decoration: ShapeDecoration(
          color: !enabled
              ? c.surfaceSunken
              : pressed
              ? c.surfacePressed
              : c.surface,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          shadows: enabled ? VaultShadows.raised(c) : null,
        ),
        child: Stack(
          children: [
            Align(
              heightFactor: 1,
              alignment: AlignmentDirectional.bottomStart,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 58, 16, 17),
                child: Text(
                  label,
                  style: context.type.body.copyWith(
                    color: foreground,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ),
            PositionedDirectional(
              top: 14,
              end: 14,
              child: Icon(icon, size: 24, color: foreground),
            ),
          ],
        ),
      ),
    );
  }
}

class _NetworkNotice extends StatelessWidget {
  const _NetworkNotice({
    required this.onPressed,
    required this.admitted,
    required this.hasNetworkPath,
  });
  final VoidCallback onPressed;
  final bool admitted;
  final bool hasNetworkPath;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    final title = hasNetworkPath
        ? (admitted
              ? 'Connected to a network'
              : 'This phone is connected to a network')
        : 'Turn off active connections first';
    final subtitle = admitted
        ? 'Until Vault locks'
        : 'Turn on Airplane mode before you sign.';
    return Pressable(
      identifier: admitted
          ? VaultSemanticIds.homeConnectionNotice
          : VaultSemanticIds.homeConnectionWarning,
      semanticLabel: '$title. $subtitle',
      scale: admitted ? .97 : .98,
      onPressed: onPressed,
      child: Container(
        width: admitted ? null : double.infinity,
        padding: EdgeInsets.symmetric(
          horizontal: admitted ? 14 : 16,
          vertical: admitted ? 6 : 12,
        ),
        decoration: ShapeDecoration(
          color: c.warnSoft,
          shape: RoundedSuperellipseBorder(
            borderRadius: BorderRadius.circular(admitted ? 16 : 20),
          ),
        ),
        child: Text.rich(
          TextSpan(
            children: [
              WidgetSpan(
                alignment: PlaceholderAlignment.middle,
                child: Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: SizedBox.square(
                    dimension: 8,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: c.warnInk,
                        shape: BoxShape.circle,
                      ),
                    ),
                  ),
                ),
              ),
              TextSpan(
                text: title,
                style: TextStyle(color: c.ink, fontWeight: FontWeight.w600),
              ),
              TextSpan(text: admitted ? ' · $subtitle' : '\n$subtitle'),
            ],
            style: context.type.callout.copyWith(color: c.inkSecondary),
          ),
          textAlign: TextAlign.center,
        ),
      ),
    );
  }
}

/// A static silhouette in the reference model's framing box.
class _FlatLock extends CustomPainter {
  const _FlatLock();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 228, size.height / 286);
    final paint = Paint()
      ..color = const Color(0xFF929596)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 27;
    final shackle = Path()
      ..moveTo(50, 151)
      ..lineTo(50, 79)
      ..cubicTo(50, -6, 178, -6, 178, 79)
      ..lineTo(178, 151);
    canvas.drawPath(shackle, paint);
    paint
      ..style = PaintingStyle.fill
      ..color = const Color(0xFF202222);
    final body = Path()
      ..moveTo(16, 135)
      ..lineTo(212, 135)
      ..lineTo(228, 149)
      ..lineTo(228, 271)
      ..lineTo(215, 282)
      ..lineTo(13, 282)
      ..lineTo(0, 271)
      ..lineTo(0, 149)
      ..close();
    canvas.drawPath(body, paint);
    paint.color = const Color(0xFF414444);
    canvas.drawPath(
      Path()
        ..moveTo(16, 135)
        ..lineTo(212, 135)
        ..lineTo(228, 149)
        ..lineTo(114, 172)
        ..lineTo(0, 149)
        ..close(),
      paint,
    );
    canvas.restore();
  }

  @override
  bool shouldRepaint(_FlatLock oldDelegate) => false;
}

class PassphraseWalletAvatar extends StatelessWidget {
  const PassphraseWalletAvatar({super.key});

  @override
  Widget build(BuildContext context) => Container(
    width: 40,
    height: 40,
    decoration: BoxDecoration(
      color: context.colors.darkCard,
      shape: BoxShape.circle,
    ),
    child: Icon(
      VaultIcons.password,
      size: 22,
      color: context.colors.onDarkCard,
    ),
  );
}
