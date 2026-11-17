import 'package:material_ui/material_ui.dart';

import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'setup_components.dart';
import 'vault_draft_asset.dart';

class HowItWorksScreen extends StatelessWidget {
  const HowItWorksScreen({
    super.key,
    required this.onBack,
    required this.onContinue,
  });
  final VoidCallback onBack;
  final VoidCallback? onContinue;

  @override
  Widget build(BuildContext context) => SetupPage(
    title: ScreenCopy.howVaultWorks,
    onBack: onBack,
    action: SetupButton(
      label: ScreenCopy.continueAction,
      onPressed: onContinue,
      identifier: 'vault.setup.how_continue',
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const SizedBox(height: 43),
        _PhoneDescription(
          online: false,
          title: ScreenCopy.vaultPhone,
          description: ScreenCopy.vaultPhoneDescription,
          lines: const [
            (ScreenCopy.holdsSeedPhrase, false),
            (ScreenCopy.noBalanceAccess, true),
            (ScreenCopy.noTransactionAccess, true),
          ],
        ),
        const SizedBox(height: 12),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            SizedBox(
              width: 84,
              child: Center(
                child: Container(
                  width: 44,
                  height: 44,
                  alignment: Alignment.center,
                  decoration: BoxDecoration(
                    color: AppColors.lightPrimary,
                    shape: BoxShape.circle,
                  ),
                  child: const SizedBox.square(
                    dimension: 24,
                    child: FittedBox(
                      child: VaultDraftAsset('icon-qr', color: Colors.white),
                    ),
                  ),
                ),
              ),
            ),
            const SizedBox(width: 16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    ScreenCopy.offlineSigningQr,
                    style: setupBodyStyle(context, weight: FontWeight.w500),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    ScreenCopy.onlyBetweenPhones,
                    style: setupBodyStyle(context, secondary: true),
                  ),
                ],
              ),
            ),
          ],
        ),
        const _ExchangeArrows(),
        _PhoneDescription(
          online: true,
          title: ScreenCopy.walletPhone,
          description: ScreenCopy.walletPhoneDescription,
          lines: const [
            (ScreenCopy.balanceAccess, false),
            (ScreenCopy.transactionAccess, false),
            (ScreenCopy.addressAccess, false),
            (ScreenCopy.cannotSpend, true),
          ],
        ),
      ],
    ),
  );
}

/// The blank Vault icon and the exported wallet icon are the draft's artwork.
class SetupPhoneIcon extends StatelessWidget {
  const SetupPhoneIcon({
    super.key,
    required this.online,
    this.badge = false,
    this.size = 56,
  });
  final bool online, badge;
  final double size;
  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: SizedBox(
      width: size,
      height: size,
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          Positioned.fill(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(size * .289),
              child: online
                  ? ColoredBox(
                      color: AppColors.walletAppIconFill,
                      child: Image.asset(
                        'assets/figma/how-wallet-icon.webp',
                        fit: BoxFit.cover,
                      ),
                    )
                  : const ColoredBox(color: AppColors.vaultAppIconFill),
            ),
          ),
          if (badge)
            Positioned(
              right: -10,
              bottom: -10,
              child: SizedBox.square(
                dimension: 34,
                child: VaultDraftAsset(
                  online ? 'how-online-badge' : 'how-offline-badge',
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class _PhoneDescription extends StatelessWidget {
  const _PhoneDescription({
    required this.online,
    required this.title,
    required this.description,
    required this.lines,
  });
  final bool online;
  final String title, description;
  final List<(String, bool)> lines;
  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SizedBox(
        width: 84,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SetupPhoneIcon(online: online, badge: true),
            if (!online) ...[
              const SizedBox(height: 36),
              const _ExchangeArrows(),
            ],
          ],
        ),
      ),
      const SizedBox(width: 16),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(title, style: setupHeadingStyle(context)),
            Text(description, style: setupBodyStyle(context, secondary: true)),
            const SizedBox(height: 12),
            for (final (line, secondary) in lines)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(
                  line,
                  style: setupBodyStyle(
                    context,
                    secondary: secondary,
                    weight: secondary ? FontWeight.w400 : FontWeight.w500,
                  ),
                ),
              ),
          ],
        ),
      ),
    ],
  );
}

class _ExchangeArrows extends StatelessWidget {
  const _ExchangeArrows();
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 12),
    child: Align(
      alignment: Alignment.centerLeft,
      child: SizedBox(
        width: 84,
        height: 34,
        child: Center(
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              RotatedBox(
                quarterTurns: 1,
                child: VaultDraftAsset(
                  'how-arrow-down',
                  color: context.secondaryText,
                ),
              ),
              RotatedBox(
                quarterTurns: -1,
                child: VaultDraftAsset(
                  'how-arrow-up',
                  color: context.secondaryText,
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
