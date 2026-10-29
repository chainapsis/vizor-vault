import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'scroll_affordance.dart';
import 'vault_identified_semantics.dart';
import 'vault_semantic_ids.dart';

/// Details retain their content and warnings without nesting another card.
class HazeSheetScope extends InheritedWidget {
  const HazeSheetScope({super.key, required super.child});

  static bool contains(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HazeSheetScope>() != null;

  @override
  bool updateShouldNotify(HazeSheetScope oldWidget) => false;
}

class HazeFloatingSheet extends StatelessWidget {
  const HazeFloatingSheet({super.key, required this.child, this.surfaceKey});

  final Widget child;
  final Key? surfaceKey;

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      HazeSheetTokens.margin,
      0,
      HazeSheetTokens.margin,
      HazeSheetTokens.margin +
          math.max(
            MediaQuery.viewPaddingOf(context).bottom,
            MediaQuery.viewInsetsOf(context).bottom,
          ),
    ),
    child: ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight:
            MediaQuery.sizeOf(context).height * HazeSheetTokens.heightFraction,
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
          child: DecoratedBox(
            position: DecorationPosition.foreground,
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(HazeSheetTokens.radius),
              border: Border.all(color: const Color(0x26FFFFFF)),
            ),
            child: HazeSheetScope(child: _SheetExitRetirement(child: child)),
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

/// Fixed header and close action; only the body scrolls above the keyboard.
class HazeSheetContents extends StatelessWidget {
  const HazeSheetContents({
    super.key,
    required this.title,
    required this.child,
    required this.onClose,
    this.closeLabel = ScreenCopy.close,
    this.closeIdentifier = VaultSemanticIds.actionClose,
    this.closeKey,
    this.showScrollAffordance = false,
  });

  final String title;
  final Widget child;
  final VoidCallback? onClose;
  final String closeLabel;
  final String closeIdentifier;
  final Key? closeKey;
  final bool showScrollAffordance;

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
                Flexible(
                  child: DefaultTextStyle.merge(
                    style: const TextStyle(fontSize: 15, height: 22 / 15),
                    child: showScrollAffordance
                        ? ScrollAffordance(
                            expand: false,
                            builder: (scroll) => SingleChildScrollView(
                              controller: scroll,
                              child: child,
                            ),
                          )
                        : SingleChildScrollView(child: child),
                  ),
                ),
              ],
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
                icon: const Icon(
                  Icons.close_rounded,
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
