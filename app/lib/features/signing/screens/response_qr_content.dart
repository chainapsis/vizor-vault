part of 'shared_request_screen.dart';

/// Allocate the QR after measuring the actual heading and optional footer.
class _ResponseQrContent extends MultiChildRenderObjectWidget {
  _ResponseQrContent({
    required this.availableHeight,
    required this.controlsHeight,
    required Widget heading,
    required Widget qr,
    required Widget details,
  }) : super(children: [heading, qr, details]);
  final double availableHeight, controlsHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _ResponseQrContentBox(availableHeight, controlsHeight);

  @override
  void updateRenderObject(BuildContext context, _ResponseQrContentBox box) =>
      box.update(availableHeight, controlsHeight);
}

class _ResponseQrParentData extends ContainerBoxParentData<RenderBox> {}

class _ResponseQrContentBox extends RenderBox
    with
        ContainerRenderObjectMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        >,
        RenderBoxContainerDefaultsMixin<
          RenderBox,
          ContainerBoxParentData<RenderBox>
        > {
  _ResponseQrContentBox(this._availableHeight, this._controlsHeight);
  double _availableHeight, _controlsHeight;

  void update(double height, double controls) {
    if (_availableHeight == height && _controlsHeight == controls) {
      return;
    }
    _availableHeight = height;
    _controlsHeight = controls;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! ContainerBoxParentData<RenderBox>) {
      child.parentData = _ResponseQrParentData();
    }
  }

  @override
  void performLayout() {
    final heading = firstChild!,
        qr = childAfter(firstChild!)!,
        details = lastChild!;
    final width = constraints.maxWidth;
    final columnWidth = BoxConstraints.tightFor(width: width);
    heading.layout(columnWidth, parentUsesSize: true);
    details.layout(columnWidth, parentUsesSize: true);
    final remaining = _availableHeight - heading.size.height;
    final largest = math.min(327.0, width);
    final minimum = math.min(VaultQrPlate.responseSide, largest);
    final side = remaining.clamp(minimum, largest).toDouble();
    qr.layout(
      BoxConstraints.tightFor(width: width, height: side + _controlsHeight),
      parentUsesSize: true,
    );
    (heading.parentData! as ContainerBoxParentData<RenderBox>).offset =
        Offset.zero;
    (qr.parentData! as ContainerBoxParentData<RenderBox>).offset = Offset(
      0,
      heading.size.height,
    );
    (details.parentData! as ContainerBoxParentData<RenderBox>).offset = Offset(
      0,
      heading.size.height + qr.size.height,
    );
    size = constraints.constrain(
      Size(width, heading.size.height + qr.size.height + details.size.height),
    );
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);
  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
