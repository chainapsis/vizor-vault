import 'package:flutter/widgets.dart';

/// Follows the engine's current inset; it owns no timer, curve or guessed height.
final class KeyboardInsetMotion {
  const KeyboardInsetMotion._(
    this.startInset,
    this.endInset,
    this._from,
    this._to,
    this.shownInset,
  );
  final double startInset, endInset, _from, _to;
  final double shownInset;

  factory KeyboardInsetMotion.retarget({
    required double currentInset,
    required double endInset,
    KeyboardInsetMotion? previous,
  }) {
    // A second notification (including start == end) can announce the final
    // guide frame while the engine is still animating toward it. Continue
    // from the inset already published to the current widget tree.
    final current = currentInset;
    final target = endInset > 0 ? 1.0 : 0.0;
    final from =
        previous?.progressAt(current) ??
        (current > 0
            ? (endInset > 0 ? (current / endInset).clamp(0.0, 1.0) : 1.0)
            : 0.0);
    return KeyboardInsetMotion._(
      current,
      endInset,
      from,
      target,
      endInset > 0 ? endInset : previous?.shownInset ?? current,
    );
  }

  double progressAt(double inset) {
    if (startInset == endInset) return _to;
    final fraction = ((inset - startInset) / (endInset - startInset)).clamp(
      0.0,
      1.0,
    );
    return _from + (_to - _from) * fraction;
  }
}

/// One OS-driven progress value and keyboard endpoint for the app host.
class KeyboardInsetScope extends InheritedWidget {
  const KeyboardInsetScope({
    super.key,
    required this.progress,
    this.shownInset = 0,
    this.targetInset = 0,
    required super.child,
  });
  final double progress;
  final double shownInset;
  final double targetInset;

  static double targetInsetOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<KeyboardInsetScope>()
          ?.targetInset ??
      0;

  static double shownInsetOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<KeyboardInsetScope>()
          ?.shownInset ??
      0;

  static double progressOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<KeyboardInsetScope>()
          ?.progress ??
      0;

  @override
  bool updateShouldNotify(KeyboardInsetScope oldWidget) =>
      oldWidget.progress != progress ||
      oldWidget.shownInset != shownInset ||
      oldWidget.targetInset != targetInset;
}
