import 'package:material_ui/material_ui.dart';

import '../theme/design_tokens.dart';
import '../motion/vault_motion.dart';
import 'keyboard_dismiss_dock.dart';

/// Prioritizes warnings when the viewport has little room for scaled text.
bool usesCompactConsentLayout(BuildContext context) {
  final height =
      MediaQuery.sizeOf(context).height -
      MediaQuery.paddingOf(context).vertical;
  final textScale = MediaQuery.textScalerOf(context).scale(16) / 16;
  return height / textScale < 380;
}

/// Keeps a task's primary action within the bottom safe area.
///
/// The owning Scaffold reserves space for this surface; it never covers the
/// scrollable task content or changes the action's admission conditions.
class VaultActionDock extends StatelessWidget {
  const VaultActionDock({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext context) => Material(
    color: Theme.of(context).scaffoldBackgroundColor,
    child: DecoratedBox(
      decoration: BoxDecoration(),
      child: SafeArea(
        top: false,
        child: Center(
          heightFactor: 1,
          child: ConstrainedBox(
            constraints: const BoxConstraints(
              maxWidth: VaultSizing.contentWidth,
            ),
            child: LayoutBuilder(
              builder: (context, bounds) => Padding(
                padding: EdgeInsets.fromLTRB(
                  0,
                  usesCompactConsentLayout(context)
                      ? VaultSpacing.xs
                      : VaultSpacing.sm,
                  0,
                  usesCompactConsentLayout(context)
                      ? VaultSpacing.sm
                      : VaultSpacing.md,
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: VaultEntryRegion(
                    index: 2,
                    child: VaultKeyboardDismissDock(
                      horizontalPadding: VaultSpacing.md,
                      child: child,
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
