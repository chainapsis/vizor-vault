import '../data/signer_network.dart';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'copy/screen_copy.dart';
import 'copy/model_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'scroll_affordance.dart';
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
  final VoidCallback onCreate, onRestore;
  final String? notice;
  final VoidCallback? onSettings;

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: SystemUiOverlayStyle.light,
    child: Semantics(
      identifier: VaultSemanticIds.screenWelcome,
      container: true,
      child: Scaffold(
        backgroundColor: const Color(0xFF030303),
        body: Stack(
          children: [
            Positioned(
              top: 76,
              left: 0,
              right: 0,
              child: ExcludeSemantics(
                child: AspectRatio(
                  aspectRatio: 864 / 1536,
                  child: Image.asset(
                    'assets/artwork/welcome-seal.webp',
                    fit: BoxFit.cover,
                  ),
                ),
              ),
            ),
            const Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              height: 250,
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0x00030303), Color(0xFF030303)],
                    ),
                  ),
                ),
              ),
            ),
            SafeArea(
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 520),
                  child: ScrollAffordance(
                    fadeEnabled: false,
                    builder: (scroll) => LayoutBuilder(
                      builder: (context, bounds) => SingleChildScrollView(
                        controller: scroll,
                        child: ConstrainedBox(
                          constraints: BoxConstraints(
                            minHeight: bounds.maxHeight,
                          ),
                          child: Padding(
                            padding: const EdgeInsets.fromLTRB(16, 64, 16, 16),
                            child: Column(
                              mainAxisAlignment: MainAxisAlignment.spaceBetween,
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                _WelcomeTitleBackdrop(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Semantics(
                                        header: true,
                                        child: Text(
                                          ScreenCopy.productName,
                                          textAlign: TextAlign.center,
                                          style: HazeType.brand.copyWith(
                                            fontSize: 44,
                                            height: 48 / 44,
                                            letterSpacing: -.8,
                                            color: Colors.white,
                                          ),
                                        ),
                                      ),
                                      const SizedBox(height: 10),
                                      const Text(
                                        ScreenCopy.yourZcashUnderSeal,
                                        textAlign: TextAlign.center,
                                        style: TextStyle(
                                          fontFamily: 'Geist',
                                          fontSize: 18,
                                          height: 26 / 18,
                                          color: Color(0xFFE0E0E0),
                                        ),
                                      ),
                                      if (kSignerNetwork == 'testnet') ...[
                                        const SizedBox(height: 12),
                                        HazeScopeLine(
                                          labels: [
                                            signerNetworkState
                                                .signerNetworkLabel,
                                          ],
                                          cautionLabels: {
                                            signerNetworkState
                                                .signerNetworkLabel,
                                          },
                                        ),
                                      ],
                                      const SizedBox(height: 48),
                                    ],
                                  ),
                                ),
                                Column(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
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
                                      width: 272,
                                      child: VaultIdentifiedSemantics(
                                        identifier:
                                            VaultSemanticIds.setupCreate,
                                        child: FilledButton(
                                          key: const ValueKey('welcome-create'),
                                          style: FilledButton.styleFrom(
                                            backgroundColor: const Color(
                                              0xFFEDE3CC,
                                            ),
                                            foregroundColor: const Color(
                                              0xFF1E1A16,
                                            ),
                                            minimumSize: const Size(272, 56),
                                            textStyle: HazeType.action.copyWith(
                                              fontFamily: HazeType.brandFamily,
                                              fontSize: 19,
                                              fontWeight: FontWeight.w400,
                                            ),
                                          ),
                                          onPressed: onCreate,
                                          child: const Text(
                                            ScreenCopy.createWallet,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: 12),
                                    SizedBox(
                                      width: 272,
                                      child: VaultIdentifiedSemantics(
                                        identifier:
                                            VaultSemanticIds.setupRestore,
                                        child: OutlinedButton(
                                          key: const ValueKey(
                                            'welcome-restore',
                                          ),
                                          style: OutlinedButton.styleFrom(
                                            foregroundColor: const Color(
                                              0xFFEDE3CC,
                                            ),
                                            side: const BorderSide(
                                              color: Color(0x73EDE3CC),
                                              width: 1.5,
                                            ),
                                            minimumSize: const Size(272, 56),
                                            textStyle: HazeType.action.copyWith(
                                              fontFamily: HazeType.brandFamily,
                                              fontSize: 19,
                                              fontWeight: FontWeight.w400,
                                            ),
                                          ),
                                          onPressed: onRestore,
                                          child: const Text(
                                            ScreenCopy.restoreWallet,
                                          ),
                                        ),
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
                ),
              ),
            ),
            if (onSettings != null)
              Positioned(
                top: MediaQuery.paddingOf(context).top,
                right: 16,
                width: 44,
                height: 44,
                child: VaultIdentifiedSemantics(
                  identifier: VaultSemanticIds.settingsEntry,
                  child: IconButton(
                    key: const ValueKey('welcome-settings'),
                    color: Colors.white,
                    tooltip: ScreenCopy.settings,
                    onPressed: onSettings,
                    icon: const Icon(Icons.settings_outlined, size: 22),
                  ),
                ),
              ),
          ],
        ),
      ),
    ),
  );
}

/// The fade follows the laid-out title and caption, including text scaling.
class _WelcomeTitleBackdrop extends StatelessWidget {
  const _WelcomeTitleBackdrop({required this.child});
  final Widget child;
  @override
  Widget build(BuildContext context) => Stack(
    clipBehavior: Clip.none,
    children: [
      Positioned(
        top: -64,
        left: -16,
        right: -16,
        bottom: 0,
        child: IgnorePointer(
          key: const ValueKey('welcome-title-scrim'),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Expanded(child: ColoredBox(color: Color(0xD9030303))),
              Container(
                height: 48,
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [Color(0xD9030303), Color(0x00030303)],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      child,
    ],
  );
}
