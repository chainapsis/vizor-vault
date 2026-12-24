import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/l10n/vault_l10n.dart';

/// Verified process-network status only; never chooses a network.
class TestnetBadge extends StatelessWidget {
  const TestnetBadge({super.key});

  @override
  Widget build(BuildContext context) {
    final ink = context.colors.warnInk;
    return Container(
      constraints: const BoxConstraints(minHeight: 24),
      padding: const EdgeInsets.fromLTRB(7, 3, 9, 3),
      decoration: BoxDecoration(
        color: context.colors.surface,
        border: Border.all(color: Theme.of(context).dividerColor),
        borderRadius: BorderRadius.circular(VaultRadius.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(
            child: Icon(VaultIcons.experimental, size: 13, color: ink),
          ),
          const SizedBox(width: VaultSpace.xxs),
          Text(
            l10n.testnet,
            maxLines: 1,
            softWrap: false,
            style: VaultType.badge.copyWith(
              fontFamily: VaultType.uiFamily,
              height: 16 / 12,
              color: ink,
            ),
          ),
        ],
      ),
    );
  }
}
