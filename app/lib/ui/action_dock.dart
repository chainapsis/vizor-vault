import 'package:flutter/material.dart';

import 'design_tokens.dart';

/// Prioritizes warnings when the viewport has little room for scaled text.
bool usesCompactConsentLayout(BuildContext context) {
  final height =
      MediaQuery.sizeOf(context).height -
      MediaQuery.paddingOf(context).vertical;
  final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
  return height / textScale < 380;
}

/// Keeps a task's primary action within the bottom safe area.
///
/// The owning Scaffold reserves space for this surface; it never covers the
/// scrollable task content or changes the action's admission conditions.
class HazeActionDock extends StatelessWidget {
  const HazeActionDock({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: DecoratedBox(
      decoration: BoxDecoration(
        border: Border(top: BorderSide(color: Theme.of(context).dividerColor)),
      ),
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: HazeSizing.contentWidth,
            ),
            child: LayoutBuilder(
              builder: (context, bounds) => Padding(
                padding: EdgeInsets.fromLTRB(
                  bounds.maxWidth < HazeSizing.compactWidth
                      ? HazeSpacing.compactInset
                      : HazeSpacing.lg,
                  usesCompactConsentLayout(context)
                      ? HazeSpacing.xs
                      : HazeSpacing.sm,
                  bounds.maxWidth < HazeSizing.compactWidth
                      ? HazeSpacing.compactInset
                      : HazeSpacing.lg,
                  usesCompactConsentLayout(context)
                      ? HazeSpacing.sm
                      : HazeSpacing.md,
                ),
                child: SizedBox(width: double.infinity, child: child),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
