import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'setup_components.dart';
import 'design_tokens.dart';

/// The ring follows the public probe's lifetime. Reduced motion is static.
class ReadinessCheckScreen extends StatelessWidget {
  const ReadinessCheckScreen({super.key, required this.onBack});
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final dark = buildAppTheme(Brightness.dark);
    return Theme(
      data: dark.copyWith(
        scaffoldBackgroundColor: AppColors.readinessGround,
        appBarTheme: dark.appBarTheme.copyWith(
          backgroundColor: AppColors.readinessGround,
          foregroundColor: AppColors.darkHeading,
          systemOverlayStyle: SystemUiOverlayStyle.light,
        ),
      ),
      child: Builder(
        builder: (context) => SetupPage(
          title: ScreenCopy.deviceReadinessCheck,
          onBack: onBack,
          contentAlignment: const Alignment(0, -.55),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              LayoutBuilder(
                builder: (context, bounds) => SizedBox.square(
                  dimension: math.min(bounds.maxWidth, 258),
                  child: Stack(
                    alignment: Alignment.center,
                    children: [
                      Positioned.fill(
                        child: CircularProgressIndicator(
                          strokeWidth: 3,
                          backgroundColor: context.mutedIcon,
                          color: AppColors.vaultLockPink,
                          value: VaultMotion.reduced(context) ? .25 : null,
                        ),
                      ),
                      Image.asset(
                        'assets/marks/vault-lock-symbol.webp',
                        height: 113,
                        excludeFromSemantics: true,
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 92),
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxWidth: MediaQuery.textScalerOf(context).scale(196),
                ),
                child: Semantics(
                  liveRegion: true,
                  child: Text(
                    ScreenCopy.checkingPhoneProtection,
                    textAlign: TextAlign.center,
                    style: setupHeadingStyle(context),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
