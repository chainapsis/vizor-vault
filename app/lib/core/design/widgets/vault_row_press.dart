part of 'vault_sheet.dart';

/// The actual flat card bounds, used only for row press paint.
class VaultCardPressScope extends InheritedWidget {
  const VaultCardPressScope({
    super.key,
    required this.cardContext,
    required super.child,
  });
  final BuildContext cardContext;
  static VaultCardPressScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<VaultCardPressScope>();
  @override
  bool updateShouldNotify(VaultCardPressScope oldWidget) =>
      cardContext != oldWidget.cardContext;
}

/// Uses Material's highlight lifecycle without a ripple or a smaller tap target.
class VaultRowPress extends StatefulWidget {
  const VaultRowPress({
    super.key,
    required this.onTap,
    required this.child,
    this.excludeFromSemantics = false,
  });
  final VoidCallback? onTap;
  final Widget child;
  final bool excludeFromSemantics;
  @override
  State<VaultRowPress> createState() => _VaultRowPressState();
}

class _VaultRowPressState extends State<VaultRowPress> {
  InkHighlight? _highlight;
  void _showHighlight(bool pressed) {
    if (!mounted) return;
    if (!pressed) {
      _highlight?.deactivate();
      return;
    }
    final scope = VaultCardPressScope.maybeOf(context);
    if (scope == null) return;
    final reference = context.findRenderObject()! as RenderBox;
    final card = scope.cardContext.findRenderObject()! as RenderBox;
    final viewport = Scrollable.maybeOf(context)?.context.findRenderObject();
    _highlight ??= InkHighlight(
      controller: Material.of(context),
      referenceBox: reference,
      color: Theme.of(context).brightness == Brightness.dark
          ? VaultColors.dark.ink.withValues(alpha: .08)
          : VaultColors.light.ink.withValues(alpha: .06),
      textDirection: Directionality.of(context),
      shape: BoxShape.rectangle,
      borderRadius: BorderRadius.circular(12),
      fadeDuration: VaultMotion.reduced(context)
          ? Duration.zero
          : VaultMotion.feedback,
      rectCallback: () {
        if (!card.attached ||
            !reference.attached ||
            !card.hasSize ||
            !reference.hasSize) {
          return Rect.zero;
        }
        final bounds = MatrixUtils.transformRect(
          card.getTransformTo(reference),
          Offset.zero & card.size,
        );
        var top = math.max(3.0, bounds.top + 4);
        var bottom = math.min(reference.size.height - 3, bounds.bottom - 4);
        if (viewport is RenderBox && viewport.attached && viewport.hasSize) {
          final visible = MatrixUtils.transformRect(
            viewport.getTransformTo(reference),
            Offset.zero & viewport.size,
          );
          top = math.max(top, visible.top);
          bottom = math.min(bottom, visible.bottom);
        }
        if (bottom <= top) return Rect.zero;
        return Rect.fromLTRB(bounds.left + 4, top, bounds.right - 4, bottom);
      },
      onRemoved: () => _highlight = null,
    );
    _highlight!.activate();
  }

  @override
  void dispose() {
    _highlight?.dispose();
    _highlight = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final inCard = VaultCardPressScope.maybeOf(context) != null;
    final radius = inCard ? 12.0 : VaultRadii.surface;
    return VaultFocusRing(
      enabled: widget.onTap != null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
      ),
      child: InkWell(
        onTap: widget.onTap,
        excludeFromSemantics: widget.excludeFromSemantics,
        borderRadius: BorderRadius.circular(radius),
        splashFactory: inCard ? NoSplash.splashFactory : null,
        overlayColor: inCard
            ? WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.pressed)
                    ? Colors.transparent
                    : null,
              )
            : null,
        onHighlightChanged: inCard ? _showHighlight : null,
        child: widget.child,
      ),
    );
  }
}
