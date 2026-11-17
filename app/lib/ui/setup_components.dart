import 'package:material_ui/material_ui.dart';

import 'action_dock.dart';
import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'scroll_affordance.dart';
import 'task_components.dart';
import 'vault_components.dart';
import 'vault_identified_semantics.dart';
import 'vault_icon.dart';
import 'vault_semantic_ids.dart';

/// The migrated task shell keeps its action outside the scrolling content.
class SetupPage extends StatelessWidget {
  const SetupPage({
    super.key,
    required this.title,
    required this.child,
    this.onBack,
    this.action,
    this.trailing,
  });
  final String title;
  final Widget child;
  final VoidCallback? onBack;
  final Widget? action;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: vaultAppBar(
      context,
      title: Text(title),
      trailing: trailing,
      leading: onBack == null
          ? null
          : VaultIdentifiedSemantics(
              identifier: VaultSemanticIds.actionBack,
              child: IconButton(
                tooltip: ScreenCopy.back,
                onPressed: onBack,
                icon: const VaultIcon.headerBack(),
              ),
            ),
    ),
    body: SafeArea(
      child: VaultPage(
        verticalInset: 0,
        child: ScrollAffordance(
          builder: (scroll) => SingleChildScrollView(
            controller: scroll,
            padding: const EdgeInsets.only(top: 24, bottom: 24),
            child: child,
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

class SetupAdviceRow extends StatelessWidget {
  const SetupAdviceRow({
    super.key,
    required this.title,
    required this.description,
    required this.checked,
    this.onTap,
  });
  final String title, description;
  final bool? checked;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) {
    final child = Padding(
      padding: const EdgeInsets.symmetric(vertical: 0),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ExcludeSemantics(
            child: Container(
              width: 32,
              height: 32,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: checked == true
                    ? context.positiveText
                    : context.raisedSurface,
              ),
              child: checked == true
                  ? VaultIcon(
                      VaultGlyph.check,
                      size: 18,
                      color: Theme.of(context).scaffoldBackgroundColor,
                    )
                  : null,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Text(title, style: setupHeadingStyle(context)),
                ),
                Text(
                  description,
                  style: setupBodyStyle(context, secondary: true),
                ),
              ],
            ),
          ),
        ],
      ),
    );
    return Semantics(
      checked: checked,
      button: onTap == null ? null : true,
      child: onTap == null
          ? child
          : Material(
              color: Colors.transparent,
              child: InkWell(
                onTap: onTap,
                borderRadius: BorderRadius.circular(16),
                child: child,
              ),
            ),
    );
  }
}
