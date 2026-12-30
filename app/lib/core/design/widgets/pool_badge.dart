import 'package:material_ui/material_ui.dart';

import '../../copy/screen_copy.dart';
import '../theme/theme.dart';
import 'vault_icon.dart';
import '../../l10n/vault_l10n.dart';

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

class PostQuantumPoolIcon extends StatelessWidget {
  const PostQuantumPoolIcon({super.key});

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: VaultIcon(
      VaultGlyph.poolPostQuantum,
      size: 18,
      color: context.colors.ink,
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
      if (label == ScreenCopy.postQuantumAddressKind)
        const PostQuantumPoolIcon()
      else
        PoolIcon(shielded: shielded),
      const SizedBox(width: 4),
      Flexible(
        child: Text(
          label ?? (shielded ? l10n.shieldedAddressKind : l10n.transparent),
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
