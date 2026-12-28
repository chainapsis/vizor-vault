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

/// One route policy for floating sheets and the edge-attached private sheet.
/// Private content cannot be dragged or remain painted during dismissal.
Future<T?> showVaultSheetRoute<T>(
  BuildContext context, {
  required WidgetBuilder builder,
  required bool enableDrag,
  Color? privateSurface,
}) {
  final sensitive = privateSurface != null;
  return showModalBottomSheet<T>(
    context: context,
    isScrollControlled: true,
    useSafeArea: !sensitive,
    enableDrag: !sensitive && enableDrag,
    showDragHandle: false,
    backgroundColor: privateSurface ?? Colors.transparent,
    shape: sensitive
        ? const RoundedSuperellipseBorder(
            borderRadius: BorderRadius.vertical(
              top: Radius.circular(VaultSheetTokens.radius),
            ),
          )
        : null,
    elevation: 0,
    barrierColor: VaultSheetTokens.scrim,
    sheetAnimationStyle: VaultMotion.reduced(context)
        ? AnimationStyle.noAnimation
        : AnimationStyle(
            duration: VaultSheetTokens.enter,
            reverseDuration: sensitive ? Duration.zero : VaultSheetTokens.exit,
          ),
    constraints: const BoxConstraints(maxWidth: VaultSizing.contentWidth),
    builder: sensitive
        ? (context) => VaultSheetExitRetirement(child: builder(context))
        : builder,
  );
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
                child: VaultSheetExitRetirement(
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
class VaultSheetExitRetirement extends StatefulWidget {
  const VaultSheetExitRetirement({super.key, required this.child});
  final Widget child;
  @override
  State<VaultSheetExitRetirement> createState() =>
      VaultSheetExitRetirementState();
}

class VaultSheetExitRetirementState extends State<VaultSheetExitRetirement> {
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
