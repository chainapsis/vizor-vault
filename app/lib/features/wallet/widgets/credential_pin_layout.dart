import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../../core/design/theme/theme.dart';
import '../../../core/design/widgets/step_scaffold.dart';
import 'credential_scroll_controller.dart';

/// Shared geometry for the admitted keypad and its empty, inert preparation.
/// The layout owns no input, focus, credential identity or native operation.
class CredentialPinLayout extends StatefulWidget {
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
    this.headingReserve = 0,
  });
  final Widget Function(BuildContext, double) heading;
  final Widget dots, status, keypad;
  final List<Widget> switches;
  final double Function(BuildContext, double) switchExtent, statusExtent;
  final bool unlock;
  final double headingReserve;

  @override
  State<CredentialPinLayout> createState() => _CredentialPinLayoutState();
}

class _CredentialPinLayoutState extends State<CredentialPinLayout> {
  final _scroll = CredentialScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final type = context.type.keypad;
    final line =
        MediaQuery.textScalerOf(context).scale(type.fontSize!) * type.height!;
    final minSide = math.max(44.0, line + 12);
    final enlargedUnlock = widget.unlock && minSide > 44;
    // The position clamps this once to the measured overflow. Subsequent
    // edits and rebuilds leave the reader's scroll position alone.
    if (enlargedUnlock && !_scroll.hasClients) {
      _scroll.layoutOffset = double.infinity;
    }
    return LayoutBuilder(
      builder: (context, bounds) {
        final width = math.min(520.0, math.max(0.0, bounds.maxWidth - 48));
        final widthSide = ((width - 48) / 3).clamp(44.0, 76.0);
        final bottom = Dock.restingBottomFor(
          context,
          safeBottom: MediaQuery.paddingOf(context).bottom,
        );
        final switchHeight = widget.switchExtent(context, width);
        final statusHeight = widget.statusExtent(context, width);
        return CustomScrollView(
          controller: _scroll,
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                // Keep the keypad's resting geometry while the public heading
                // follows the closing IME. Heading shrink (36pt) and top overlap
                // (52pt on unlock) never resize or move the keypad.
                padding: EdgeInsets.fromLTRB(24, 16, 24, widget.headingReserve),
                child: Center(
                  child: SizedBox(
                    width: width,
                    child: widget.heading(context, width),
                  ),
                ),
              ),
            ),
            SliverLayoutBuilder(
              builder: (context, constraints) {
                // Let the body scroll before shrinking below the digit line
                // and its 6pt clearance on each side.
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
                final side = math.min(widthSide, math.max(minSide, heightSide));
                final keypadHeight = side * 4 + 48 + 32;
                final height = math.max(
                  remaining,
                  statusHeight + keypadHeight + switchHeight + bottom,
                );
                // On enlarged unlock prompts, clear the clipped logo/title
                // above the prompt without spending space needed by the keys.
                final prompt = context.type.body;
                final promptHeight =
                    MediaQuery.textScalerOf(context).scale(prompt.fontSize!) *
                    prompt.height!;
                final tail = enlargedUnlock && height > remaining
                    ? (constraints.viewportMainAxisExtent -
                              height -
                              promptHeight -
                              8)
                          .clamp(0.0, 40.0)
                    : 0.0;
                return SliverToBoxAdapter(
                  child: SizedBox(
                    height: height + tail,
                    child: Padding(
                      padding: EdgeInsets.fromLTRB(24, 0, 24, bottom + tail),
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
                                      widget.dots,
                                      const SizedBox(height: 12),
                                      widget.status,
                                    ],
                                  ),
                                ),
                              ),
                              Center(
                                child: SizedBox(
                                  width: side * 3 + 48,
                                  height: keypadHeight,
                                  child: widget.keypad,
                                ),
                              ),
                              ...widget.switches,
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
