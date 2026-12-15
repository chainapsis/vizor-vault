import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/vault_result.dart';
import '../../../core/design/widgets/vault_window_layout.dart';

/// A confirmed removal never queries or reveals the remaining wallet slots.
class WalletRemovedScreen extends StatelessWidget {
  const WalletRemovedScreen({super.key});

  @override
  Widget build(BuildContext context) => VaultTaskFrame(
    backgroundColor: context.colors.canvas,
    // Reserve the top bar and one line of the scrollable guidance.
    minimum: Size(272, 52 + MediaQuery.textScalerOf(context).scale(22)),
    child: Semantics(
      identifier: 'vault.screen.wallet_removed',
      container: true,
      child: const ResultScaffold(
        hero: ResultBadge(tone: ResultTone.ok),
        title: ShellCopy.walletRemoved,
        detail: ShellCopy.closeVaultAndOpenAgain,
        handlesSystemBack: false,
        actions: [],
      ),
    ),
  );
}

class WalletFullScreen extends StatelessWidget {
  const WalletFullScreen({super.key, required this.onDone});
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => VaultTaskFrame(
    backgroundColor: context.colors.canvas,
    // Reserve the navigation bar, Done dock and one line of guidance.
    minimum: Size(272, 52 + 74 + MediaQuery.textScalerOf(context).scale(22)),
    child: Semantics(
      identifier: 'vault.screen.wallet_full',
      container: true,
      child: VaultResult(
        variant: VaultResultVariant.closeOnly,
        title: ShellCopy.cannotAddWallet,
        detail: ShellCopy.walletCapacityReached,
        handlesSystemBack: false,
        primaryAction: VaultResultAction(
          label: ScreenCopy.done,
          onPressed: onDone,
        ),
      ),
    ),
  );
}
