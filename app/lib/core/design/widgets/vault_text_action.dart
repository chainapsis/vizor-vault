import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/vault_icons.dart';

/// The shared quiet alternative to a screen's primary action.
class VaultTextAction extends StatelessWidget {
  const VaultTextAction({
    super.key,
    required this.label,
    required this.onPressed,
    this.identifier,
    this.icon,
    this.chevron = false,
    this.expand = true,
    this.busy = false,
  });

  final String label;
  final VoidCallback? onPressed;
  final String? identifier;
  final Widget? icon;
  final bool chevron;
  final bool expand;

  /// Block activation while preserving the enabled action's resting ink.
  final bool busy;

  @override
  Widget build(BuildContext context) => Semantics(
    identifier: identifier,
    button: true,
    enabled: onPressed != null && !busy,
    label: label,
    excludeSemantics: true,
    onTap: busy ? null : onPressed,
    child: TextButton(
      onPressed: busy ? null : onPressed,
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 44),
        foregroundColor: context.colors.ink,
        disabledForegroundColor: busy && onPressed != null
            ? context.colors.ink
            : null,
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
      ),
      child: Row(
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          if (icon case final icon?) ...[
            ExcludeSemantics(
              child: IconTheme.merge(
                data: const IconThemeData(size: 20),
                child: icon,
              ),
            ),
            const SizedBox(width: 8),
          ],
          Flexible(
            child: Text(
              label,
              textAlign: TextAlign.center,
              style: context.type.callout.copyWith(fontWeight: FontWeight.w600),
            ),
          ),
          if (chevron) ...[
            const SizedBox(width: 4),
            const Icon(VaultIcons.chevronRight, size: 18),
          ],
        ],
      ),
    ),
  );
}
