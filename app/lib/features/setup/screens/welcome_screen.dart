// Layout adapted from Nikita's Vault UI: lib/features/setup/screens/welcome_screen.dart.
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/wallet/signer_network_client.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/model_copy.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/widgets/ascii_field.dart';
import '../../../core/design/widgets/vault_logo.dart';
import '../../../core/design/theme/theme.dart';
import '../../../core/design/theme/tokens.dart';
import '../../../core/design/widgets/step_scaffold.dart' show BackChevron, Dock;
import '../../../core/design/widgets/vault_button.dart';
import '../../../core/design/motion/reveal.dart';
import '../../../core/design/widgets/vault_components.dart'
    show VaultScopeLine, VaultSurface;
import '../../../core/design/accessibility/vault_semantic_ids.dart';

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({
    required this.onCreate,
    required this.onRestore,
    this.notice,
    this.onBack,
    this.onReviewExposure,
    super.key,
  });

  final VoidCallback? onCreate, onRestore;
  final String? notice;
  final VoidCallback? onReviewExposure, onBack;

  @override
  Widget build(BuildContext context) => Theme(
    data: buildAppTheme(Brightness.dark)
        .copyWith(platform: Theme.of(context).platform),
    child: Builder(
      builder: (context) {
        final colors = context.colors;
        final type = context.type;
        final screen = MediaQuery.sizeOf(context);
        final scale = MediaQuery.textScalerOf(context).scale(16) / 16;
        final brandSize = math.min(
          VaultLogoMetal.heroSize,
          math.min(screen.width * .64, screen.height * .34 / scale),
        );
        return AnnotatedRegion<SystemUiOverlayStyle>(
          value: SystemUiOverlayStyle.light,
          child: Semantics(
            identifier: VaultSemanticIds.screenWelcome,
            container: true,
            child: Scaffold(
              backgroundColor: colors.canvas,
              body: Stack(
                children: [
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    height: screen.height * .64,
                    child: AsciiField(
                      color: colors.ink.withValues(alpha: .2),
                      quietTop:
                          MediaQuery.paddingOf(context).top + VaultSpace.md,
                    ),
                  ),
                  SafeArea(
                    bottom: false,
                    child: LayoutBuilder(
                      builder: (context, bounds) => SingleChildScrollView(
                        clipBehavior: Clip.hardEdge,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: bounds.maxHeight,
                          ),
                          child: IntrinsicHeight(
                            child: Column(
                              children: [
                                if (onBack != null)
                                  Align(
                                    alignment: AlignmentDirectional.centerStart,
                                    child: Padding(
                                      padding: const EdgeInsetsDirectional.only(
                                        start: 12,
                                      ),
                                      child: BackChevron(onPressed: onBack),
                                    ),
                                  ),
                                if (kSignerNetwork == 'testnet')
                                  VaultScopeLine(
                                    labels: [
                                      signerNetworkState.signerNetworkLabel,
                                    ],
                                    cautionLabels: {
                                      signerNetworkState.signerNetworkLabel,
                                    },
                                  ),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      vertical: 24,
                                    ),
                                    child: Center(
                                      child: SizedBox.square(
                                        dimension: brandSize,
                                        child: ExcludeSemantics(
                                          child: Reveal(
                                            child: VaultLogoMetal(
                                              size: brandSize,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: VaultSpace.page,
                                  ),
                                  child: Column(
                                    children: [
                                      Semantics(
                                        header: true,
                                        child: Text(
                                          ScreenCopy.productName,
                                          textAlign: TextAlign.center,
                                          style: type.displayLarge.copyWith(
                                            color: colors.ink,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      Text(
                                        ScreenCopy.offlineSignerForVizorWallet,
                                        textAlign: TextAlign.center,
                                        style: type.lead.copyWith(
                                          color: colors.inkSecondary,
                                        ),
                                      ),
                                      if (notice case final message?) ...[
                                        const SizedBox(height: 20),
                                        VaultSurface(
                                          child: Column(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Semantics(
                                                liveRegion: true,
                                                child: Text(message),
                                              ),
                                              if (onReviewExposure != null)
                                                TextButton(
                                                  onPressed: onReviewExposure,
                                                  child: const Text(
                                                    ScreenCopy
                                                        .recoveryWordsMayBeExposed,
                                                  ),
                                                ),
                                            ],
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 52),
                                Dock(
                                  children: [
                                    VaultButton(
                                      key: const ValueKey('welcome-create'),
                                      label: 'Set up new vault',
                                      glow: true,
                                      identifier: VaultSemanticIds.setupCreate,
                                      onPressed: onCreate,
                                    ),
                                    VaultButton.secondary(
                                      key: const ValueKey('welcome-restore'),
                                      label: 'Restore from secret passphrase',
                                      identifier: VaultSemanticIds.setupRestore,
                                      onPressed: onRestore,
                                    ),
                                    const Padding(
                                      padding: EdgeInsets.only(top: 10),
                                      child: ExcludeSemantics(
                                        child: VizorShield(),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    ),
  );
}
