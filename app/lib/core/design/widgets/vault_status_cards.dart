part of 'vault_components.dart';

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
                  color: context.colors.inkSecondary,
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
