import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../theme/app_theme.dart';

import '../../copy/screen_copy.dart';
import '../theme/design_tokens.dart';
import 'scroll_affordance.dart';
import '../accessibility/vault_identified_semantics.dart';
import '../accessibility/vault_semantic_ids.dart';
import 'vault_icon.dart';
import 'vault_focus_ring.dart';

/// Details retain their content and warnings without nesting another card.
class VaultSheetScope extends InheritedWidget {
  const VaultSheetScope({super.key, required super.child});

  static bool contains(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<VaultSheetScope>() != null;

  @override
  bool updateShouldNotify(VaultSheetScope oldWidget) => false;
}

/// The actual flat card bounds, used only for row press paint.
class VaultCardPressScope extends InheritedWidget {
  const VaultCardPressScope({
    super.key,
    required this.cardContext,
    required super.child,
  });
  final BuildContext cardContext;
  static VaultCardPressScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<VaultCardPressScope>();
  @override
  bool updateShouldNotify(VaultCardPressScope oldWidget) =>
      cardContext != oldWidget.cardContext;
}

/// Uses Material's highlight lifecycle without a ripple or a smaller tap target.
class VaultRowPress extends StatefulWidget {
  const VaultRowPress({
    super.key,
    required this.onTap,
    required this.child,
    this.excludeFromSemantics = false,
  });
  final VoidCallback? onTap;
  final Widget child;
  final bool excludeFromSemantics;
  @override
  State<VaultRowPress> createState() => _VaultRowPressState();
}

class _VaultRowPressState extends State<VaultRowPress> {
  InkHighlight? _highlight;
  void _showHighlight(bool pressed) {
    if (!mounted) return;
    if (!pressed) {
      _highlight?.deactivate();
      return;
    }
    final scope = VaultCardPressScope.maybeOf(context);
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
      fadeDuration: VaultMotion.reduced(context)
          ? Duration.zero
          : VaultMotion.feedback,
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
    final inCard = VaultCardPressScope.maybeOf(context) != null;
    final radius = inCard ? 12.0 : VaultRadii.surface;
    return VaultFocusRing(
      enabled: widget.onTap != null,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(radius),
      ),
      child: InkWell(
        onTap: widget.onTap,
        excludeFromSemantics: widget.excludeFromSemantics,
        borderRadius: BorderRadius.circular(radius),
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
      ),
    );
  }
}

class VaultFloatingSheet extends StatelessWidget {
  const VaultFloatingSheet({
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
          VaultSheetTokens.topClearance,
    );
  }

  static double bottomGapFor(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    if (keyboard > 0) return keyboard + VaultSheetTokens.margin;
    return VaultSheetTokens.margin +
        (Theme.of(context).platform == TargetPlatform.iOS
            ? 0
            : MediaQuery.viewPaddingOf(context).bottom);
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return ConstrainedBox(
      constraints: BoxConstraints(maxHeight: maxHeight),
      child: Padding(
        padding: EdgeInsets.only(
          left: VaultSheetTokens.margin,
          right: VaultSheetTokens.margin,
          bottom: bottomGapFor(context),
        ),
        child: Material(
          key: surfaceKey,
          color: theme.scaffoldBackgroundColor,
          shape: const RoundedSuperellipseBorder(
            borderRadius: BorderRadius.all(
              Radius.circular(VaultSheetTokens.radius),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: Builder(
            builder: (cardContext) => VaultCardPressScope(
              cardContext: cardContext,
              child: VaultSheetScope(
                child: _SheetExitRetirement(
                  child: Stack(
                    children: [
                      MediaQuery.removePadding(
                        context: context,
                        removeBottom: true,
                        child: child,
                      ),
                      Positioned(
                        top: VaultSheetTokens.gripTop,
                        left: 0,
                        right: 0,
                        child: ExcludeSemantics(
                          child: Center(
                            child: Container(
                              width: VaultSheetTokens.gripWidth,
                              height: VaultSheetTokens.gripHeight,
                              decoration: BoxDecoration(
                                color: theme.colorScheme.onSurfaceVariant
                                    .withValues(alpha: 0.4),
                                borderRadius: BorderRadius.circular(
                                  VaultSheetTokens.gripHeight / 2,
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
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
class VaultSheetContents extends StatefulWidget {
  const VaultSheetContents({
    super.key,
    required this.title,
    required this.child,
    required this.onClose,
    this.closeLabel = ScreenCopy.close,
    this.closeIdentifier = VaultSemanticIds.actionClose,
    this.closeKey,
    this.constrainBody = false,
    this.showTitle = true,
    this.titleReservation,
  }) : assert(title != ''),
       assert(showTitle || constrainBody);

  final String title;
  final Widget child;
  final VoidCallback? onClose;
  final String closeLabel;
  final String closeIdentifier;
  final Key? closeKey;

  /// Keep an existing caller-owned scroll view and footer below the header.
  final bool constrainBody;

  /// Hero-led sheets retain their route name without a visible title row.
  final bool showTitle;

  /// Reserve a related live heading's height so a status update does not move
  /// the sheet. The visible title and its semantics remain [title].
  final String? titleReservation;

  @override
  State<VaultSheetContents> createState() => _VaultSheetContentsState();
}

class _VaultSheetContentsState extends State<VaultSheetContents> {
  final _bodyKey = GlobalKey(debugLabel: 'vault-sheet-body');

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final contents = KeyedSubtree(key: _bodyKey, child: widget.child);
    final header = Padding(
      padding: const EdgeInsetsDirectional.only(
        start: VaultSheetTokens.side,
        top: VaultSheetTokens.top,
        end: VaultSheetTokens.side + VaultSheetTokens.titleClearance,
      ),
      child: Semantics(
        header: true,
        child: Text(
          widget.title,
          textAlign: TextAlign.start,
          style: VaultSheetTokens.title,
        ),
      ),
    );
    final body = DefaultTextStyle.merge(
      style: const TextStyle(fontSize: 16, height: 22 / 16),
      child: contents,
    );
    Widget scrolling({required bool includeHeader, Widget? measuredHeader}) =>
        ScrollAffordance(
          expand: false,
          topFadeHeight: 20,
          bottomFadeHeight: 28,
          fadeColor: theme.scaffoldBackgroundColor,
          builder: (scroll) => SingleChildScrollView(
            controller: scroll,
            padding: includeHeader
                ? const EdgeInsets.only(bottom: VaultSheetTokens.bottom)
                : const EdgeInsets.fromLTRB(
                    VaultSheetTokens.side,
                    VaultSheetTokens.titleGap,
                    VaultSheetTokens.side,
                    VaultSheetTokens.bottom,
                  ),
            child: includeHeader
                ? Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      measuredHeader ?? header,
                      Padding(
                        padding: const EdgeInsets.fromLTRB(
                          VaultSheetTokens.side,
                          VaultSheetTokens.titleGap,
                          VaultSheetTokens.side,
                          0,
                        ),
                        child: body,
                      ),
                    ],
                  )
                : body,
          ),
        );
    return Semantics(
      container: !widget.showTitle,
      namesRoute: !widget.showTitle,
      label: widget.showTitle ? null : widget.title,
      child: Theme(
        data: theme.copyWith(
          textTheme: theme.textTheme.copyWith(
            bodyMedium: theme.textTheme.bodyMedium?.copyWith(
              fontSize: 16,
              height: 22 / 16,
            ),
          ),
        ),
        child: LayoutBuilder(
          builder: (context, bounds) {
            final titlePainter =
                TextPainter(
                  text: TextSpan(
                    text: widget.title,
                    style: DefaultTextStyle.of(context).style
                        .merge(VaultSheetTokens.title),
                  ),
                  textDirection: Directionality.of(context),
                  textScaler: MediaQuery.textScalerOf(context),
                )..layout(
                  maxWidth: math.max(
                    0,
                    bounds.maxWidth -
                        VaultSheetTokens.side * 2 -
                        VaultSheetTokens.titleClearance,
                  ),
                );
            var titleHeight = titlePainter.height;
            if (widget.titleReservation case final reservation?) {
              titlePainter.text = TextSpan(
                text: reservation,
                style: DefaultTextStyle.of(context).style
                    .merge(VaultSheetTokens.title),
              );
              titlePainter.layout(
                maxWidth: math.max(
                  0,
                  bounds.maxWidth -
                      VaultSheetTokens.side * 2 -
                      VaultSheetTokens.titleClearance,
                ),
              );
              titleHeight = math.max(titleHeight, titlePainter.height);
            }
            final headerHeight = VaultSheetTokens.top + titleHeight;
            final measuredHeader = ConstrainedBox(
              constraints: BoxConstraints(minHeight: headerHeight),
              child: header,
            );
            titlePainter.dispose();
            // A keyboard can leave less room than the full-scaled title itself.
            // Share the scroll in that viewport so every word remains reachable.
            final scrollHeader =
                !widget.constrainBody &&
                bounds.maxHeight <
                    headerHeight +
                        VaultSheetTokens.titleGap +
                        VaultSheetTokens.closeSize;
            return Stack(
              children: [
                if (!widget.showTitle)
                  contents
                else if (scrollHeader)
                  scrolling(includeHeader: true, measuredHeader: measuredHeader)
                else
                  Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      measuredHeader,
                      Flexible(
                        child: widget.constrainBody
                            ? Padding(
                                padding: const EdgeInsets.only(
                                  top: VaultSheetTokens.titleGap,
                                ),
                                child: contents,
                              )
                            : scrolling(includeHeader: false),
                      ),
                    ],
                  ),
                PositionedDirectional(
                  top: VaultSheetTokens.closeTop,
                  end: VaultSheetTokens.closeEnd,
                  child: VaultIdentifiedSemantics(
                    identifier: widget.closeIdentifier,
                    child: IconButton(
                      key: widget.closeKey,
                      tooltip: widget.closeLabel,
                      onPressed: widget.onClose,
                      style: IconButton.styleFrom(
                        backgroundColor: Colors.transparent,
                        shape: const StadiumBorder(),
                        minimumSize: const Size.square(
                          VaultSheetTokens.closeSize,
                        ),
                        maximumSize: const Size.square(
                          VaultSheetTokens.closeSize,
                        ),
                        padding: EdgeInsets.zero,
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      icon: Container(
                        key: const ValueKey('vault-sheet-close-circle'),
                        width: VaultSheetTokens.closeVisualSize,
                        height: VaultSheetTokens.closeVisualSize,
                        decoration: BoxDecoration(
                          color: theme.colorScheme.surface,
                          shape: BoxShape.circle,
                        ),
                        alignment: Alignment.center,
                        child: const VaultIcon(
                          VaultGlyph.close,
                          size: VaultSheetTokens.closeGlyph,
                        ),
                      ),
                    ),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
