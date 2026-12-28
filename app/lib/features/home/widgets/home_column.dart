import 'dart:math' as math;

import 'package:flutter/rendering.dart';
import 'package:flutter/widgets.dart';

/// Gives spare height to the gap above the shortcuts before shrinking the lock.
/// Short viewports scroll once the artwork reaches its minimum height.
class HomeColumn extends MultiChildRenderObjectWidget {
  HomeColumn({
    super.key,
    required this.viewportHeight,
    required Widget header,
    required Widget lock,
    required Widget scan,
    required Widget shortcuts,
  }) : super(children: [header, lock, scan, shortcuts]);

  final double viewportHeight;

  @override
  RenderObject createRenderObject(BuildContext context) =>
      _RenderHomeColumn(viewportHeight);

  @override
  void updateRenderObject(
    BuildContext context,
    covariant RenderBox renderObject,
  ) {
    (renderObject as _RenderHomeColumn).viewportHeight = viewportHeight;
  }
}

class _HomeParentData extends ContainerBoxParentData<RenderBox> {}

class _RenderHomeColumn extends RenderBox
    with
        ContainerRenderObjectMixin<RenderBox, _HomeParentData>,
        RenderBoxContainerDefaultsMixin<RenderBox, _HomeParentData> {
  _RenderHomeColumn(this._viewportHeight);
  double _viewportHeight;
  set viewportHeight(double value) {
    if (value == _viewportHeight) return;
    _viewportHeight = value;
    markNeedsLayout();
  }

  @override
  void setupParentData(RenderBox child) {
    if (child.parentData is! _HomeParentData) {
      child.parentData = _HomeParentData();
    }
  }

  @override
  void performLayout() {
    final children = getChildrenAsList();
    final header = children[0],
        lock = children[1],
        scan = children[2],
        shortcuts = children[3];
    final width = constraints.maxWidth;
    final content = BoxConstraints.tightFor(width: width);
    for (final child in [header, scan, shortcuts]) {
      child.layout(content, parentUsesSize: true);
    }
    const scanGap = 36.0, shortcutGap = 24.0;
    final fixed =
        header.size.height +
        scanGap +
        scan.size.height +
        shortcutGap +
        shortcuts.size.height;
    final lockHeight = (_viewportHeight - fixed).clamp(160.0, 286.0);
    lock.layout(
      BoxConstraints.tightFor(width: math.min(width, 186), height: lockHeight),
      parentUsesSize: true,
    );
    size = constraints.constrain(
      Size(width, math.max(_viewportHeight, fixed + lockHeight)),
    );
    void place(RenderBox child, double y) {
      (child.parentData! as _HomeParentData).offset = Offset(
        (width - child.size.width) / 2,
        y,
      );
    }

    place(header, 0);
    place(lock, header.size.height);
    place(scan, header.size.height + lockHeight + scanGap);
    place(shortcuts, size.height - shortcuts.size.height);
  }

  @override
  void paint(PaintingContext context, Offset offset) =>
      defaultPaint(context, offset);

  @override
  bool hitTestChildren(BoxHitTestResult result, {required Offset position}) =>
      defaultHitTestChildren(result, position: position);
}
