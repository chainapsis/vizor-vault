import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';

/// Public geometry shared by the active editor and its retired mask.
/// Keeps the established card height while centering one input/placeholder.
class VaultSecretFieldContent extends StatelessWidget {
  const VaultSecretFieldContent({
    super.key,
    required this.label,
    required this.valueStyle,
    required this.showPlaceholder,
    required this.child,
  });

  final String label;
  final TextStyle valueStyle;
  final bool showPlaceholder;
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final scaler = MediaQuery.textScalerOf(context);
      double height(String text, TextStyle style) {
        final painter = TextPainter(
          text: TextSpan(text: text, style: style),
          textDirection: Directionality.of(context),
          textScaler: scaler,
        )..layout(maxWidth: constraints.maxWidth);
        final result = painter.height;
        painter.dispose();
        return result;
      }

      // Preserve the existing label + input height, including wrapped labels
      // at large text sizes. Neither measurement contains an entered value.
      final minimum =
          height(label, context.type.footnote) +
          8 +
          height('\u200b', valueStyle);
      return ConstrainedBox(
        constraints: BoxConstraints(minHeight: minimum),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Stack(
            alignment: AlignmentDirectional.centerStart,
            children: [
              if (showPlaceholder)
                Text(
                  label,
                  style: context.type.body.copyWith(
                    color: context.colors.inkTertiary,
                  ),
                ),
              child,
            ],
          ),
        ),
      );
    },
  );
}
