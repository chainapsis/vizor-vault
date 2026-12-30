import 'dart:async';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../../copy/screen_copy.dart';
import '../theme/design_tokens.dart';
import 'scroll_affordance.dart';
import '../accessibility/vault_identified_semantics.dart';
import '../accessibility/vault_semantic_ids.dart';
import 'vault_icon.dart';
import 'vault_circular_button.dart';
import 'vault_focus_ring.dart';
import '../theme/tokens.dart';

part 'vault_row_press.dart';
part 'vault_sheet_contents.dart';

/// A panel above the navigator must stay hidden until the overlay leaves,
/// even though the screen below becomes current as soon as the route pops.
class VaultSheetActivity extends InheritedWidget {
  const VaultSheetActivity({
    super.key,
    required this.visible,
    required this.track,
    required super.child,
  });

  final bool visible;
  final ValueChanged<Future<void>> track;

  static bool visibleOf(BuildContext context) =>
      context
          .dependOnInheritedWidgetOfExactType<VaultSheetActivity>()
          ?.visible ??
      false;

  @override
  bool updateShouldNotify(VaultSheetActivity oldWidget) =>
      visible != oldWidget.visible;
}

/// One route policy for floating sheets and the edge-attached private sheet.
Future<T?> showVaultSheetRoute<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  required bool enableDrag,
  Color? privateSurface,
  bool retireOnExit = false,
}) {
  final sensitive = privateSurface != null || retireOnExit;
  final navigator = Navigator.of(context);
  final labels = MaterialLocalizations.of(context);
  final route = ModalBottomSheetRoute<T>(
    capturedThemes: InheritedTheme.capture(
      from: context,
      to: navigator.context,
    ),
    barrierLabel: labels.scrimLabel,
    barrierOnTapHint: labels.scrimOnTapHint(labels.bottomSheetLabel),
    isScrollControlled: true,
    useSafeArea: privateSurface == null,
    enableDrag: !sensitive && enableDrag,
    showDragHandle: false,
    backgroundColor: privateSurface ?? Colors.transparent,
    shape: privateSurface != null
        ? const RoundedSuperellipseBorder(
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(VaultSheetTokens.radius),
            ),
          )
        : null,
    elevation: 0,
    modalBarrierColor: VaultSheetTokens.scrim,
    sheetAnimationStyle: VaultMotion.reduced(context)
        ? AnimationStyle.noAnimation
        : AnimationStyle(
            duration: VaultSheetTokens.enter,
            reverseCurve: Curves.easeInOut,
            reverseDuration: sensitive ? Duration.zero : VaultSheetTokens.exit,
          ),
    constraints: const BoxConstraints(maxWidth: VaultSizing.contentWidth),
    builder: sensitive
        ? (context) => VaultSheetExitRetirement<T>(
            animateBeforePop: privateSurface != null,
            child: builder(context),
          )
        : builder,
  );
  final activity = context.getInheritedWidgetOfExactType<VaultSheetActivity>();
  final result = navigator.push(route);
  activity?.track(route.completed);
  // Setup cancellation must retire its draft immediately on confirmation.
  return result;
}

/// Details retain their content and warnings without nesting another card.
class VaultSheetScope extends InheritedWidget {
  const VaultSheetScope({super.key, required super.child});

  static bool contains(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<VaultSheetScope>() != null;

  @override
  bool updateShouldNotify(VaultSheetScope oldWidget) => false;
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
    final viewport = Navigator.of(context).context;
    return math.max(
      0.0,
      MediaQuery.sizeOf(viewport).height -
          MediaQuery.viewPaddingOf(viewport).top -
          VaultSheetTokens.topClearance,
    );
  }

  static double bottomGapFor(BuildContext context) {
    final keyboard = MediaQuery.viewInsetsOf(context).bottom;
    if (keyboard > 0) return keyboard + VaultSheetTokens.margin;
    final bottom = MediaQuery.viewPaddingOf(context).bottom;
    return Theme.of(context).platform == TargetPlatform.iOS
        ? math.max(VaultSheetTokens.margin, bottom)
        : VaultSheetTokens.margin + bottom;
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
    );
  }
}

/// Remove private content on pop even if the route remains mounted.
/// Only dimensions are retained, never a widget snapshot or raster.
class VaultSheetExitRetirement<T> extends StatefulWidget {
  const VaultSheetExitRetirement({
    super.key,
    required this.animateBeforePop,
    required this.child,
  });
  final bool animateBeforePop;
  final Widget child;
  @override
  State<VaultSheetExitRetirement<T>> createState() =>
      VaultSheetExitRetirementState<T>();
}

class VaultSheetExitRetirementState<T>
    extends State<VaultSheetExitRetirement<T>> {
  ModalRoute<dynamic>? _route;
  Size _size = Size.zero;
  bool _retired = false;
  bool _closing = false;

  // Travel while this route still owns the private content. Forced pop and
  // owner revocation must bypass the animation and retire it immediately.
  Future<void> _close(T? result) async {
    if (_closing || _route?.isCurrent != true) return;
    setState(() => _closing = true);
    final controller = context
        .findAncestorWidgetOfExactType<BottomSheet>()!
        .animationController!;
    if (!VaultMotion.reduced(context)) {
      await controller.animateBack(
        0,
        duration: VaultSheetTokens.exit * controller.value,
        curve: Curves.easeInOut,
      );
    }
    if (!mounted || _route?.isActive != true) return;
    if (_route!.isCurrent) {
      Navigator.of(context).pop(result);
    } else {
      Navigator.of(context).removeRoute(_route!);
    }
  }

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
      : !widget.animateBeforePop
      ? widget.child
      : PopScope<T>(
          canPop: false,
          onPopInvokedWithResult: (didPop, result) {
            if (!didPop) unawaited(_close(result));
          },
          child: NotificationListener<DraggableScrollableNotification>(
            onNotification: (notification) {
              if (notification.shouldCloseOnMinExtent &&
                  notification.extent == notification.minExtent) {
                unawaited(_close(null));
                return true;
              }
              return false;
            },
            child: IgnorePointer(ignoring: _closing, child: widget.child),
          ),
        );
}
