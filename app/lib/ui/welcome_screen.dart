import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../data/signer_network.dart';
import 'copy/screen_copy.dart';
import 'balanced_title.dart';
import 'app_theme.dart';
import 'copy/model_copy.dart';
import 'design_tokens.dart';
import 'vault_components.dart';
import 'vault_draft_asset.dart';
import 'vault_icon.dart';
import 'vault_semantic_ids.dart';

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
  static const _heading = TextStyle(
    fontFamily: VaultType.brandFamily,
    fontSize: 56,
    fontWeight: FontWeight.w400,
    height: 1.02,
    letterSpacing: -1.68,
    color: Colors.white,
  );

  static const _brandStyle = TextStyle(
    fontFamily: 'Geist',
    fontSize: 20,
    fontWeight: FontWeight.w500,
    height: 1.02,
    letterSpacing: -.6,
    color: Colors.white,
  );

  @override
  Widget build(BuildContext context) => AnnotatedRegion<SystemUiOverlayStyle>(
    value: SystemUiOverlayStyle.light,
    child: Semantics(
      identifier: VaultSemanticIds.screenWelcome,
      container: true,
      child: Scaffold(
        backgroundColor: const Color(0xFF0F0F0F),
        body: Stack(
          children: [
            LayoutBuilder(
              builder: (context, bounds) {
                final scaler = MediaQuery.textScalerOf(context);
                final top = math.max(
                  96.0 * math.min(bounds.maxHeight / 852, 1.0),
                  MediaQuery.paddingOf(context).top + 20,
                );
                final bottom = math.max(
                  32.0 + MediaQuery.paddingOf(context).bottom,
                  85.0 * math.min(bounds.maxHeight / 852, 1.0),
                );
                final headingWidth = math.min(361.0, bounds.maxWidth - 32);
                final headingStyle = balancedTitleLayout(
                  title: ScreenCopy.vaultInYourHands,
                  style: _heading,
                  scaler: scaler,
                  direction: Directionality.of(context),
                  maxWidth: headingWidth,
                ).style;
                final heading = TextPainter(
                  text: TextSpan(
                    text: ScreenCopy.vaultInYourHands,
                    style: headingStyle,
                  ),
                  textDirection: Directionality.of(context),
                  textScaler: scaler,
                )..layout(maxWidth: headingWidth);
                final headingHeight = heading.height;
                heading.dispose();
                final brand = TextPainter(
                  text: TextSpan(
                    text: ScreenCopy.productNameSecond.trim(),
                    style: _brandStyle,
                  ),
                  textDirection: Directionality.of(context),
                  textScaler: scaler,
                )..layout();
                final brandWidth = math.min(
                  bounds.maxWidth - 32,
                  math.max(179.0, 112 + brand.width),
                );
                final brandWraps = 112 + brand.width > brandWidth;
                final brandHeight = brandWraps
                    ? 40 + 8 + brand.height + 4.4
                    : math.max(40.0, brand.height + 4.4);
                brand.dispose();
                final primaryHeight = math.max(50.0, scaler.scale(17) + 28);
                final secondaryHeight = math.max(50.0, scaler.scale(17) + 24);
                final scopeHeight = kSignerNetwork == 'testnet'
                    ? scaler.scale(25) + 12
                    : 0.0;
                final gap = notice != null
                    ? 40.0
                    : math.max(
                        40.0,
                        bounds.maxHeight -
                            top -
                            bottom -
                            brandHeight -
                            scopeHeight -
                            headingHeight -
                            52 -
                            primaryHeight -
                            16 -
                            secondaryHeight,
                      );
                return Padding(
                  padding: EdgeInsets.only(
                    top: MediaQuery.paddingOf(context).top,
                  ),
                  child: ClipRect(
                    child: SingleChildScrollView(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minWidth: bounds.maxWidth,
                          minHeight:
                              bounds.maxHeight -
                              MediaQuery.paddingOf(context).top,
                        ),
                        child: Padding(
                          padding: EdgeInsets.fromLTRB(
                            16,
                            top - MediaQuery.paddingOf(context).top,
                            16,
                            bottom,
                          ),
                          child: Column(
                            children: [
                              Semantics(
                                label: ScreenCopy.productName,
                                image: true,
                                child: ExcludeSemantics(
                                  child: SizedBox(
                                    width: brandWidth,
                                    child: Wrap(
                                      alignment: brandWraps
                                          ? WrapAlignment.center
                                          : WrapAlignment.start,
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      spacing: 6,
                                      runSpacing: 8,
                                      children: [
                                        const SizedBox(
                                          width: 106,
                                          height: 40,
                                          child: Center(
                                            child: VaultDraftAsset(
                                              'welcome-logo',
                                            ),
                                          ),
                                        ),
                                        Padding(
                                          padding: const EdgeInsets.only(
                                            top: 4.4,
                                          ),
                                          child: Text(
                                            ScreenCopy.productNameSecond.trim(),
                                            style: _brandStyle,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                              if (kSignerNetwork == 'testnet')
                                Padding(
                                  padding: const EdgeInsets.only(top: 12),
                                  child: Theme(
                                    data: buildAppTheme(Brightness.dark),
                                    child: VaultScopeLine(
                                      labels: [
                                        signerNetworkState.signerNetworkLabel,
                                      ],
                                      cautionLabels: {
                                        signerNetworkState.signerNetworkLabel,
                                      },
                                    ),
                                  ),
                                ),
                              SizedBox(height: gap),
                              Semantics(
                                header: true,
                                child: SizedBox(
                                  width: headingWidth,
                                  child: Text(
                                    ScreenCopy.vaultInYourHands,
                                    textAlign: TextAlign.center,
                                    style: headingStyle,
                                  ),
                                ),
                              ),
                              const SizedBox(height: 52),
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
                              _WelcomeAction(
                                key: const ValueKey('welcome-create'),
                                label: ScreenCopy.newVault,
                                identifier: VaultSemanticIds.setupCreate,
                                onPressed: onCreate,
                                primary: true,
                              ),
                              const SizedBox(height: 16),
                              _WelcomeAction(
                                key: const ValueKey('welcome-restore'),
                                label: ScreenCopy.importVault,
                                identifier: VaultSemanticIds.setupRestore,
                                onPressed: onRestore,
                                primary: false,
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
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

class _WelcomeAction extends StatelessWidget {
  const _WelcomeAction({
    super.key,
    required this.label,
    required this.identifier,
    required this.onPressed,
    required this.primary,
  });
  final String label, identifier;
  final VoidCallback? onPressed;
  final bool primary;
  @override
  Widget build(BuildContext context) => Semantics(
    key: ValueKey(identifier),
    identifier: identifier,
    label: label,
    button: true,
    enabled: onPressed != null,
    onTap: onPressed,
    excludeSemantics: true,
    child: Opacity(
      opacity: onPressed == null ? .38 : 1,
      child: SizedBox(
        width: 240,
        child: Material(
          color: Colors.transparent,
          child: Ink(
            decoration: BoxDecoration(
              color: primary ? null : const Color(0x1FF7F7F7),
              gradient: primary
                  ? const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xFF9CA1AE), Color(0xFF3C3C43)],
                    )
                  : null,
              border: primary
                  ? Border.all(color: Colors.white, width: 2)
                  : null,
              borderRadius: BorderRadius.circular(999),
            ),
            child: InkWell(
              onTap: onPressed,
              excludeFromSemantics: true,
              borderRadius: BorderRadius.circular(999),
              child: ConstrainedBox(
                constraints: BoxConstraints(minHeight: primary ? 46 : 50),
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 16,
                    vertical: 12,
                  ),
                  child: Center(
                    child: Text(
                      label,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        fontFamily: 'Geist',
                        fontSize: 16,
                        height: 17 / 16,
                        fontWeight: FontWeight.w500,
                        letterSpacing: -.04,
                        color: primary
                            ? const Color(0xFFE5E6E9)
                            : const Color(0xFFF7F7F7),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
