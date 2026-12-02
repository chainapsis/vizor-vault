import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/result_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';

/// A confirmed removal never queries or reveals the remaining vault slots.
class WalletRemovedScreen extends StatelessWidget {
  const WalletRemovedScreen({super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    identifier: 'vault.screen.wallet_removed',
    container: true,
    child: const ResultScaffold(
      navigationTitle: ShellCopy.vizorVault,
      showBack: false,
      hero: ExcludeSemantics(child: ResultBadge(tone: ResultTone.ok)),
      title: ShellCopy.walletRemoved,
      detail: ShellCopy.closeVaultAndOpenAgain,
      actions: [],
    ),
  );
}

class WalletFullScreen extends StatelessWidget {
  const WalletFullScreen({super.key, required this.onDone});
  final VoidCallback onDone;

  @override
  Widget build(BuildContext context) => Semantics(
    identifier: 'vault.screen.wallet_full',
    container: true,
    child: ResultScaffold(
      navigationTitle: ShellCopy.newWallet,
      onBack: onDone,
      hero: const ExcludeSemantics(child: ResultBadge(tone: ResultTone.warn)),
      title: ShellCopy.cannotAddWallet,
      detail: ShellCopy.walletCapacityReached,
      actions: [VaultButton(label: ScreenCopy.done, onPressed: onDone)],
    ),
  );
}
