import '../data/signer_network.dart';

import 'package:material_ui/material_ui.dart';

import 'app_theme.dart';

import 'package:flutter/services.dart';

import 'copy/screen_copy.dart';
import 'copy/model_copy.dart';
import 'design_tokens.dart';
import 'vault_components.dart';
import 'vault_icon.dart';
import 'scroll_affordance.dart';
import 'vault_semantic_ids.dart';
import 'vault_identified_semantics.dart';

class WelcomeScreen extends StatelessWidget {
  const WelcomeScreen({
    required this.onCreate,
    required this.onRestore,
    this.notice,
    this.onBack,
    this.onReviewExposure,
    super.key,
  });
  final VoidCallback onCreate, onRestore;
  final String? notice;
  final VoidCallback? onReviewExposure;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: SystemUiOverlayStyle.light,
    child: Semantics(
      identifier: VaultSemanticIds.screenWelcome,
      container: true,
      child: Scaffold(
        backgroundColor: AppColors.welcomeGround,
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
                      colors: [
                        AppColors.welcomeClearGround,
                        AppColors.welcomeGround,
                      ],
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
                                          style: VaultType.brand.copyWith(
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
                                          color: AppColors.welcomeCaption,
                                        ),
                                      ),
                                      if (kSignerNetwork == 'testnet') ...[
                                        const SizedBox(height: 12),
                                        VaultScopeLine(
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
                                            backgroundColor:
                                                AppColors.welcomePrimary,
                                            foregroundColor:
                                                AppColors.welcomePrimaryInk,
                                            minimumSize: const Size(272, 56),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 24,
                                              vertical: 12,
                                            ),
                                            textStyle: VaultType.action
                                                .copyWith(
                                                  fontFamily:
                                                      VaultType.brandFamily,
                                                  fontSize: 19,
                                                  fontWeight: FontWeight.w400,
                                                ),
                                          ),
                                          onPressed: onCreate,
                                          child: const Text(
                                            ScreenCopy.createWallet,
                                            textAlign: TextAlign.center,
                                          ),
                                        ),
                                      ),
                                    ),
                                    const SizedBox(height: VaultSpacing.xs),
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
                                            foregroundColor:
                                                AppColors.welcomePrimary,
                                            side: const BorderSide(
                                              color: AppColors
                                                  .welcomeRestoreOutline,
                                              width: 1.5,
                                            ),
                                            minimumSize: const Size(272, 56),
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 24,
                                              vertical: 12,
                                            ),
                                            textStyle: VaultType.action
                                                .copyWith(
                                                  fontFamily:
                                                      VaultType.brandFamily,
                                                  fontSize: 19,
                                                  fontWeight: FontWeight.w400,
                                                ),
                                          ),
                                          onPressed: onRestore,
                                          child: const Text(
                                            ScreenCopy.restoreWallet,
                                            textAlign: TextAlign.center,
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
            if (onBack != null)
              Positioned(
                top: 0,
                left: 0,
                child: SafeArea(
                  child: IconButton(
                    tooltip: ScreenCopy.back,
                    color: Colors.white,
                    onPressed: onBack,
                    icon: const VaultIcon(VaultGlyph.back),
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
    alignment: Alignment.topCenter,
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
              const Expanded(child: ColoredBox(color: AppColors.welcomeScrim)),
              Container(
                height: 48,
                decoration: const BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      AppColors.welcomeScrim,
                      AppColors.welcomeClearGround,
                    ],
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
