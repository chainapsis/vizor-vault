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
