import 'package:flutter/material.dart';

import 'design_tokens.dart';
import 'haze_components.dart';
import 'scroll_affordance.dart';

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({
    required this.onCreate,
    required this.onRestore,
    this.notice,
    super.key,
  });

  final VoidCallback onCreate;
  final VoidCallback onRestore;
  final String? notice;

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final largeText = MediaQuery.textScalerOf(context).scale(56) > 84;
    return Scaffold(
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
            child: Column(
              children: [
                Expanded(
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
                                padding: const EdgeInsets.fromLTRB(
                                  24,
                                  36,
                                  24,
                                  24,
                                ),
                                child: Column(
                                  children: [
                                    const _HazeSignature(),
                                    if (!largeText) ...[
                                      const SizedBox(height: 32),
                                      Semantics(
                                        header: true,
                                        label: 'Your own path.',
                                        excludeSemantics: true,
                                        child: Text(
                                          'Your own\npath.',
                                          textAlign: TextAlign.center,
                                          style: HazeType.brand.copyWith(
                                            color: Theme.of(
                                              context,
                                            ).colorScheme.onSurface,
                                          ),
                                        ),
                                      ),
                                    ],
                                    const Spacer(),
                                    if (notice case final message?) ...[
                                      const SizedBox(height: 24),
                                      HazeSurface(
                                        child: Semantics(
                                          liveRegion: true,
                                          child: Text(message),
                                        ),
                                      ),
                                    ],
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
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Theme.of(
                      context,
                    ).scaffoldBackgroundColor.withValues(alpha: .88),
                  ),
                  child: Center(
                    child: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 520),
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(24, 12, 24, 12),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              'Offline QR signer. Keys stay on this phone.',
                              textAlign: TextAlign.center,
                              style: Theme.of(context).textTheme.bodyMedium,
                            ),
                            const SizedBox(height: 12),
                            SizedBox(
                              width: double.infinity,
                              child: FilledButton(
                                key: const ValueKey('welcome-create'),
                                onPressed: onCreate,
                                style: FilledButton.styleFrom(
                                  shape: const StadiumBorder(),
                                  textStyle: HazeType.action,
                                ),
                                child: const Text('Create a wallet'),
                              ),
                            ),
                            const SizedBox(height: 4),
                            SizedBox(
                              width: double.infinity,
                              child: TextButton(
                                key: const ValueKey('welcome-restore'),
                                onPressed: onRestore,
                                style: TextButton.styleFrom(
                                  textStyle: HazeType.action,
                                ),
                                child: const Text('Restore a wallet'),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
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
