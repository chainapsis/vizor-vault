part of 'step_scaffold.dart';

/// Bottom action area, padded for the home indicator.
class Dock extends StatelessWidget {
  const Dock({
    super.key,
    required this.children,
    this.below,
    this.horizontalPadding = VaultSpace.page,
    this.restingBottom,
  });

  final List<Widget> children;
  final Widget? below;
  final double horizontalPadding;
  final double? restingBottom;

  static const gap = VaultSpace.sm;
  static const belowGap = VaultSpace.xl;

  /// Android controls clear the navigation bar by 16pt; iOS keeps its inset.
  static double restingBottomFor(BuildContext context, {double? safeBottom}) =>
      math.max(
        (safeBottom ?? MediaQuery.viewPaddingOf(context).bottom) +
            (Theme.of(context).platform == TargetPlatform.android
                ? VaultSpace.md
                : 0),
        VaultSpace.md,
      );

  @override
  Widget build(BuildContext context) {
    // The resized scaffold places the last action 12pt above a docked IME,
    // matching Vizor's mobile footer. At rest also clear Android navigation.
    final rest = restingBottom ?? restingBottomFor(context);
    final bottom = rest + (12 - rest) * KeyboardInsetScope.progressOf(context);
    return VaultToastAnchor(
      edge: VaultToastEdge.dock,
      child: Padding(
        padding: EdgeInsets.fromLTRB(0, 4, 0, bottom),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = 0; i < children.length; i++) ...[
              if (i > 0) const SizedBox(height: gap),
              if (i == children.length - 1)
                VaultKeyboardDismissDock(
                  centerAction: children.length > 1,
                  horizontalPadding: horizontalPadding,
                  child: children[i],
                )
              else
                Padding(
                  padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
                  child: children[i],
                ),
            ],
            if (below != null) ...[
              const SizedBox(height: belowGap),
              Padding(
                padding: EdgeInsets.symmetric(horizontal: horizontalPadding),
                child: below!,
              ),
            ],
          ],
        ),
      ),
    );
  }
}
