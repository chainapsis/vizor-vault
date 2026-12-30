import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/tokens.dart';
import '../theme/vault_icons.dart';
import '../../l10n/vault_l10n.dart';

/// Callback-free field geometry after its input owner has been erased.
class VaultRetiredSecretField extends StatelessWidget {
  const VaultRetiredSecretField({
    super.key,
    required this.label,
    this.semanticLabel,
    this.error = false,
    this.obscuredLength = 0,
  });
  final String label;
  final String? semanticLabel;
  final bool error;
  final int obscuredLength;

  @override
  Widget build(BuildContext context) {
    return Container(
      constraints: const BoxConstraints(minHeight: 76),
      padding: const EdgeInsets.fromLTRB(16, 10, 8, 7),
      decoration: ShapeDecoration(
        color: context.colors.surface,
        shadows: VaultShadows.raised(context.colors),
        shape: RoundedSuperellipseBorder(
          borderRadius: BorderRadius.circular(VaultRadius.row),
          side: BorderSide(
            color: error ? context.colors.danger : Colors.transparent,
            width: VaultStroke.outline,
          ),
        ),
      ),
      child: Row(
        children: [
          Expanded(
            child: Semantics(
              label: semanticLabel ?? label,
              enabled: false,
              excludeSemantics: true,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    label,
                    style: context.type.footnote.copyWith(
                      color: context.colors.inkSecondary,
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 4),
                    child: ClipRect(
                      child: Text(
                        obscuredLength > 0 ? '•' * obscuredLength : '\u200b',
                        maxLines: 1,
                        softWrap: false,
                        overflow: TextOverflow.clip,
                        style: Theme.of(context).platform == TargetPlatform.iOS
                            ? context.type.body.copyWith(
                                fontSize: 34,
                                height: 24 / 34,
                                letterSpacing: -6,
                              )
                            : context.type.body,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
          Semantics(
            button: true,
            enabled: false,
            label: l10n.revealField((semanticLabel ?? label).toLowerCase()),
            excludeSemantics: true,
            child: SizedBox.square(
              dimension: 48,
              child: Icon(
                VaultIcons.eye,
                size: 22,
                color: context.colors.inkSecondary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
