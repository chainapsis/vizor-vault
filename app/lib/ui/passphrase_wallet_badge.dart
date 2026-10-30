import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'copy/app_copy.dart';
import 'design_tokens.dart';

/// Public selection context only; does not identify or open a wallet.
class PassphraseWalletBadge extends StatelessWidget {
  const PassphraseWalletBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final ink = theme.brightness == Brightness.dark
        ? AppColors.lightGround
        : theme.colorScheme.onSurface;
    return Container(
      constraints: const BoxConstraints(minHeight: 24),
      padding: const EdgeInsets.fromLTRB(7, 3, 9, 3),
      decoration: BoxDecoration(
        color: context.groupedSurface,
        border: Border.all(color: theme.dividerColor),
        borderRadius: BorderRadius.circular(HazeRadii.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(
            child: Icon(Icons.key_outlined, size: 13, color: ink),
          ),
          const SizedBox(width: HazeSpacing.xxs),
          Flexible(
            child: Text(
              AppCopy.passphraseWallet,
              style: TextStyle(
                fontFamily: HazeType.uiFamily,
                fontSize: 12,
                height: 16 / 12,
                fontWeight: FontWeight.w500,
                color: ink,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
