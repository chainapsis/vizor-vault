import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/copy/shell_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/result_badge.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/widgets/vault_components.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/widgets/vault_status_title.dart';

/// A confirmed removal never queries or reveals the remaining wallet slots.
class WalletRemovedScreen extends StatelessWidget {
  const WalletRemovedScreen({super.key});

  @override
  Widget build(BuildContext context) => Semantics(
    identifier: 'vault.screen.wallet_removed',
    container: true,
    child: Scaffold(
      appBar: vaultAppBar(
        context,
        leadingWidth: 68,
        leadingPadding: const EdgeInsets.symmetric(horizontal: 10),
        title: Text(
          ShellCopy.vizorVault,
          style: Theme.of(context).textTheme.bodyMedium?.copyWith(
            color: context.secondaryText,
            fontWeight: FontWeight.w500,
          ),
        ),
      ),
      body: SafeArea(
        child: VaultPage(
          horizontalInset: 16,
          child: VaultShortStatusLayout(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 40),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const ExcludeSemantics(
                    child: ResultBadge(tone: ResultTone.ok),
                  ),
                  const SizedBox(height: 24),
                  VaultStatusTitle(
                    ShellCopy.walletRemoved,
                    textStyle: context.type.title,
                  ),
                  const SizedBox(height: 10),
                  Text(
                    ShellCopy.closeVaultAndOpenAgain,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyLarge
                        ?.copyWith(color: context.secondaryText),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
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
    child: Scaffold(
      appBar: vaultAppBar(
        context,
        leadingWidth: 68,
        leadingPadding: const EdgeInsets.symmetric(horizontal: 10),
        leading: IconButton(
          tooltip: ShellCopy.back,
          onPressed: onDone,
          icon: const VaultIcon.headerBack(),
        ),
        title: Text(
          ShellCopy.newWallet,
          style: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: context.secondaryText),
        ),
      ),
      body: SafeArea(
        child: VaultPage(
          horizontalInset: 16,
          child: Column(
            children: [
              Expanded(
                child: VaultShortStatusLayout(
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 40),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const VaultStatusTitle(ShellCopy.cannotAddWallet),
                        const SizedBox(height: 10),
                        Text(
                          ShellCopy.walletCapacityReached,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyLarge
                              ?.copyWith(color: context.secondaryText),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              VaultButton(label: ScreenCopy.done, onPressed: onDone),
            ],
          ),
        ),
      ),
    ),
  );
}
