import 'package:material_ui/material_ui.dart';

import '../../../core/design/widgets/action_dock.dart';
import '../../../core/design/theme/app_theme.dart';
import '../../../core/copy/screen_copy.dart';
import '../../../core/design/theme/design_tokens.dart';
import '../../../core/design/widgets/step_progress.dart';
import '../../../core/design/widgets/scroll_affordance.dart';
import '../../../core/design/widgets/task_components.dart';
import '../../../core/design/widgets/vault_components.dart';
import '../../../core/design/widgets/vault_focus_ring.dart';
import '../../../core/design/accessibility/vault_identified_semantics.dart';
import '../../../core/design/widgets/vault_icon.dart';
import '../../../core/design/accessibility/vault_semantic_ids.dart';

// The first segment continues through the native Lock and Back up screens,
// then Name and Connect.
StepPosition setupPreparationProgress(double fraction) =>
    StepPosition(index: 0, count: 5, fraction: fraction, label: 'Prepare');

/// The migrated task shell keeps its action outside the scrolling content.
class SetupPage extends StatelessWidget {
  const SetupPage({
    super.key,
    this.title,
    required this.child,
    this.onBack,
    this.action,
    this.trailing,
    this.contentAlignment,
  });
  final String? title;
  final Widget child;
  final VoidCallback? onBack;
  final Widget? action;
  final Widget? trailing;
  final Alignment? contentAlignment;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: title == null
        ? null
        : vaultAppBar(
            context,
            title: Text(title!),
            trailing: trailing,
            leading: onBack == null
                ? null
                : VaultIdentifiedSemantics(
                    identifier: VaultSemanticIds.actionBack,
                    child: VaultFocusRing(
                      enabled: onBack != null,
                      child: IconButton(
                        tooltip: ScreenCopy.back,
                        onPressed: onBack,
                        icon: const VaultIcon.headerBack(),
                      ),
                    ),
                  ),
          ),
    body: SafeArea(
      child: VaultPage(
        verticalInset: 0,
        child: LayoutBuilder(
          builder: (context, bounds) => ScrollAffordance(
            builder: (scroll) => SingleChildScrollView(
              controller: scroll,
              padding: const EdgeInsets.only(top: 24, bottom: 24),
              child: contentAlignment != null
                  ? ConstrainedBox(
                      constraints: BoxConstraints(
                        minHeight: (bounds.maxHeight - 48).clamp(
                          0.0,
                          double.infinity,
                        ),
                      ),
                      child: Align(alignment: contentAlignment!, child: child),
                    )
                  : child,
            ),
          ),
        ),
      ),
    ),
    bottomNavigationBar: action == null
        ? null
        : VaultActionDock(child: action!),
  );
}

/// The draft changes only the minimum height; the shared action owns semantics.
class SetupButton extends StatefulWidget {
  const SetupButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.identifier,
    this.icon,
    this.iconAlignment = IconAlignment.start,
  });
  final String label;
  final VoidCallback? onPressed;
  final String? identifier;
  final VaultGlyph? icon;
  final IconAlignment iconAlignment;
  @override
  State<SetupButton> createState() => _SetupButtonState();
}

class _SetupButtonState extends State<SetupButton> {
  bool _focused = false;
  @override
  Widget build(BuildContext context) => Focus(
    canRequestFocus: false,
    skipTraversal: true,
    includeSemantics: false,
    onFocusChange: (focused) => setState(() => _focused = focused),
    child: Semantics(
      key: widget.identifier == null ? null : ValueKey(widget.identifier!),
      identifier: widget.identifier,
      container: true,
      button: true,
      label: widget.label,
      enabled: widget.onPressed != null,
      focusable: widget.onPressed != null,
      focused: _focused,
      onTap: widget.onPressed,
      excludeSemantics: true,
      child: FilledButtonTheme(
        data: FilledButtonThemeData(
          style: Theme.of(context).filledButtonTheme.style?.copyWith(
            minimumSize: const WidgetStatePropertyAll(
              Size.fromHeight(VaultSizing.action),
            ),
          ),
        ),
        child: VaultButton(
          label: widget.label,
          onPressed: widget.onPressed,
          icon: widget.icon,
          iconAlignment: widget.iconAlignment,
        ),
      ),
    ),
  );
}

TextStyle setupBodyStyle(
  BuildContext context, {
  bool secondary = false,
  FontWeight weight = FontWeight.w400,
}) => TextStyle(
  fontFamily: VaultType.uiFamily,
  fontSize: 16,
  height: 25 / 16,
  letterSpacing: -.21,
  fontWeight: weight,
  color: secondary
      ? context.secondaryText
      : Theme.of(context).colorScheme.onSurface,
);

TextStyle setupHeadingStyle(BuildContext context) =>
    VaultType.topBar.copyWith(color: Theme.of(context).colorScheme.onSurface);
