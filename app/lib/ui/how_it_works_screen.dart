import 'package:material_ui/material_ui.dart';

import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'setup_components.dart';
import 'vault_draft_asset.dart';
import 'vault_semantic_ids.dart';
import 'vault_components.dart' show VaultBrandMark;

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
      identifier: VaultSemanticIds.setupHowContinue,
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ExcludeSemantics(
          child: Image.asset(
            'assets/figma/setup-phones.webp',
            fit: BoxFit.fitWidth,
          ),
        ),
        const SizedBox(height: 24),
        const _PhoneDescription(
          online: true,
          title: ScreenCopy.walletPhone,
          lines: [
            (ScreenCopy.viewBalanceAndTransactions, false),
            (ScreenCopy.cannotSignOrSpend, true),
            (ScreenCopy.cannotViewSeedPhrase, true),
          ],
        ),
        const SizedBox(height: 24),
        const _PhoneDescription(
          online: false,
          title: ScreenCopy.vaultPhone,
          lines: [
            (ScreenCopy.holdsSeedPhrase, false),
            (ScreenCopy.noBalanceAccess, true),
            (ScreenCopy.noTransactionAccess, true),
          ],
        ),
      ],
    ),
  );
}

/// Each phone uses its application's public brand mark.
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
                  : VaultBrandMark(size: size),
            ),
          ),
          if (badge)
            Positioned(
              right: -size * .08,
              bottom: -size * .08,
              child: SizedBox.square(
                dimension: size * .48,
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
    required this.lines,
  });
  final bool online;
  final String title;
  final List<(String, bool)> lines;
  @override
  Widget build(BuildContext context) => Row(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      SetupPhoneIcon(online: online, badge: true, size: 50),
      const SizedBox(width: 24),
      Expanded(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 50),
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: Text(title, style: setupHeadingStyle(context)),
              ),
            ),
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
