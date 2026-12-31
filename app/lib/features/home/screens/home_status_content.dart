// Current develop UI retained for Home states awaiting design.
import 'package:material_ui/material_ui.dart';

import '../../../core/design/widgets/vault_circular_button.dart';

import '../../../core/design/widgets/vault_identity.dart';
import '../../wallet/widgets/testnet_badge.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/pressable.dart';
import '../../../core/design/widgets/ascii_field.dart';
import '../../../core/design/motion/reveal.dart';
import '../../../core/design/motion/swap.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../widgets/home_shortcut_cards.dart';

/// The current Home surface while a Vault-only status or notice is shown.
/// Native admission, privacy and closing remain owned by the caller.
class HomeStatusContent extends StatelessWidget {
  const HomeStatusContent({
    super.key,
    required this.name,
    required this.avatar,
    required this.onSettings,
    required this.onScan,
    required this.onConnect,
    required this.onAddress,
    this.animateEntrance = true,
    this.preview = false,
    this.scanBusy = false,
    this.scrollStorageKey,
    this.isTestnet = false,
    this.unavailable,
  });

  final bool preview;
  final String name;
  final Widget avatar;
  final VoidCallback? onSettings;
  final VoidCallback? onScan;
  final VoidCallback? onConnect;
  final VoidCallback? onAddress;
  final bool isTestnet;
  final bool animateEntrance, scanBusy;
  final PageStorageKey<Object>? scrollStorageKey;
  final Widget? unavailable;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    final type = context.type;
    return ColoredBox(
      color: colors.canvas,
      child: Stack(
        children: [
          if (!preview)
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
                    padding: EdgeInsets.fromLTRB(24, 39, 24, 16),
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
                                            if (VaultIdentityScope.maybeOf(
                                                  context,
                                                )?.shortId
                                                case final id?) ...[
                                              const SizedBox(height: 2),
                                              VaultShortId(value: id),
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
                                              VaultCircularButton(
                                                animated: true,
                                                decoration: BoxDecoration(
                                                  color: colors.isDark
                                                      ? (pressed
                                                            ? colors
                                                                  .surfacePressed
                                                            : colors.surface)
                                                      : (pressed
                                                            ? colors.surface
                                                            : colors.canvas),
                                                  shape: BoxShape.circle,
                                                  boxShadow: colors.isDark
                                                      ? null
                                                      : VaultShadows.surface,
                                                ),
                                                child: Icon(
                                                  VaultIcons.settings,
                                                  size: 22,
                                                  color: colors.ink,
                                                ),
                                              ),
                                        ),
                                      ),
                                    ],
                                  ),
                                  if (isTestnet)
                                    ConstrainedBox(
                                      constraints: const BoxConstraints(
                                        minHeight: 44,
                                      ),
                                      child: Center(
                                        child: Wrap(
                                          alignment: WrapAlignment.center,
                                          crossAxisAlignment:
                                              WrapCrossAlignment.center,
                                          spacing: 8,
                                          runSpacing: 4,
                                          children: [
                                            if (isTestnet) const TestnetBadge(),
                                          ],
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            const SizedBox(height: 36),
                            if (unavailable != null)
                              SizedBox(height: 320, child: unavailable)
                            else
                              ExcludeSemantics(
                                child: SizedBox(
                                  key: const ValueKey('home-lock-artwork'),
                                  width: 228,
                                  height: 286,
                                  child: const CustomPaint(
                                    painter: _FlatLock(),
                                  ),
                                ),
                              ),
                            if (unavailable == null) ...[
                              SizedBox(height: 71),
                              Reveal(
                                enabled: animateEntrance,
                                index: 1,
                                child: SizedBox(
                                  width: 243,
                                  child: Stack(
                                    alignment: Alignment.centerRight,
                                    children: [
                                      VaultButton(
                                        label: scanBusy
                                            ? 'Preparing scanner…'
                                            : 'Scan request',
                                        identifier:
                                            VaultSemanticIds.actionScanRequest,
                                        onPressed: onScan,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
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
                                  child: HomeStatusShortcutCard(
                                    icon: VaultIcons.qrCode,
                                    label: 'Connect Vizor Wallet',
                                    identifier:
                                        VaultSemanticIds.homeConnectWallet,
                                    onPressed: onConnect,
                                  ),
                                ),
                                const SizedBox(width: 11),
                                Expanded(
                                  child: HomeStatusShortcutCard(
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

/// A static silhouette in the reference model's framing box.
class _FlatLock extends CustomPainter {
  const _FlatLock();

  @override
  void paint(Canvas canvas, Size size) {
    canvas.save();
    canvas.scale(size.width / 228, size.height / 286);
    final paint = Paint()
      ..color = VaultColors.lockShackle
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
      ..color = VaultColors.lockBody;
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
    paint.color = VaultColors.lockEdge;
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
