import 'package:flutter/widgets.dart';

/// Apply a measured body offset during layout, before the first affected paint.
class CredentialScrollController extends ScrollController {
  double? layoutOffset;

  @override
  ScrollPosition createScrollPosition(
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) => _CredentialScrollPosition(this, physics, context, oldPosition);
}

class _CredentialScrollPosition extends ScrollPositionWithSingleContext {
  _CredentialScrollPosition(
    this.owner,
    ScrollPhysics physics,
    ScrollContext context,
    ScrollPosition? oldPosition,
  ) : super(physics: physics, context: context, oldPosition: oldPosition);

  final CredentialScrollController owner;

  @override
  bool applyContentDimensions(double minScrollExtent, double maxScrollExtent) {
    final target = owner.layoutOffset?.clamp(minScrollExtent, maxScrollExtent);
    owner.layoutOffset = null;
    if (target != null && (target - pixels).abs() > .01) {
      correctPixels(target);
      return false;
    }
    return super.applyContentDimensions(minScrollExtent, maxScrollExtent);
  }
}
