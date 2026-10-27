import '../data/signer_network.dart';

import 'package:flutter/material.dart';

import 'copy/model_copy.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'scroll_affordance.dart';
import 'task_components.dart';
import 'vault_semantic_ids.dart';
import 'vault_identified_semantics.dart';

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({
    required this.onCreate,
    required this.onRestore,
    this.notice,
    this.onSettings,
    super.key,
  });

  final VoidCallback onCreate;
  final VoidCallback onRestore;
  final String? notice;
  final VoidCallback? onSettings;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final largeText = MediaQuery.textScalerOf(context).scale(56) > 84;
    return Semantics(
      identifier: VaultSemanticIds.screenWelcome,
      container: true,
      child: Scaffold(
        body: Stack(
          children: [
            Positioned.fill(
              child: ExcludeSemantics(
                child: Opacity(
                  opacity: largeText ? .16 : 1,
                  child: Image.asset(
                    dark
                        ? 'assets/artwork/welcome-night.webp'
                        : 'assets/artwork/welcome-paper.webp',
                    fit: BoxFit.cover,
                    alignment: Alignment.bottomCenter,
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: ScrollAffordance(
                    builder: (scroll) => CustomScrollView(
                      controller: scroll,
                      slivers: [
                        SliverFillRemaining(
                          hasScrollBody: false,
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(24, 36, 24, 12),
                            child: Column(
                              children: [
                                const _HazeSignature(),
                                if (kSignerNetwork == 'testnet') ...[
                                  const SizedBox(height: 12),
                                  HazeScopeLine(
                                    labels: [
                                      signerNetworkState.signerNetworkLabel,
                                    ],
                                    cautionLabels: {
                                      signerNetworkState.signerNetworkLabel,
                                    },
                                  ),
                                ],
                                const SizedBox(height: 32),
                                Semantics(
                                  header: true,
                                  label: ScreenCopy.privacyByDefault,
                                  excludeSemantics: true,
                                  child: Text(
                                    ScreenCopy.privacyByDefaultStacked,
                                    textAlign: TextAlign.center,
                                    style: HazeType.brand.copyWith(
                                      color: Theme.of(context)
                                          .colorScheme
                                          .onSurface,
                                    ),
                                  ),
                                ),
                                const SizedBox(height: 96),
                                const Spacer(),
                                if (notice case final message?) ...[
                                  HazeSurface(
                                    child: Semantics(
                                      liveRegion: true,
                                      child: Text(message),
                                    ),
                                  ),
                                  const SizedBox(height: 16),
                                ],
                                SizedBox(
                                  width: double.infinity,
                                  child: HazeButton(
                                    key: const ValueKey('welcome-create'),
                                    onPressed: onCreate,
                                    label: ScreenCopy.createWallet,
                                    semanticsIdentifier:
                                        VaultSemanticIds.setupCreate,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                SizedBox(
                                  width: double.infinity,
                                  child: HazeButton(
                                    key: const ValueKey('welcome-restore'),
                                    onPressed: onRestore,
                                    kind: HazeButtonKind.secondary,
                                    label: ScreenCopy.restoreWallet,
                                    semanticsIdentifier:
                                        VaultSemanticIds.setupRestore,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
            if (onSettings != null)
              Positioned(
                top: MediaQuery.paddingOf(context).top + 4,
                right: 12,
                width: 48,
                height: 48,
                child: VaultIdentifiedSemantics(
                  identifier: VaultSemanticIds.settingsEntry,
                  child: IconButton(
                    key: const ValueKey('welcome-settings'),
                    tooltip: ScreenCopy.settings,
                    onPressed: onSettings,
                    icon: const Icon(Icons.settings_outlined),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }
}

class _HazeSignature extends StatelessWidget {
  const _HazeSignature();

  @override
  Widget build(BuildContext context) => const Center(
    // Fixed logo size; it scales down only when the column is narrower.
    child: FittedBox(
      fit: BoxFit.scaleDown,
      child: HazeLockup(size: HazeLockupSize.welcome),
    ),
  );
}
