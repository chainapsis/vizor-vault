// Layout adapted from Nikita's Vault UI: lib/features/setup/screens/how_it_works_screen.dart.
import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/vault_logo.dart';
import '../../wallet/native/account_avatar_client.dart';
import '../../wallet/screens/account_avatar_picker.dart';

class HowItWorksScreen extends StatelessWidget {
  const HowItWorksScreen({
    super.key,
    required this.onBack,
    required this.onContinue,
    this.another = false,
  });
  final VoidCallback onBack;
  final VoidCallback? onContinue;
  final bool another;

  @override
  Widget build(BuildContext context) => StepScaffold(
    onBack: onBack,
    handlesSystemBack: false,
    centered: true,
    actions: [
      VaultButton(
        label: ScreenCopy.continueAction,
        identifier: VaultSemanticIds.setupHowContinue,
        onPressed: onContinue,
      ),
    ],
    content: another
        ? const [
            _AddedVaultsArtwork(),
            SizedBox(height: 40),
            _HowHeading(text: 'Add more vaults'),
            SizedBox(height: 44),
            _Feature(
              leading: VaultAppIcon(size: LogoSize.lm),
              title: 'Connect up to 5 vaults',
              body: 'Each vault can connect to a Vizor Wallet of its own.',
            ),
            SizedBox(height: 28),
            _Feature(
              leading: SymbolTile(icon: VaultIcons.pin, size: LogoSize.lm),
              title: 'Unique PIN for each vault',
              body: "On the PIN lock, enter a vault's unique PIN to open the vault you need.",
            ),
          ]
        : const [
            SizedBox(height: 16),
            ExcludeSemantics(
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  VaultAppIcon(),
                  SizedBox(width: 20),
                  WalletAppIcon(),
                ],
              ),
            ),
            SizedBox(height: 40),
            _HowHeading(text: 'Two phones,\none wallet'),
            SizedBox(height: 44),
            _Feature(
              leading: WalletAppIcon(size: LogoSize.lm),
              title: ScreenCopy.vizorShowsAndSends,
              body: 'On your 2nd phone, Vizor Wallet sees your balance and sends transactions.',
            ),
            SizedBox(height: 28),
            _Feature(
              leading: VaultAppIcon(size: LogoSize.lm),
              title: ScreenCopy.thisPhoneHoldsKeys,
              body: "On this phone, Vizor Vault keeps your secret passphrase and signs. Vizor Wallet can't spend without it.",
            ),
            SizedBox(height: 28),
            _Feature(
              leading: SymbolTile(icon: VaultIcons.scan, size: LogoSize.lm),
              title: ScreenCopy.linkedByQrOnly,
              body: 'This phone stays offline. Nothing passes between the two except QR codes.',
            ),
          ],
  );
}

class _HowHeading extends StatelessWidget {
  const _HowHeading({required this.text});
  final String text;

  @override
  Widget build(BuildContext context) => Semantics(
    header: true,
    label: text.replaceAll('\n', ' '),
    excludeSemantics: true,
    child: BalancedText(
      text,
      textAlign: TextAlign.center,
      style: context.type.display,
    ),
  );
}

class _AddedVaultsArtwork extends StatelessWidget {
  const _AddedVaultsArtwork();

  @override
  Widget build(BuildContext context) => const ExcludeSemantics(
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        AccountAvatarImage(avatar: AccountAvatar.profile03, size: 34),
        SizedBox(width: 12),
        AccountAvatarImage(avatar: AccountAvatar.profile02, size: 44),
        SizedBox(width: 12),
        VaultAppIcon(),
        SizedBox(width: 12),
        AccountAvatarImage(avatar: AccountAvatar.profile04, size: 44),
        SizedBox(width: 12),
        AccountAvatarImage(avatar: AccountAvatar.profile05, size: 34),
      ],
    ),
  );
}

/// Each phone uses its application's public brand mark.
class SetupPhoneIcon extends StatelessWidget {
  const SetupPhoneIcon({super.key, required this.online, this.size = 56});
  final bool online;
  final double size;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      width: size,
      height: size,
      child: FittedBox(
        child: online ? const WalletAppIcon() : const VaultAppIcon(),
      ),
    ),
  );
}

class _Feature extends StatelessWidget {
  const _Feature({
    required this.leading,
    required this.title,
    required this.body,
  });

  final Widget leading;
  final String title;
  final String body;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 8),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        ExcludeSemantics(child: leading),
        const SizedBox(width: 16),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Semantics(
                header: true,
                child: BalancedText(
                  title,
                  style: context.type.headline.copyWith(
                    fontSize: 19,
                    height: 24 / 19,
                  ),
                ),
              ),
              const SizedBox(height: 3),
              Text(
                body,
                style: context.type.body.copyWith(
                  color: context.colors.inkSecondary,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}
