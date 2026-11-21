import 'package:material_ui/material_ui.dart';

import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'setup_components.dart';
import 'vault_semantic_ids.dart';

/// Reached only after the existing authenticated inventory proof succeeds.
class VaultReadyScreen extends StatelessWidget {
  const VaultReadyScreen({super.key, required this.onOpen});
  final VoidCallback onOpen;

  @override
  Widget build(BuildContext context) => SetupPage(
    contentAlignment: Alignment.center,
    action: SetupButton(
      label: ScreenCopy.continueAction,
      identifier: VaultSemanticIds.setupOpenVault,
      onPressed: onOpen,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        SizedBox(
          height: 285,
          child: Center(
            child: Image.asset(
              'assets/marks/vault-lock-symbol.webp',
              height: 105,
              excludeFromSemantics: true,
            ),
          ),
        ),
        const SizedBox(height: 24),
        ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: MediaQuery.textScalerOf(context).scale(182),
          ),
          child: Semantics(
            header: true,
            child: Text(
              ScreenCopy.yourVaultIsReady,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: VaultType.brandFamily,
                fontSize: 36,
                height: 1.1,
                letterSpacing: -1.35,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ),
      ],
    ),
  );
}
