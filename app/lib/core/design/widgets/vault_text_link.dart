import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';

/// Shared link typography, retaining each caller's geometry and color role.
class VaultTextLink extends StatelessWidget {
  const VaultTextLink({
    super.key,
    required this.onPressed,
    required this.child,
    this.style,
  });

  final VoidCallback? onPressed;
  final Widget child;
  final ButtonStyle? style;

  @override
  Widget build(BuildContext context) => TextButton(
    onPressed: onPressed,
    style: (style ?? const ButtonStyle()).copyWith(
      textStyle: WidgetStateProperty.resolveWith((states) {
        final role = context.type.textLink;
        return (style?.textStyle?.resolve(states) ?? role).copyWith(
          fontFamily: role.fontFamily,
          fontSize: role.fontSize,
          height: role.height,
          fontWeight: role.fontWeight,
          letterSpacing: role.letterSpacing,
        );
      }),
    ),
    child: child,
  );
}
