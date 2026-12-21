import 'package:flutter/foundation.dart'
    show defaultTargetPlatform, TargetPlatform;
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';
import '../theme/design_tokens.dart';
import 'vault_sheet.dart' show VaultRowPress;
import 'vault_icon.dart';
import '../theme/tokens.dart';

/// An in-place disclosure; custom titles retain their existing presentation.
class VaultDisclosureRow extends StatefulWidget {
  const VaultDisclosureRow({
    super.key,
    this.label,
    this.title,
    this.collapsedTitle,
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
  final Widget? collapsedTitle;
  final List<Widget> children;
  final EdgeInsetsGeometry tilePadding;
  final EdgeInsetsGeometry childrenPadding;
  final CrossAxisAlignment? expandedCrossAxisAlignment;

  @override
  State<VaultDisclosureRow> createState() => _VaultDisclosureRowState();
}

class _VaultDisclosureRowState extends State<VaultDisclosureRow> {
  final _controller = ExpansibleController();
  Animation<double>? _expansion;
  bool get _expanded => _controller.isExpanded;

  void _toggle() => _expanded ? _controller.collapse() : _controller.expand();

  void _watch(Animation<double> expansion) {
    if (identical(_expansion, expansion)) return;
    _expansion?.removeStatusListener(_revealWhenExpanded);
    _expansion = expansion..addStatusListener(_revealWhenExpanded);
  }

  /// Content that opens below the fold is scrolled into view; content taller
  /// than the viewport keeps its header at the top edge instead.
  void _revealWhenExpanded(AnimationStatus status) {
    if (status != AnimationStatus.completed || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_expanded) return;
      final scrollable = Scrollable.maybeOf(context);
      final box = context.findRenderObject();
      if (scrollable == null || box is! RenderBox || !box.hasSize) return;
      final taller = box.size.height > scrollable.position.viewportDimension;
      Scrollable.ensureVisible(
        context,
        alignmentPolicy: taller
            ? ScrollPositionAlignmentPolicy.explicit
            : ScrollPositionAlignmentPolicy.keepVisibleAtEnd,
        duration: VaultMotion.reduced(context)
            ? Duration.zero
            : VaultMotion.feedback,
        curve: VaultMotion.enter,
      );
    });
    WidgetsBinding.instance.scheduleFrame();
  }

  @override
  void dispose() {
    _expansion?.removeStatusListener(_revealWhenExpanded);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final reduced = VaultMotion.reduced(context);
    final tile = Expansible(
      controller: _controller,
      maintainState: false,
      animationStyle: reduced
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: VaultMotion.disclosure,
              reverseDuration: VaultMotion.feedback,
              curve: VaultMotion.enter,
              reverseCurve: VaultMotion.exit,
            ),
      headerBuilder: (context, animation) {
        _watch(animation);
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
          child: VaultRowPress(
            onTap: _toggle,
            excludeFromSemantics: true,
            child: ListTileTheme.merge(
              textColor: headerColor,
              child: ListTile(
                contentPadding: widget.tilePadding,
                minTileHeight: widget.label == null
                    ? null
                    : VaultSizing.iconTarget,
                internalAddSemanticForOnTap: false,
                onTap: null,
                title:
                    (!_expanded ? widget.collapsedTitle : null) ??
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
                    key: const ValueKey('vault-disclosure-chevron'),
                    turns: _expanded ? .5 : 0,
                    duration: reduced
                        ? Duration.zero
                        : _expanded
                        ? VaultMotion.disclosure
                        : VaultMotion.feedback,
                    curve: _expanded ? VaultMotion.enter : VaultMotion.exit,
                    child: VaultIcon(
                      VaultGlyph.chevronDown,
                      size: 16,
                      color: VaultColors.light.inkTertiary,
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
                          color: context.colors.inkSecondary,
                          fontSize: 16,
                          height: 22 / 16,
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
