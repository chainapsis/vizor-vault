import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/app_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/theme/tokens.dart';

/// Public selection context only; does not identify or open a wallet.
class PassphraseWalletBadge extends StatelessWidget {
  const PassphraseWalletBadge({super.key});

  static const _padding = EdgeInsets.fromLTRB(7, 3, 9, 3);
  static const _iconSize = 13.0;
  static const _borderWidth = 1.0;
  static const _typography = TextStyle(
    fontFamily: VaultType.uiFamily,
    fontSize: 12,
    height: 16 / 12,
    fontWeight: FontWeight.w500,
  );

  static Color _ink(BuildContext context) {
    final theme = Theme.of(context);
    return theme.brightness == Brightness.dark
        ? VaultColors.light.canvas
        : theme.colorScheme.onSurface;
  }

  /// Width of the complete scaled badge, for its parent's wrapping decision.
  static double naturalWidth(BuildContext context) {
    var style = DefaultTextStyle.of(context).style.merge(_typography);
    if (MediaQuery.boldTextOf(context)) {
      style = style.merge(const TextStyle(fontWeight: FontWeight.bold));
    }
    final painter = TextPainter(
      text: TextSpan(text: AppCopy.passphraseWallet, style: style),
      textDirection: Directionality.of(context),
      textScaler: MediaQuery.textScalerOf(context),
      locale: Localizations.maybeLocaleOf(context),
      maxLines: 1,
    )..layout();
    final width =
        painter.width +
        _iconSize +
        VaultSpacing.xxs +
        _padding.horizontal +
        2 * _borderWidth;
    painter.dispose();
    return width;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ink = _ink(context);
    return Container(
      constraints: const BoxConstraints(minHeight: 24),
      padding: _padding,
      decoration: BoxDecoration(
        color: context.groupedSurface,
        border: Border.all(color: theme.dividerColor, width: _borderWidth),
        borderRadius: BorderRadius.circular(VaultRadii.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(
            child: VaultIcon(
              VaultGlyph.hiddenVaultOpen,
              size: _iconSize,
              color: ink,
            ),
          ),
          const SizedBox(width: VaultSpacing.xxs),
          Text(
            AppCopy.passphraseWallet,
            maxLines: 1,
            softWrap: false,
            style: _typography.copyWith(color: ink),
          ),
        ],
      ),
    );
  }
}
