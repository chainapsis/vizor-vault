import 'package:material_ui/material_ui.dart';

import 'app_theme.dart';
import 'design_tokens.dart';
import 'copy/screen_copy.dart';
import 'copy/shell_copy.dart';
import 'task_components.dart';
import 'vault_components.dart';
import 'vault_icon.dart';
import 'vault_status_title.dart';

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
          child: VaultShortStatusLayout(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 40),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 64,
                    height: 64,
                    decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: Theme.of(context).colorScheme.surface,
                      boxShadow: VaultDraftSurface.shadows,
                    ),
                    child: VaultIcon(
                      VaultGlyph.check,
                      size: 28,
                      color: Theme.of(context).colorScheme.onSurface,
                    ),
                  ),
                  const SizedBox(height: 24),
                  const VaultStatusTitle(ShellCopy.walletRemoved),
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
