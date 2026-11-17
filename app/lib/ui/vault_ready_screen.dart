import 'package:material_ui/material_ui.dart';

import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'setup_components.dart';
import 'vault_draft_asset.dart';
import 'vault_icon.dart';

/// Reached only after the existing authenticated inventory proof succeeds.
class VaultReadyScreen extends StatelessWidget {
  const VaultReadyScreen({super.key, required this.onOpen});
  final VoidCallback onOpen;
  @override
  Widget build(BuildContext context) => SetupPage(
    title: ScreenCopy.vaultIsReady,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 9),
        Center(
          child: ExcludeSemantics(
            child: SizedBox.square(
              dimension: 184,
              child: Stack(
                alignment: Alignment.center,
                children: [
                  const VaultDraftAsset('ready-outer-circle'),
                  const VaultDraftAsset('ready-inner-circle'),
                  VaultDraftAsset('ready-shield', color: context.positiveText),
                ],
              ),
            ),
          ),
        ),
        const SizedBox(height: 19),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 230),
            child: Text(
              ScreenCopy.yourVaultIsReady,
              textAlign: TextAlign.center,
              style: TextStyle(
                fontFamily: VaultType.brandFamily,
                fontSize: 36,
                height: 1,
                letterSpacing: -1.35,
                color: Theme.of(context).colorScheme.onSurface,
              ),
            ),
          ),
        ),
        const SizedBox(height: 26),
        const SetupAdviceRow(
          title: ScreenCopy.keepReadyPhoneOffline,
          description: ScreenCopy.keepReadyPhoneOfflineAdvice,
          checked: null,
        ),
        const SizedBox(height: 20),
        const SetupAdviceRow(
          title: ScreenCopy.phoneHoldsSeedphrase,
          description: ScreenCopy.phoneHoldsSeedphraseAdvice,
          checked: null,
        ),
        const SizedBox(height: 44),
        Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(minWidth: 229),
            child: SetupButton(
              label: ScreenCopy.openMyVault,
              identifier: 'vault.setup.open_vault',
              onPressed: onOpen,
              icon: VaultGlyph.chevronRight,
              iconAlignment: IconAlignment.end,
            ),
          ),
        ),
      ],
    ),
  );
}
