// Adapted from Nikita’s Vault UI: lib/core/widgets/swap.dart.
// Source SHA-256: 094f476e79f1b3410ce18c9e436149d9b6855156172898a9ba2e4e6c043fd14a.
import 'package:flutter/widgets.dart';

import '../theme/design_tokens.dart';

/// Replaces one piece of content with another in the same place without ever
/// showing both: the old one fades out first, then the new one arrives.
///
/// A plain cross-fade paints old and new on top of each other for its whole
/// length, which reads as a double exposure — worst with text. Use this, not
/// a bare [AnimatedSwitcher], whenever content is swapped in place. Give the
/// child a key that changes with its content.
class Swap extends StatelessWidget {
  const Swap({
    super.key,
    required this.child,
    this.duration = const Duration(milliseconds: 240),
    this.rise = 0,
    this.scale = 1,
    this.alignment = Alignment.center,
  });

  final Widget child;

  /// Leaving and arriving together. The old content is gone after the first
  /// third of it; the rest belongs to the new content.
  final Duration duration;

  /// How far below its place the new content starts, in logical pixels.
  final double rise;

  /// The size the new content starts at. Never 0: things don't come from
  /// nothing.
  final double scale;

  /// Where old and new sit when they differ in size.
  final AlignmentGeometry alignment;

  /// The share of [duration] the old content takes to leave.
  static const _leave = 0.34;

  @override
  Widget build(BuildContext context) {
    final still = VaultMotion.reduced(context) || (rise == 0 && scale == 1);
    return AnimatedSwitcher(
      duration: duration,
      // Arriving waits for the old content to go, then eases in.
      switchInCurve: const Interval(_leave, 1, curve: VaultMotion.easeOut),
      // Leaving runs this curve backwards: gone within the first [_leave].
      switchOutCurve: const Interval(1 - _leave, 1),
      layoutBuilder: (current, previous) => Stack(
        alignment: alignment,
        children: [
          for (final child in previous)
            IgnorePointer(
              child: ExcludeSemantics(child: ExcludeFocus(child: child)),
            ),
          ?current,
        ],
      ),
      transitionBuilder: (child, animation) {
        final fade = FadeTransition(opacity: animation, child: child);
        if (still) return fade;
        return AnimatedBuilder(
          animation: animation,
          child: fade,
          builder: (context, child) {
            // Only arriving moves. Leaving is a plain, quick fade.
            final t = animation.status == AnimationStatus.reverse
                ? 1.0
                : animation.value;
            return Transform.translate(
              offset: Offset(0, rise * (1 - t)),
              child: Transform.scale(
                scale: scale + (1 - scale) * t,
                child: child,
              ),
            );
          },
        );
      },
      child: child,
    );
  }
}

/// A number that rolls to its next value like a counter wheel: the old value
/// slides out through one edge of its line while the new one slides in
/// through the other. They move together, a full line apart, and the line is
/// clipped, so the two never sit on top of each other.
///
/// A rising number rolls upwards, a falling one downwards.
class Roll extends StatefulWidget {
  const Roll({
    super.key,
    required this.value,
    this.style,
    this.duration = const Duration(milliseconds: 260),
  });

  final int value;

  /// Falls back to the ambient text style.
  final TextStyle? style;
  final Duration duration;

  @override
  State<Roll> createState() => _RollState();
}

class _RollState extends State<Roll> {
  bool _rising = true;

  @override
  void didUpdateWidget(Roll oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.value != oldWidget.value) {
      _rising = widget.value > oldWidget.value;
    }
  }

  @override
  Widget build(BuildContext context) {
    final number = Text(
      '${widget.value}',
      key: ValueKey(widget.value),
      style: widget.style,
    );
    if (VaultMotion.reduced(context)) {
      return Swap(duration: widget.duration, child: number);
    }

    return ClipRect(
      child: AnimatedSwitcher(
        duration: widget.duration,
        switchInCurve: VaultMotion.easeOut,
        // The mirror image, so the leaving value keeps exactly one line
        // ahead of the arriving one.
        switchOutCurve: VaultMotion.easeOut.flipped,
        layoutBuilder: (current, previous) => Stack(
          alignment: Alignment.center,
          children: [...previous, ?current],
        ),
        transitionBuilder: (child, animation) {
          final arriving = child.key == ValueKey(widget.value);
          final from = (_rising ? 1.0 : -1.0) * (arriving ? 1 : -1);
          return SlideTransition(
            position: Tween(
              begin: Offset(0, from),
              end: Offset.zero,
            ).animate(animation),
            child: child,
          );
        },
        child: number,
      ),
    );
  }
}
