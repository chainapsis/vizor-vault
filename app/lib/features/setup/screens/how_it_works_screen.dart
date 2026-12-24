// Layout adapted from Nikita's Vault UI: lib/features/setup/screens/how_it_works_screen.dart.
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/vault_icons.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';
import '../../../core/design/widgets/balanced_text.dart';
import '../../../core/design/widgets/vault_logo.dart';
import '../../../core/design/widgets/vault_window_layout.dart';
import '../../wallet/native/account_avatar_client.dart';
import '../../wallet/screens/account_avatar_picker.dart';
import '../../../core/l10n/vault_l10n.dart';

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
  Widget build(BuildContext context) => VaultTaskFrame(
    backgroundColor: context.colors.canvas,
    // Fit the avatar row between the page gutters and keep the body scrollable.
    minimum: const Size(260, VaultTaskMinimum.barAndDock + 56),
    child: _page(),
  );

  Widget _page() => StepScaffold(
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
        ? [
            _AddedVaultsArtwork(),
            SizedBox(height: 40),
            _HowHeading(text: l10n.addMoreVaults),
            SizedBox(height: 44),
            _Feature(
              leading: VaultAppIcon(size: LogoSize.lm),
              title: l10n.connectUpTo5Vaults,
              body: l10n.eachVaultCanConnectToA,
            ),
            SizedBox(height: 28),
            _Feature(
              leading: SymbolTile(icon: VaultIcons.pin, size: LogoSize.lm),
              title: l10n.aUniquePinOrPassword,
              body: l10n.enterAVaultsPinOrPassword,
            ),
          ]
        : [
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
            _HowHeading(text: l10n.twoPhonesOneWallet),
            SizedBox(height: 44),
            _Feature(
              leading: WalletAppIcon(size: LogoSize.lm),
              title: ScreenCopy.vizorShowsAndSends,
              body: l10n.onYour2ndPhoneVizorWallet,
            ),
            SizedBox(height: 28),
            _Feature(
              leading: VaultAppIcon(size: LogoSize.lm),
              title: ScreenCopy.thisPhoneHoldsKeys,
              body: l10n.onThisPhoneVizorVaultKeeps,
            ),
            SizedBox(height: 28),
            _Feature(
              leading: SymbolTile(icon: VaultIcons.scan, size: LogoSize.lm),
              title: ScreenCopy.linkedByQrOnly,
              body: l10n.thisPhoneStaysOfflineNothingPasses,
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

class _AddedVaultsArtwork extends StatefulWidget {
  const _AddedVaultsArtwork();

  @override
  State<_AddedVaultsArtwork> createState() => _AddedVaultsArtworkState();
}

class _AddedVaultsArtworkState extends State<_AddedVaultsArtwork> {
  // Four different public pictures, picked once for this visit.
  late final _pictures = (AccountAvatar.values.toList()..shuffle(math.Random()))
      .take(4)
      .toList(growable: false);

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        AccountAvatarImage(avatar: _pictures[0], size: 34),
        const SizedBox(width: 12),
        AccountAvatarImage(avatar: _pictures[1], size: 44),
        const SizedBox(width: 12),
        const VaultAppIcon(),
        const SizedBox(width: 12),
        AccountAvatarImage(avatar: _pictures[2], size: 44),
        const SizedBox(width: 12),
        AccountAvatarImage(avatar: _pictures[3], size: 34),
      ],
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
              BalancedText(
                body,
                style: context.type.callout.copyWith(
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
