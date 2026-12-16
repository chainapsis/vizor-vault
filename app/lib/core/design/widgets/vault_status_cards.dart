part of 'vault_components.dart';

/// The filled caution treatment shared by the approved recovery, connection,
/// and public-recipient surfaces.
class VaultCautionCard extends StatelessWidget {
  const VaultCautionCard({
    super.key,
    required this.text,
    this.icon = VaultGlyph.warning,
  });

  final String text;
  final VaultGlyph icon;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final foreground = dark
        ? VaultColors.dark.warnInk
        : VaultColors.light.warnInk;
    return Semantics(
      container: true,
      child: DecoratedBox(
        key: const ValueKey('vault-caution-card'),
        decoration: BoxDecoration(
          color: dark ? VaultColors.dark.warnSoft : VaultColors.light.warnSoft,
          borderRadius: BorderRadius.circular(16),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              VaultIcon(icon, size: 20, color: foreground),
              const SizedBox(width: 12),
              Expanded(
                child: Text(
                  text,
                  style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                    color: foreground,
                    fontSize: 16,
                    height: 21 / 16,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// One restrained mark, a direct headline, one explanation; all on one edge.
class VaultStatusBlock extends StatelessWidget {
  const VaultStatusBlock({
    required this.icon,
    required this.title,
    this.body,
    this.liveRegion = false,
    this.iconColor,
    this.badge,
    super.key,
  });
  final VaultGlyph icon;
  final String title;
  final String? body;
  final bool liveRegion;
  final Color? iconColor;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final text = Theme.of(context).textTheme;
    final heading = Theme.of(context).colorScheme.onSurface;
    return Semantics(
      container: true,
      liveRegion: liveRegion,
      child: VaultBodyReveal(
        identity: title,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            badge ??
                Container(
                  width: 64,
                  height: 64,
                  decoration: BoxDecoration(
                    color: Theme.of(context).colorScheme.surface,
                    shape: BoxShape.circle,
                  ),
                  child: VaultIcon(icon, size: 28, color: iconColor ?? heading),
                ),
            const SizedBox(height: 24),
            VaultStatusTitle(
              title,
              color: heading,
              textStyle: badge == null ? null : context.type.title,
            ),
            if (body case final body?) ...[
              const SizedBox(height: 10),
              Text(
                body,
                textAlign: TextAlign.center,
                style: text.bodyMedium?.copyWith(
                  fontSize: 16,
                  height: 24 / 16,
                  color: context.secondaryText,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
