import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/app_theme.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';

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
        color: context.groupedSurface,
        border: Border.all(color: Theme.of(context).dividerColor),
        borderRadius: BorderRadius.circular(VaultRadii.pill),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          ExcludeSemantics(
            child: Icon(VaultIcons.experimental, size: 13, color: ink),
          ),
          const SizedBox(width: VaultSpacing.xxs),
          Text(
            'Testnet',
            maxLines: 1,
            softWrap: false,
            style: TextStyle(
              fontFamily: VaultType.uiFamily,
              fontSize: 12,
              height: 16 / 12,
              fontWeight: FontWeight.w500,
              color: ink,
            ),
          ),
        ],
      ),
    );
  }
}
