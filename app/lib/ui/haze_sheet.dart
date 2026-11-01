import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_theme.dart';

import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'scroll_affordance.dart';
import 'vault_identified_semantics.dart';
import 'vault_semantic_ids.dart';
import 'vault_icon.dart';

/// Details retain their content and warnings without nesting another card.
class HazeSheetScope extends InheritedWidget {
  const HazeSheetScope({super.key, required super.child});

  static bool contains(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HazeSheetScope>() != null;

  @override
  bool updateShouldNotify(HazeSheetScope oldWidget) => false;
}

/// The actual flat card bounds, used only for row press paint.
class HazeCardPressScope extends InheritedWidget {
  const HazeCardPressScope({
    super.key,
    required this.cardContext,
    required super.child,
  });
  final BuildContext cardContext;
  static HazeCardPressScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HazeCardPressScope>();
  @override
  bool updateShouldNotify(HazeCardPressScope oldWidget) =>
      cardContext != oldWidget.cardContext;
}

/// Uses Material's highlight lifecycle without a ripple or a smaller tap target.
class HazeRowPress extends StatefulWidget {
  const HazeRowPress({
    super.key,
    required this.onTap,
    required this.child,
    this.excludeFromSemantics = false,
  });
  final VoidCallback? onTap;
  final Widget child;
  final bool excludeFromSemantics;
  @override
  State<HazeRowPress> createState() => _HazeRowPressState();
}

class _HazeRowPressState extends State<HazeRowPress> {
  InkHighlight? _highlight;
  void _showHighlight(bool pressed) {
    if (!mounted) return;
    if (!pressed) {
      _highlight?.deactivate();
      return;
    }
    final scope = HazeCardPressScope.maybeOf(context);
    if (scope == null) return;
    final reference = context.findRenderObject()! as RenderBox;
    final card = scope.cardContext.findRenderObject()! as RenderBox;
    final viewport = Scrollable.maybeOf(context)?.context.findRenderObject();
    _highlight ??= InkHighlight(
      controller: Material.of(context),
      referenceBox: reference,
      color: Theme.of(context).brightness == Brightness.dark
          ? AppColors.darkHeading.withValues(alpha: .08)
          : AppColors.lightHeading.withValues(alpha: .06),
      textDirection: Directionality.of(context),
      shape: BoxShape.rectangle,
      borderRadius: BorderRadius.circular(12),
      fadeDuration: HazeMotion.reduced(context)
          ? Duration.zero
          : HazeMotion.feedback,
      rectCallback: () {
        if (!card.attached ||
            !reference.attached ||
            !card.hasSize ||
            !reference.hasSize) {
          return Rect.zero;
        }
        final bounds = MatrixUtils.transformRect(
          card.getTransformTo(reference),
          Offset.zero & card.size,
        );
        var top = math.max(3.0, bounds.top + 4);
        var bottom = math.min(reference.size.height - 3, bounds.bottom - 4);
        if (viewport is RenderBox && viewport.attached && viewport.hasSize) {
          final visible = MatrixUtils.transformRect(
            viewport.getTransformTo(reference),
            Offset.zero & viewport.size,
          );
          top = math.max(top, visible.top);
          bottom = math.min(bottom, visible.bottom);
        }
        if (bottom <= top) return Rect.zero;
        return Rect.fromLTRB(bounds.left + 4, top, bounds.right - 4, bottom);
      },
      onRemoved: () => _highlight = null,
    );
    _highlight!.activate();
  }

  @override
  void dispose() {
    _highlight?.dispose();
    _highlight = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final inCard = HazeCardPressScope.maybeOf(context) != null;
    return InkWell(
      onTap: widget.onTap,
      excludeFromSemantics: widget.excludeFromSemantics,
      borderRadius: BorderRadius.circular(inCard ? 12 : HazeRadii.surface),
      splashFactory: inCard ? NoSplash.splashFactory : null,
      overlayColor: inCard
          ? WidgetStateProperty.resolveWith(
              (states) => states.contains(WidgetState.pressed)
                  ? Colors.transparent
                  : null,
            )
          : null,
      onHighlightChanged: inCard ? _showHighlight : null,
      child: widget.child,
    );
  }
}

class HazeFloatingSheet extends StatelessWidget {
  const HazeFloatingSheet({
    super.key,
    required this.child,
    required this.maxHeight,
    this.surfaceKey,
  });

  final Widget child;
  final Key? surfaceKey;
  final double maxHeight;

  /// Read the route's viewport before a caller's SafeArea consumes its insets.
  static double maxHeightFor(BuildContext context) {
    final viewport = MediaQuery.of(Navigator.of(context).context);
    return math.max(
      0.0,
      viewport.size.height -
          viewport.viewPadding.top -
          HazeSheetTokens.topClearance,
    );
  }

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: BoxConstraints(maxHeight: maxHeight),
    child: Padding(
      padding: EdgeInsets.fromLTRB(
        HazeSheetTokens.margin,
        0,
        HazeSheetTokens.margin,
        HazeSheetTokens.margin + MediaQuery.viewInsetsOf(context).bottom,
      ),
      child: DecoratedBox(
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(HazeSheetTokens.radius),
          boxShadow: HazeSheetTokens.shadows,
        ),
        child: Material(
          key: surfaceKey,
          color: Theme.of(context).colorScheme.surface,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(HazeSheetTokens.radius),
          ),
          clipBehavior: Clip.antiAlias,
          child: Builder(
            builder: (cardContext) => HazeCardPressScope(
              cardContext: cardContext,
              child: DecoratedBox(
                position: DecorationPosition.foreground,
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(HazeSheetTokens.radius),
                  border: Border.all(color: AppColors.sheetOutline),
                ),
                child: HazeSheetScope(
                  child: _SheetExitRetirement(child: child),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

/// The card may exit for 160ms; its dismissed content must leave immediately.
/// Only dimensions are retained, never a widget snapshot or raster.
class _SheetExitRetirement extends StatefulWidget {
  const _SheetExitRetirement({required this.child});
  final Widget child;
  @override
  State<_SheetExitRetirement> createState() => _SheetExitRetirementState();
}

class _SheetExitRetirementState extends State<_SheetExitRetirement> {
  ModalRoute<dynamic>? _route;
  Size _size = Size.zero;
  bool _retired = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final route = ModalRoute.of(context);
    if (route != null && !identical(route, _route)) {
      _route = route;
      unawaited(
        route.popped.then((_) {
          if (!mounted || !identical(route, _route)) return;
          final box = context.findRenderObject();
          if (box is RenderBox && box.hasSize) _size = box.size;
          setState(() => _retired = true);
        }),
      );
    }
  }

  @override
  Widget build(BuildContext context) => _retired
      ? SizedBox(width: _size.width, height: _size.height)
      : widget.child;
}

/// The close action stays fixed while content scrolls above the keyboard.
class HazeSheetContents extends StatelessWidget {
  const HazeSheetContents({
    super.key,
    required this.title,
    required this.child,
    required this.onClose,
    this.closeLabel = ScreenCopy.close,
    this.closeIdentifier = VaultSemanticIds.actionClose,
    this.closeKey,
  });

  final String title;
  final Widget child;
  final VoidCallback? onClose;
  final String closeLabel;
  final String closeIdentifier;
  final Key? closeKey;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Theme(
      data: theme.copyWith(
        textTheme: theme.textTheme.copyWith(
          bodyMedium: theme.textTheme.bodyMedium?.copyWith(
            fontSize: 15,
            height: 22 / 15,
          ),
        ),
      ),
      child: Stack(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(
              HazeSheetTokens.side,
              HazeSheetTokens.top,
              HazeSheetTokens.side,
              HazeSheetTokens.bottom,
            ),
            child: ScrollAffordance(
              expand: false,
              topFadeHeight: 20,
              bottomFadeHeight: 28,
              fadeColor: theme.colorScheme.surface,
              builder: (scroll) => SingleChildScrollView(
                controller: scroll,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Padding(
                      padding: const EdgeInsets.only(
                        right: HazeSheetTokens.titleClearance,
                      ),
                      child: Text(title, style: HazeSheetTokens.title),
                    ),
                    const SizedBox(height: HazeSheetTokens.titleGap),
                    DefaultTextStyle.merge(
                      style: const TextStyle(fontSize: 15, height: 22 / 15),
                      child: child,
                    ),
                  ],
                ),
              ),
            ),
          ),
          Positioned(
            top: HazeSheetTokens.closeTop,
            right: HazeSheetTokens.side,
            child: VaultIdentifiedSemantics(
              identifier: closeIdentifier,
              child: IconButton(
                key: closeKey,
                tooltip: closeLabel,
                onPressed: onClose,
                style: IconButton.styleFrom(
                  backgroundColor: theme.colorScheme.surfaceContainerHighest,
                  shape: const StadiumBorder(),
                  minimumSize: const Size.square(HazeSheetTokens.closeSize),
                  maximumSize: const Size.square(HazeSheetTokens.closeSize),
                  padding: EdgeInsets.zero,
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                icon: const VaultIcon(
                  VaultGlyph.close,
                  size: HazeSheetTokens.closeGlyph,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
