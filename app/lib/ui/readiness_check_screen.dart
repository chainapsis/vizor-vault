import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'setup_components.dart';
import 'design_tokens.dart';

/// Displays the existing native probe; animation never schedules another probe.
class ReadinessCheckScreen extends StatelessWidget {
  const ReadinessCheckScreen({super.key, required this.onBack});
  final VoidCallback onBack;
  @override
  Widget build(BuildContext context) => SetupPage(
    title: ScreenCopy.deviceReadinessCheck,
    onBack: onBack,
    child: Column(
      children: [
        const SizedBox(height: 132),
        Center(
          child: LayoutBuilder(
            builder: (context, bounds) {
              final largeText = MediaQuery.textScalerOf(context).scale(18) > 27;
              final dimension = math.min(
                bounds.maxWidth,
                largeText ? 288.0 : 234.0,
              );
              return SizedBox.square(
                dimension: dimension,
                child: Stack(
                  alignment: Alignment.center,
                  children: [
                    Positioned.fill(
                      child: CircularProgressIndicator(
                        strokeWidth: 6,
                        backgroundColor: context.secondaryText.withValues(
                          alpha: .4,
                        ),
                        color: Theme.of(context).colorScheme.onSurface,
                        value: VaultMotion.reduced(context) ? .25 : null,
                      ),
                    ),
                    Padding(
                      padding: const EdgeInsets.all(40),
                      child: Text(
                        ScreenCopy.checkingYourDevice,
                        textAlign: TextAlign.center,
                        style: setupHeadingStyle(context),
                      ),
                    ),
                  ],
                ),
              );
            },
          ),
        ),
        const SizedBox(height: 56),
        Semantics(
          liveRegion: true,
          child: Text(
            ScreenCopy.checkingPhoneProtection,
            textAlign: TextAlign.center,
            style: setupHeadingStyle(context),
          ),
        ),
      ],
    ),
  );
}
