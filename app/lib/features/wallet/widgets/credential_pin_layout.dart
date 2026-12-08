import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/design/widgets/keyboard_inset_motion.dart';
import '../../../core/design/widgets/step_scaffold.dart';

/// Shared geometry for the admitted keypad and its empty, inert preparation.
/// The layout owns no input, focus, credential identity or native operation.
class CredentialPinLayout extends StatelessWidget {
  const CredentialPinLayout({
    super.key,
    required this.heading,
    required this.dots,
    required this.status,
    required this.keypad,
    required this.switches,
    required this.switchExtent,
    required this.statusExtent,
    required this.unlock,
  });
  final Widget Function(BuildContext, double) heading;
  final Widget dots, status, keypad;
  final List<Widget> switches;
  final double Function(BuildContext, double) switchExtent, statusExtent;
  final bool unlock;
  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, bounds) {
        final width = math.min(520.0, math.max(0.0, bounds.maxWidth - 48));
        final widthSide = ((width - 48) / 3).clamp(44.0, 76.0);
        final bottom = Dock.restingBottomFor(
          context,
          safeBottom: MediaQuery.paddingOf(context).bottom,
        );
        final switchHeight = switchExtent(context, width);
        final statusHeight = statusExtent(context, width);
        return CustomScrollView(
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                // Keep the keypad's resting geometry while the public heading
                // follows the closing IME. Heading shrink (36pt) and top overlap
                // (52pt on unlock) never resize or move the keypad.
                padding: EdgeInsets.fromLTRB(
                  24,
                  16,
                  24,
                  (36 + (unlock ? 52 : 0)) *
                      KeyboardInsetScope.progressOf(context),
                ),
                child: Center(
                  child: SizedBox(width: width, child: heading(context, width)),
                ),
              ),
            ),
            SliverLayoutBuilder(
              builder: (context, constraints) {
                // Like the native keypad, fit keys into the actual space left
                // after the rendered heading. Keep scrolling when even 44pt keys
                // and full-size guidance cannot fit at enlarged text or short height.
                final remaining = math.max(
                  0.0,
                  constraints.viewportMainAxisExtent -
                      constraints.precedingScrollExtent,
                );
                final heightSide =
                    (remaining -
                        bottom -
                        switchHeight -
                        statusHeight -
                        48 -
                        32) /
                    4;
                final side = math.min(widthSide, math.max(44.0, heightSide));
                final keypadHeight = side * 4 + 48 + 32;
                final height = math.max(
                  remaining,
                  statusHeight + keypadHeight + switchHeight + bottom,
                );
                return SliverToBoxAdapter(
                  child: SizedBox(
                    height: height,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(24, 0, 24, bottom),
                      child: Center(
                        child: SizedBox(
                          width: width,
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Expanded(
                                child: Center(
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      dots,
                                      const SizedBox(height: 12),
                                      status,
                                    ],
                                  ),
                                ),
                              ),
                              Center(
                                child: SizedBox(
                                  width: side * 3 + 48,
                                  height: keypadHeight,
                                  child: keypad,
                                ),
                              ),
                              ...switches,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ],
        );
      },
    );
  }
}
