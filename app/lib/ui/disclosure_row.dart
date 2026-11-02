import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'design_tokens.dart';
import 'haze_sheet.dart' show HazeRowPress;
import 'vault_icon.dart';

/// An in-place disclosure; custom titles retain their existing presentation.
class HazeDisclosureRow extends StatefulWidget {
  const HazeDisclosureRow({
    super.key,
    this.label,
    this.title,
    required this.children,
    this.tilePadding = EdgeInsets.zero,
    this.childrenPadding = const EdgeInsetsDirectional.only(
      end: 28,
      bottom: 14,
    ),
    this.expandedCrossAxisAlignment,
  }) : assert((label == null) != (title == null));

  final String? label;
  final Widget? title;
  final List<Widget> children;
  final EdgeInsetsGeometry tilePadding;
  final EdgeInsetsGeometry childrenPadding;
  final CrossAxisAlignment? expandedCrossAxisAlignment;

  @override
  State<HazeDisclosureRow> createState() => _HazeDisclosureRowState();
}

class _HazeDisclosureRowState extends State<HazeDisclosureRow> {
  final _controller = ExpansibleController();
  bool get _expanded => _controller.isExpanded;

  void _toggle() => _expanded ? _controller.collapse() : _controller.expand();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = HazeMotion.reduced(context);
    final tile = Expansible(
      controller: _controller,
      maintainState: false,
      animationStyle: reduced
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: HazeMotion.disclosure,
              reverseDuration: HazeMotion.feedback,
              curve: HazeMotion.enter,
              reverseCurve: HazeMotion.exit,
            ),
      headerBuilder: (context, animation) {
        final localizations = MaterialLocalizations.of(context);
        final hint = switch (defaultTargetPlatform) {
          TargetPlatform.iOS || TargetPlatform.macOS =>
            _expanded
                ? '${localizations.collapsedHint}\n ${localizations.expansionTileExpandedHint}'
                : '${localizations.expandedHint}\n ${localizations.expansionTileCollapsedHint}',
          _ =>
            _expanded
                ? localizations.collapsedHint
                : localizations.expandedHint,
        };
        final theme = Theme.of(context);
        final expansionTheme = ExpansionTileTheme.of(context);
        final headerColor = Color.lerp(
          expansionTheme.collapsedTextColor ?? theme.colorScheme.onSurface,
          expansionTheme.textColor ?? theme.colorScheme.primary,
          Curves.easeIn.transform(animation.value),
        );
        return Semantics(
          button: true,
          expanded: _expanded,
          hint: hint,
          onTapHint: _expanded
              ? localizations.expansionTileExpandedTapHint
              : localizations.expansionTileCollapsedTapHint,
          onTap: _toggle,
          child: HazeRowPress(
            onTap: _toggle,
            excludeFromSemantics: true,
            child: ListTileTheme.merge(
              textColor: headerColor,
              child: ListTile(
                contentPadding: widget.tilePadding,
                minTileHeight: widget.label == null
                    ? null
                    : HazeSizing.iconTarget,
                internalAddSemanticForOnTap: false,
                onTap: null,
                title:
                    widget.title ??
                    Text(
                      widget.label!,
                      style: theme.textTheme.bodyLarge?.copyWith(
                        color: theme.colorScheme.onSurface,
                        fontSize: 16,
                        height: 22 / 16,
                        fontWeight: _expanded
                            ? FontWeight.w500
                            : FontWeight.w400,
                      ),
                    ),
                trailing: ExcludeSemantics(
                  child: AnimatedRotation(
                    key: const ValueKey('haze-disclosure-chevron'),
                    turns: _expanded ? .5 : 0,
                    duration: reduced
                        ? Duration.zero
                        : _expanded
                        ? HazeMotion.disclosure
                        : HazeMotion.feedback,
                    curve: _expanded ? HazeMotion.enter : HazeMotion.exit,
                    child: const VaultIcon(
                      VaultGlyph.chevronDown,
                      size: 16,
                      color: AppColors.lightControlOutline,
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
      bodyBuilder: (context, animation) => Align(
        alignment:
            ExpansionTileTheme.of(context).expandedAlignment ??
            Alignment.center,
        child: Padding(
          padding: widget.childrenPadding,
          child: Column(
            crossAxisAlignment:
                widget.expandedCrossAxisAlignment ?? CrossAxisAlignment.center,
            children: widget.label == null
                ? widget.children
                : [
                    for (final child in widget.children)
                      DefaultTextStyle.merge(
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: context.secondaryText,
                          fontSize: 15,
                          height: 22 / 15,
                          fontWeight: FontWeight.w400,
                        ),
                        child: child,
                      ),
                  ],
          ),
        ),
      ),
    );
    return widget.label == null
        ? tile
        : ListTileTheme.merge(minVerticalPadding: 12, child: tile);
  }
}
