part of 'receive_address_screen.dart';

/// Swipe anywhere in the body. Both QR plates stay mounted as they slide
/// above the stationary owner and address.
class _AddressPages extends StatefulWidget {
  const _AddressPages({
    required this.page,
    required this.postQuantum,
    required this.onChanged,
    required this.onSettle,
    required this.shielded,
    required this.postQuantumPlate,
    required this.details,
    required this.availableHeight,
    required this.maxSide,
  });

  final AnimationController page;
  final bool postQuantum;

  /// Null while the choice cannot change.
  final ValueChanged<bool>? onChanged;

  /// The finger left. The screen moves [page] to the chosen side.
  final VoidCallback onSettle;
  final Widget shielded, postQuantumPlate, details;
  final double availableHeight, maxSide;

  @override
  State<_AddressPages> createState() => _AddressPagesState();
}

class _AddressDrag extends HorizontalDragGestureRecognizer {
  bool Function(Offset)? reserved;

  @override
  bool isPointerAllowed(PointerEvent event) =>
      reserved?.call(event.position) != true && super.isPointerAllowed(event);
}

class _AddressPagesState extends State<_AddressPages> {
  static const _recede = .06;
  static const _flingVelocity = 365.0;
  double _travel = 1;

  /// The finger's own position. Under Reduce Motion the pages do not follow it.
  double? _finger;

  void _start(DragStartDetails _) {
    if (widget.onChanged == null) return;
    widget.page.stop();
    _finger = widget.page.value;
  }

  void _update(DragUpdateDetails details) {
    final finger = _finger;
    if (finger == null || widget.onChanged == null) return;
    _finger = (finger - (details.primaryDelta ?? 0) / _travel).clamp(0.0, 1.0);
    if (VaultMotion.reduced(context)) return;
    widget.page.value = _finger!;
    _choose(_finger! >= .5);
  }

  void _end(DragEndDetails details) {
    final finger = _finger;
    if (finger == null) return;
    _finger = null;
    final velocity = details.primaryVelocity ?? 0;
    _choose(velocity.abs() >= _flingVelocity ? velocity < 0 : finger >= .5);
    widget.onSettle();
  }

  void _cancel() {
    if (_finger == null) return;
    _finger = null;
    widget.onSettle();
  }

  void _choose(bool postQuantum) {
    if (postQuantum != widget.postQuantum) widget.onChanged?.call(postQuantum);
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      _travel = box.maxWidth + 24;
      final ios = Theme.of(context).platform == TargetPlatform.iOS;
      final rtl = Directionality.of(context) == TextDirection.rtl;
      final width = MediaQuery.sizeOf(context).width;
      return RawGestureDetector(
        behavior: HitTestBehavior.translucent,
        excludeFromSemantics: true,
        gestures: {
          TapGestureRecognizer:
              GestureRecognizerFactoryWithHandlers<TapGestureRecognizer>(
                TapGestureRecognizer.new,
                (tap) => tap.onTap = () {},
              ),
          _AddressDrag: GestureRecognizerFactoryWithHandlers<_AddressDrag>(
            _AddressDrag.new,
            (drag) => drag
              ..gestureSettings = MediaQuery.gestureSettingsOf(context)
              ..onStart = _start
              ..onUpdate = _update
              ..onEnd = _end
              ..onCancel = _cancel
              ..reserved = (point) =>
                  ios &&
                  (rtl ? width - point.dx : point.dx) <= vaultBackEdgeWidth,
          ),
        },
        child: _ReceiveAddressLayout(
          availableHeight: widget.availableHeight,
          maxSide: widget.maxSide,
          details: widget.details,
          qr: AnimatedBuilder(
            animation: widget.page,
            builder: (context, _) {
              final page = widget.page.value;
              Widget place(
                Widget child,
                double offset,
                bool chosen,
                Animation<double> opacity,
              ) {
                final distance = offset.abs().clamp(0.0, 1.0);
                return Offstage(
                  offstage: distance == 1,
                  child: ExcludeSemantics(
                    excluding: !chosen,
                    child: IgnorePointer(
                      ignoring: !chosen,
                      child: Transform.translate(
                        offset: Offset(offset * _travel, 0),
                        child: Transform.scale(
                          scale: 1 - _recede * distance,
                          child: FadeTransition(opacity: opacity, child: child),
                        ),
                      ),
                    ),
                  ),
                );
              }

              return Stack(
                fit: StackFit.expand,
                clipBehavior: Clip.none,
                children: [
                  place(
                    widget.shielded,
                    -page,
                    !widget.postQuantum && page == 0,
                    widget.page.drive(Tween(begin: 1.0, end: .5)),
                  ),
                  place(
                    widget.postQuantumPlate,
                    1 - page,
                    widget.postQuantum && page == 1,
                    widget.page.drive(Tween(begin: .5, end: 1.0)),
                  ),
                ],
              );
            },
          ),
        ),
      );
    },
  );
}

/// Two equal choices, each led by its pool sign; the selected one sits on the
/// raised surface. When a choice cannot fit on one line beside the other, the
/// choices stack instead.
class _AddressKindSwitch extends StatelessWidget {
  const _AddressKindSwitch({
    required this.postQuantum,
    required this.onChanged,
  });

  final bool postQuantum;
  final ValueChanged<bool>? onChanged;

  // The second address is post-quantum; its owner line below says so.
  static const _labels = [
    ScreenCopy.shieldedAddressKind,
    ScreenCopy.transparent,
  ];
  static const _icon = 18.0, _iconGap = 6.0, _inset = 4.0;

  @override
  Widget build(BuildContext context) {
    final colors = context.colors;
    TextStyle styleFor(bool selected) => context.type.callout.copyWith(
      color: selected ? colors.ink : colors.inkSecondary,
      fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
    );
    Widget option(bool value, String identifier, {bool sliding = false}) {
      final selected = value == postQuantum;
      final label = _labels[value ? 1 : 0];
      return Pressable(
        identifier: identifier,
        semanticLabel: label,
        selected: selected,
        onPressed: onChanged == null || selected
            ? null
            : () => onChanged!(value),
        // In a row the track's own inset is part of the target: 40pt drawn,
        // 48pt tapped. A stacked choice draws its whole target.
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: sliding ? _inset : 0),
          child: AnimatedContainer(
            duration: VaultMotion.reduced(context)
                ? Duration.zero
                : VaultMotion.base,
            curve: VaultMotion.easeOut,
            constraints: BoxConstraints(minHeight: sliding ? 40 : 48),
            alignment: Alignment.center,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
            // In a row one shared thumb slides under the choices instead.
            decoration: BoxDecoration(
              color: selected && !sliding ? colors.surface : null,
              borderRadius: BorderRadius.circular(999),
              boxShadow: selected && !sliding
                  ? VaultShadows.raised(colors)
                  : null,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                PoolIcon(shielded: !value, size: _icon),
                const SizedBox(width: _iconGap),
                Flexible(
                  child: AnimatedDefaultTextStyle(
                    duration: VaultMotion.reduced(context)
                        ? Duration.zero
                        : VaultMotion.shortFade,
                    curve: Curves.easeOut,
                    style: styleFor(selected),
                    child: Text(label, textAlign: TextAlign.center),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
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
        // The track's inset on each side, then the gap between choices.
        final side = (constraints.maxWidth - 8 - 4) / 2;
        final stacked = widest + _icon + _iconGap + 24 > side;
        return DecoratedBox(
          decoration: BoxDecoration(
            color: colors.surfaceSunken,
            // A pill around one row; stacked choices keep their own pills.
            borderRadius: BorderRadius.circular(stacked ? 24 : 999),
          ),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: _inset,
              vertical: stacked ? _inset : 0,
            ),
            child: stacked
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      option(false, VaultSemanticIds.receiveAddressShielded),
                      const SizedBox(height: _inset),
                      option(true, VaultSemanticIds.receiveAddressPostQuantum),
                    ],
                  )
                : Stack(
                    children: [
                      AnimatedPositioned(
                        duration: VaultMotion.reduced(context)
                            ? Duration.zero
                            : VaultMotion.shortFade,
                        curve: Curves.easeOut,
                        top: _inset,
                        bottom: _inset,
                        left: postQuantum ? side + 4 : 0,
                        width: side,
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: colors.surface,
                            borderRadius: BorderRadius.circular(999),
                            boxShadow: VaultShadows.raised(colors),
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
                              VaultSemanticIds.receiveAddressPostQuantum,
                              sliding: true,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
          ),
        );
      },
    );
  }
}
