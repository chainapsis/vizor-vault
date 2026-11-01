import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'design_tokens.dart';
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
  bool _expanded = false;

  @override
  Widget build(BuildContext context) {
    final reduced = HazeMotion.reduced(context);
    final tile = ExpansionTile(
      tilePadding: widget.tilePadding,
      childrenPadding: widget.childrenPadding,
      expandedCrossAxisAlignment: widget.expandedCrossAxisAlignment,
      minTileHeight: widget.label == null ? null : HazeSizing.iconTarget,
      shape: const Border(),
      collapsedShape: const Border(),
      expansionAnimationStyle: reduced
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: HazeMotion.disclosure,
              reverseDuration: HazeMotion.feedback,
              curve: HazeMotion.enter,
              reverseCurve: HazeMotion.exit,
            ),
      onExpansionChanged: (expanded) => setState(() => _expanded = expanded),
      title:
          widget.title ??
          Text(
            widget.label!,
            style: Theme.of(context).textTheme.bodyLarge?.copyWith(
              color: Theme.of(context).colorScheme.onSurface,
              fontSize: 16,
              height: 22 / 16,
              fontWeight: _expanded ? FontWeight.w500 : FontWeight.w400,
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
    );
    return widget.label == null
        ? tile
        : ListTileTheme.merge(minVerticalPadding: 12, child: tile);
  }
}
