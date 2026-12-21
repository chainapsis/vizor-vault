// Adapted from Nikita’s Vault UI: lib/core/widgets/pressable.dart.
// Source SHA-256: 55a26239bed91a8a5e24ca83934fed93cbc182dfc99906a5e30389cabdef2d1a.
import 'package:flutter/widgets.dart';

import '../theme/design_tokens.dart';
import '../theme/tokens.dart' show VaultColors;

typedef PressedBuilder = Widget Function(BuildContext context, bool pressed);

/// Anything tappable. Responds on pointer-down (not on release) with a subtle
/// scale, so the interface feels like it heard the finger immediately.
class Pressable extends StatefulWidget {
  const Pressable({
    super.key,
    required this.onPressed,
    this.child,
    this.builder,
    this.scale = 0.97,
    this.identifier,
    this.semanticLabel,
    this.expanded,
    this.selected,
    this.checked,
    this.focusNode,
    this.keepFocusWhenDisabled = false,
  }) : assert(child != null || builder != null);

  final VoidCallback? onPressed;
  final Widget? child;
  final PressedBuilder? builder;
  final double scale;
  final String? identifier;
  final String? semanticLabel;
  final bool? expanded;
  final bool? selected;
  final bool? checked;
  final FocusNode? focusNode;
  final bool keepFocusWhenDisabled;

  @override
  State<Pressable> createState() => _PressableState();
}

class _PressableState extends State<Pressable> {
  bool _pressed = false;
  Offset? _origin;
  bool _focused = false;

  bool get _enabled => widget.onPressed != null;

  void _setPressed(bool value) {
    if (_pressed != value && mounted) setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final pressed = _enabled && _pressed;
    final content = widget.builder?.call(context, pressed) ?? widget.child!;
    final reduced = VaultMotion.reduced(context);
    final identifier = widget.identifier;
    return Semantics(
      key: identifier == null ? null : ValueKey(identifier),
      container: true,
      identifier: identifier,
      button: widget.checked == null,
      enabled: _enabled,
      selected: widget.selected,
      expanded: widget.expanded,
      checked: widget.checked,
      label: widget.semanticLabel,
      excludeSemantics: widget.semanticLabel != null,
      onTap: widget.onPressed,
      child: FocusableActionDetector(
        focusNode: widget.focusNode,
        enabled: _enabled || widget.keepFocusWhenDisabled,
        onShowFocusHighlight: (focused) => setState(() => _focused = focused),
        actions: <Type, Action<Intent>>{
          ActivateIntent: CallbackAction<ActivateIntent>(
            onInvoke: (_) {
              widget.onPressed?.call();
              return null;
            },
          ),
        },
        child: Listener(
          onPointerDown: _enabled
              ? (event) {
                  _origin = event.position;
                  _setPressed(true);
                }
              : null,
          onPointerMove: (event) {
            final origin = _origin;
            if (origin != null && (event.position - origin).distance > 14) {
              _setPressed(false);
            }
          },
          onPointerUp: (_) => _setPressed(false),
          onPointerCancel: (_) => _setPressed(false),
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: widget.onPressed,
            excludeFromSemantics: true,
            child: AnimatedScale(
              scale: pressed && !reduced ? widget.scale : 1,
              duration: reduced ? Duration.zero : VaultMotion.press,
              curve: VaultMotion.easeOut,
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  border: _focused && (_enabled || widget.keepFocusWhenDisabled)
                      ? Border.all(
                          color:
                              DefaultTextStyle.of(context).style.color ??
                              VaultColors.focusOutline,
                          width: 2,
                        )
                      : null,
                  borderRadius: BorderRadius.circular(24),
                ),
                child: content,
              ),
            ),
          ),
        ),
      ),
    );
  }
}
