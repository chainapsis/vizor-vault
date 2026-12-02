import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import 'vault_icon.dart';

/// Public pool signs from Vizor Wallet's approved vector geometry.
class PoolIcon extends StatelessWidget {
  const PoolIcon({super.key, required this.shielded, this.size = 18});
  final bool shielded;
  final double size;

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: VaultIcon(
      shielded ? VaultGlyph.poolShield : VaultGlyph.poolTransparent,
      size: size,
      color: shielded ? context.colors.accent : context.colors.warnInk,
    ),
  );
}

/// Sits below the amount, with a verified pool name when one is material.
class PoolBadge extends StatelessWidget {
  const PoolBadge({super.key, required this.shielded, this.label});
  final bool shielded;
  final String? label;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      PoolIcon(shielded: shielded),
      const SizedBox(width: 4),
      Flexible(
        child: Text(
          label ?? (shielded ? 'Shielded' : 'Transparent'),
          style: context.type.callout.copyWith(
            color: shielded
                ? context.colors.inkSecondary
                : context.colors.warnInk,
            fontWeight: shielded ? null : FontWeight.w600,
          ),
        ),
      ),
    ],
  );
}

/// A pool's sign and name on a chip, as transaction details and movement
/// reviews show it. The transparent pool sits on the warning tint.
class PoolTag extends StatelessWidget {
  const PoolTag({super.key, required this.shielded, required this.label});

  final bool shielded;
  final String label;

  @override
  Widget build(BuildContext context) {
    final c = context.colors;
    return DecoratedBox(
      decoration: ShapeDecoration(
        color: shielded ? c.surfaceSunken : c.warnSoft,
        shape: const RoundedSuperellipseBorder(
          borderRadius: BorderRadius.all(Radius.circular(10)),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(7, 4, 9, 4),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            PoolIcon(shielded: shielded),
            const SizedBox(width: 4),
            Flexible(
              child: Text(
                label,
                style: context.type.callout.copyWith(
                  color: c.ink,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
