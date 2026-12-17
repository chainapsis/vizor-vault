part of 'receive_address_screen.dart';

/// Moves My address between its two views like turning a page: the view
/// being left steps back and slides away while the chosen one comes forward.
/// The leaving copy is drawn without any address ([concealed]). Reduce Motion
/// switches at once.
class _KindSwitchTransition extends StatefulWidget {
  const _KindSwitchTransition({
    required this.quantumSafe,
    required this.concealed,
    required this.child,
  });

  final bool quantumSafe;
  final Widget Function(bool quantumSafe) concealed;
  final Widget child;

  @override
  State<_KindSwitchTransition> createState() => _KindSwitchTransitionState();
}

class _KindSwitchTransitionState extends State<_KindSwitchTransition>
    with SingleTickerProviderStateMixin {
  static const _curve = Cubic(0.32, 0.72, 0, 1);
  static const _recede = .06;
  late final AnimationController _switch = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 300),
    value: 1,
  );
  bool? _from;

  @override
  void didUpdateWidget(_KindSwitchTransition oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.quantumSafe == oldWidget.quantumSafe) return;
    if (VaultMotion.reduced(context)) {
      _from = null;
      _switch.value = 1;
      return;
    }
    _from = oldWidget.quantumSafe;
    _switch.forward(from: 0).whenCompleteOrCancel(() {
      if (mounted) setState(() => _from = null);
    });
  }

  @override
  void dispose() {
    _switch.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final from = _from;
    if (from == null) return widget.child;
    return LayoutBuilder(
      builder: (context, box) => AnimatedBuilder(
        animation: _switch,
        builder: (context, _) {
          final t = _curve.transform(_switch.value);
          // Quantum-Safe sits to the right of Shielded.
          final direction = widget.quantumSafe ? 1.0 : -1.0;
          final travel = box.maxWidth + 24;
          Widget place(Widget child, double page) {
            final distance = page.abs().clamp(0.0, 1.0);
            return Transform.translate(
              offset: Offset(page * travel, 0),
              child: Transform.scale(
                scale: 1 - _recede * distance,
                child: Opacity(opacity: 1 - .5 * distance, child: child),
              ),
            );
          }

          return Stack(
            alignment: Alignment.topCenter,
            clipBehavior: Clip.none,
            children: [
              IgnorePointer(
                child: ExcludeSemantics(
                  child: place(widget.concealed(from), -direction * t),
                ),
              ),
              place(widget.child, direction * (1 - t)),
            ],
          );
        },
      ),
    );
  }
}

/// Two equal choices; the selected one sits on the raised surface. When a
/// label cannot fit on one line beside the other, the choices stack instead.
class _AddressKindSwitch extends StatelessWidget {
  const _AddressKindSwitch({
    required this.quantumSafe,
    required this.onChanged,
  });

  final bool quantumSafe;
  final ValueChanged<bool>? onChanged;

  static const _labels = [
    ScreenCopy.shieldedAddressKind,
    ScreenCopy.quantumSafeAddressKind,
  ];

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    TextStyle styleFor(bool selected) => context.type.callout.copyWith(
      color: selected ? colors.ink : colors.inkSecondary,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
    );
    Widget option(bool value, String identifier, {bool sliding = false}) {
      final selected = value == quantumSafe;
      final label = _labels[value ? 1 : 0];
      return Pressable(
        identifier: identifier,
        semanticLabel: label,
        selected: selected,
        onPressed: onChanged == null || selected
            ? null
            : () => onChanged!(value),
        child: AnimatedContainer(
          duration: VaultMotion.reduced(context)
              ? Duration.zero
              : VaultMotion.base,
          curve: VaultMotion.easeOut,
          constraints: const BoxConstraints(minHeight: 40),
          alignment: Alignment.center,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          // In a row one shared thumb slides under the choices instead.
          decoration: BoxDecoration(
            color: selected && !sliding ? colors.surface : null,
            borderRadius: BorderRadius.circular(10),
            border: selected && !sliding
                ? Border.all(color: colors.hairline)
                : null,
          ),
          child: AnimatedDefaultTextStyle(
            duration: VaultMotion.reduced(context)
                ? Duration.zero
                : const Duration(milliseconds: 160),
            curve: Curves.easeOut,
            style: styleFor(selected),
            child: Text(label, textAlign: TextAlign.center),
          ),
        ),
      );
    }

    return DecoratedBox(
      decoration: BoxDecoration(
        color: colors.surfaceSunken,
        borderRadius: BorderRadius.circular(14),
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: LayoutBuilder(
          builder: (context, constraints) {
            final scaler = MediaQuery.textScalerOf(context);
            final widest = _labels
                .map((label) {
                  final painter = TextPainter(
                    text: TextSpan(text: label, style: styleFor(true)),
                    textScaler: scaler,
                    textDirection: Directionality.of(context),
                    maxLines: 1,
                  )..layout();
                  final width = painter.width;
                  painter.dispose();
                  return width;
                })
                .reduce(math.max);
            final side = (constraints.maxWidth - 4) / 2;
            final shielded = option(
              false,
              VaultSemanticIds.receiveAddressShielded,
            );
            final quantum = option(
              true,
              VaultSemanticIds.receiveAddressQuantumSafe,
            );
            if (widest + 24 > side) {
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [shielded, const SizedBox(height: 4), quantum],
              );
            }
            return Stack(
              children: [
                AnimatedPositioned(
                  duration: VaultMotion.reduced(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 160),
                  curve: Curves.easeOut,
                  top: 0,
                  bottom: 0,
                  left: quantumSafe ? side + 4 : 0,
                  width: side,
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: colors.surface,
                      borderRadius: BorderRadius.circular(10),
                      border: Border.all(color: colors.hairline),
                    ),
                  ),
                ),
                Row(
                  children: [
                    Expanded(
                      child: option(
                        false,
                        VaultSemanticIds.receiveAddressShielded,
                        sliding: true,
                      ),
                    ),
                    const SizedBox(width: 4),
                    Expanded(
                      child: option(
                        true,
                        VaultSemanticIds.receiveAddressQuantumSafe,
                        sliding: true,
                      ),
                    ),
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
