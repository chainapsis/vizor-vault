import 'package:material_ui/material_ui.dart';

import '../theme/design_tokens.dart';

/// Shared circular face and hit area; the caller retains activation and ink.
class VaultCircularButton extends StatelessWidget {
  const VaultCircularButton({
    super.key,
    required this.child,
    this.decoration,
    this.targetSize = VaultSizing.iconTarget,
    this.animated = false,
    this.visualKey,
  }) : assert(targetSize >= VaultSizing.circularButton);

  /// Keep the action on the Material node so focus, tooltips and touch
  /// semantics cover the whole target, including the inset around the face.
  static Widget action({
    Key? key,
    required VoidCallback? onPressed,
    required Widget child,
    Color? foreground,
    Decoration? decoration,
    double targetSize = VaultSizing.iconTarget,
    Key? visualKey,
  }) => IconButton(
    key: key,
    onPressed: onPressed,
    style: IconButton.styleFrom(
      foregroundColor: foreground,
      backgroundColor: Colors.transparent,
      shape: const StadiumBorder(),
      minimumSize: Size.square(targetSize),
      maximumSize: Size.square(targetSize),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    ),
    icon: VaultCircularButton(
      targetSize: targetSize,
      visualKey: visualKey,
      decoration: decoration,
      child: child,
    ),
  );

  final Widget child;
  final Decoration? decoration;
  final double targetSize;
  final bool animated;
  final Key? visualKey;

  @override
  Widget build(BuildContext context) {
    final face = animated
        ? AnimatedContainer(
            key: visualKey,
            duration: VaultMotion.press,
            curve: VaultMotion.easeOut,
            width: VaultSizing.circularButton,
            height: VaultSizing.circularButton,
            alignment: Alignment.center,
            decoration: decoration,
            child: child,
          )
        : Container(
            key: visualKey,
            width: VaultSizing.circularButton,
            height: VaultSizing.circularButton,
            alignment: Alignment.center,
            decoration: decoration,
            child: child,
          );
    return SizedBox.square(
      dimension: targetSize,
      child: Center(child: face),
    );
  }
}
