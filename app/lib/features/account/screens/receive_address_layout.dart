part of 'receive_address_screen.dart';

/// Spend only space left after the actual owner/address layout on a larger QR.
class _ReceiveAddressLayout extends MultiChildRenderObjectWidget {
  _ReceiveAddressLayout({
    required this.availableHeight,
    required this.maxSide,
    required Widget qr,
    required Widget details,
  }) : super(children: [qr, details]);
  final double availableHeight, maxSide;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ReceiveAddressLayoutBox(availableHeight, maxSide);

  @override
  void updateRenderObject(BuildContext context, _ReceiveAddressLayoutBox box) {
    box.update(availableHeight, maxSide);
  }
}

class _ReceiveAddressParentData extends ContainerBoxParentData<RenderBox> {}

class _ReceiveAddressLayoutBox extends RenderBox
    with
        ContainerRenderObjectMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        >,
        RenderBoxContainerDefaultsMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        > {
  _ReceiveAddressLayoutBox(this._availableHeight, this._maxSide);
  double _availableHeight, _maxSide;

  void update(double height, double side) {
    if (height == _availableHeight && side == _maxSide) return;
    _availableHeight = height;
    _maxSide = side;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! ContainerBoxParentData<RenderBox>) {
      child.parentData = _ReceiveAddressParentData();
    }
  }

  @override
  void performLayout() {
    final qr = firstChild!, details = lastChild!;
    final width = constraints.maxWidth;
    details.layout(BoxConstraints.tightFor(width: width), parentUsesSize: true);
    final largest = math.min(_maxSide, width);
    final side = (_availableHeight - details.size.height)
        .clamp(math.min(_compactPlate, largest), largest)
        .toDouble();
    qr.layout(
      BoxConstraints.tightFor(width: side, height: side),
      parentUsesSize: true,
    );
    (qr.parentData! as ContainerBoxParentData<RenderBox>).offset = Offset(
      (width - side) / 2,
      0,
    );
    (details.parentData! as ContainerBoxParentData<RenderBox>).offset = Offset(
      0,
      side,
    );
    size = constraints.constrain(Size(width, side + details.size.height));
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}

class _RotateAddressButton extends StatelessWidget {
  const _RotateAddressButton({
    required this.turns,
    required this.onPressed,
    required this.busy,
  });
  final int turns;
  final bool busy;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => Center(
    child: Pressable(
      identifier: VaultSemanticIds.receiveAddressRotate,
      semanticLabel: ScreenCopy.rotateAddress,
      onPressed: onPressed,
      builder: (context, pressed) {
        final ink = pressed || (onPressed == null && !busy)
            ? context.colors.inkSecondary
            : context.colors.ink;
        return ConstrainedBox(
          constraints: const BoxConstraints(minHeight: 48),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                TweenAnimationBuilder<double>(
                  key: ValueKey(turns),
                  tween: Tween(
                    begin: turns == 0 ? 0 : (turns - 1) * .5,
                    end: turns * .5,
                  ),
                  duration: VaultMotion.reduced(context)
                      ? Duration.zero
                      : const Duration(milliseconds: 300),
                  curve: VaultMotion.easeOut,
                  builder: (_, value, child) => Transform.rotate(
                    angle: value * 2 * math.pi,
                    child: child,
                  ),
                  child: VaultIcon(VaultGlyph.retry, size: 22, color: ink),
                ),
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    ScreenCopy.rotateAddress,
                    style: context.type.body.copyWith(
                      color: ink,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}
