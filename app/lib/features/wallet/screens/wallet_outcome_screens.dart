import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/static_result_screen.dart';
import '../../../core/design/widgets/vault_result.dart';

/// A confirmed removal never queries or reveals the remaining wallet slots.
class WalletRemovedScreen extends StatelessWidget {
  const WalletRemovedScreen({super.key});

  @override
  Widget build(BuildContext context) => StaticResultScreen.badge(
    identifier: 'vault.screen.wallet_removed',
    tone: ResultTone.ok,
    title: ShellCopy.walletRemoved,
    detail: ShellCopy.closeVaultAndOpenAgain,
  );
}

class WalletFullScreen extends StatelessWidget {
  const WalletFullScreen({super.key, required this.onDone});
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => StaticResultScreen.closeOnly(
    identifier: 'vault.screen.wallet_full',
    title: ShellCopy.cannotAddWallet,
    detail: ShellCopy.walletCapacityReached,
    action: VaultResultAction(label: ScreenCopy.done, onPressed: onDone),
  );
}
