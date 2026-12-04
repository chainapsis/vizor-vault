import 'package:flutter/widgets.dart';

/// The lock slot's current paint position in its Home viewport.
Rect? renderedLockSlot({
  required GlobalKey slotKey,
  required GlobalKey viewportKey,
}) {
  final box = _attachedBox(slotKey);
  final viewport = _attachedBox(viewportKey);
  if (box == null || viewport == null) return null;
  return box.localToGlobal(Offset.zero, ancestor: viewport) & box.size;
}

RenderBox? _attachedBox(GlobalKey key) {
  // Both Home keys belong directly to SizedBox render-object widgets. During
  // replacement their elements can still be mounted after the render subtree
  // has detached. Read the owned object without findRenderObject's active-tree
  // traversal, then reject it before consulting layout or paint geometry.
  final element = key.currentContext;
  if (element is! RenderObjectElement || !element.mounted) return null;
  final object = element.renderObject;
  return object is RenderBox && object.attached && object.hasSize
      ? object
      : null;
}
