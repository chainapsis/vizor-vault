// Adapted from Nikita’s Vault UI: lib/core/widgets/phase_slide.dart.
// Source SHA-256: c9347a9705fcfb390ce6f43e8199974e2cc9dfa3fc24cdd62b0b82d6ac4d5e0c.
import 'package:flutter/widgets.dart';

import '../theme/design_tokens.dart';

/// Moves between the steps of a multi-part entry (set PIN → confirm PIN) the
/// way iOS passcode setup does: the whole block leaves one way and the next
/// arrives from the other, so the person sees their input move on rather than
/// vanish. Going back plays the same path in reverse. Reduced motion
/// cross-fades.
class PhaseSlide extends StatefulWidget {
  const PhaseSlide({super.key, required this.phase, required this.child});

  /// Increase to move forward, decrease to move back.
  final int phase;
  final Widget child;

  @override
  State<PhaseSlide> createState() => _PhaseSlideState();
}

class _PhaseSlideState extends State<PhaseSlide> {
  static const _curve = Cubic(0.32, 0.72, 0, 1);
  bool _forward = true;

  @override
  void didUpdateWidget(PhaseSlide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.phase != oldWidget.phase) {
      _forward = widget.phase > oldWidget.phase;
    }
  }

  @override
  Widget build(BuildContext context) {
    final reduced = VaultMotion.reduced(context);
    return AnimatedSwitcher(
      duration: reduced ? VaultMotion.quick : const Duration(milliseconds: 420),
      switchInCurve: _curve,
      // Mirror the curve so the outgoing block starts moving on the same frame
      // the incoming one does.
      switchOutCurve: _curve.flipped,
      layoutBuilder: (current, previous) => Stack(
        alignment: Alignment.topCenter,
        fit: StackFit.passthrough,
        clipBehavior: Clip.none,
        children: [
          for (final child in previous)
            IgnorePointer(
              child: ExcludeSemantics(child: ExcludeFocus(child: child)),
            ),
          ?current,
        ],
      ),
      transitionBuilder: (child, animation) {
        if (reduced) return FadeTransition(opacity: animation, child: child);
        final incoming = child.key == ValueKey(widget.phase);
        final dir = _forward ? 1.0 : -1.0;
        return SlideTransition(
          position: Tween(
            begin: Offset(incoming ? dir : -dir, 0),
            end: Offset.zero,
          ).animate(animation),
          child: FadeTransition(opacity: animation, child: child),
        );
      },
      child: KeyedSubtree(key: ValueKey(widget.phase), child: widget.child),
    );
  }
}
