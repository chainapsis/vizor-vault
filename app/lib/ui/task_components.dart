import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show OverflowBoxFit;

import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'haze_sheet.dart';
import 'scroll_affordance.dart';
import 'vault_identified_semantics.dart';
import 'vault_semantic_ids.dart';
import 'vault_icon.dart';

enum HazeButtonKind { primary, secondary, destructive }

/// A single action system across Welcome and operational screens.
class HazeButton extends StatelessWidget {
  const HazeButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.kind = HazeButtonKind.primary,
    this.icon,
    this.semanticsIdentifier,
    this.loading = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final HazeButtonKind kind;
  final VaultGlyph? icon;
  final String? semanticsIdentifier;
  final bool loading;

  Widget _content() => Row(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      if (icon case final icon?) ...[
        VaultIcon(icon, size: 18),
        const SizedBox(width: HazeSpacing.xs),
      ],
      Flexible(child: Text(label, textAlign: TextAlign.center)),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final content = loading
        ? Builder(
            builder: (buttonContext) => Stack(
              alignment: Alignment.center,
              children: [
                Opacity(
                  opacity: 0,
                  alwaysIncludeSemantics: true,
                  child: _content(),
                ),
                ExcludeSemantics(
                  child: SizedBox.square(
                    dimension: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: DefaultTextStyle.of(buttonContext).style.color,
                    ),
                  ),
                ),
              ],
            ),
          )
        : _content();
    final action = loading ? null : onPressed;
    final button = switch (kind) {
      HazeButtonKind.secondary => TextButton(
        style: TextButton.styleFrom(
          minimumSize: const Size.fromHeight(HazeSizing.action),
        ),
        onPressed: action,
        child: content,
      ),
      HazeButtonKind.primary => FilledButton(onPressed: action, child: content),
      HazeButtonKind.destructive => FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: Theme.of(context).colorScheme.error,
          foregroundColor: Theme.of(context).colorScheme.onError,
        ),
        onPressed: action,
        child: content,
      ),
    };
    return VaultIdentifiedSemantics(
      identifier: semanticsIdentifier,
      child: button,
    );
  }
}

/// One status hierarchy for recoverable failures and blocked actions.
class HazeStatusPanel extends StatelessWidget {
  const HazeStatusPanel({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    required this.primary,
    this.secondary,
    this.supportDetails,
    this.centerContent = false,
    this.supplement,
  });

  final VaultGlyph icon;
  final String title;
  final String? message;
  final Widget primary;
  final Widget? secondary;
  final Widget? supportDetails;
  final bool centerContent;
  final Widget? supplement;

  @override
  Widget build(BuildContext context) {
    final content = <Widget>[
      Align(
        alignment: Alignment.center,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 310),
          child: HazeStatusBlock(
            icon: icon,
            title: title,
            body: message,
            liveRegion: true,
          ),
        ),
      ),
      const SizedBox(height: HazeSpacing.lg),
      if (supplement != null) ...[
        supplement!,
        const SizedBox(height: HazeSpacing.lg),
      ],
      primary,
      if (secondary case final secondary?) ...[
        const SizedBox(height: HazeSpacing.xs),
        secondary,
      ],
      if (supportDetails case final details?)
        HazeDetailsRow(
          label: ScreenCopy.detailsForSupport,
          semanticsIdentifier: VaultSemanticIds.reviewSupportDetails,
          child: details,
        ),
    ];
    if (centerContent) {
      return HazeShortStatusLayout(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: HazeSpacing.md),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: content,
          ),
        ),
      );
    }
    return LayoutBuilder(
      builder: (context, bounds) => SingleChildScrollView(
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: bounds.maxHeight),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: HazeSpacing.md),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              mainAxisAlignment: MediaQuery.sizeOf(context).height < 640
                  ? MainAxisAlignment.center
                  : MainAxisAlignment.start,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: content,
            ),
          ),
        ),
      ),
    );
  }
}

/// Centers short public task content inside its usable body; long content scrolls.
class HazeShortStatusLayout extends StatelessWidget {
  const HazeShortStatusLayout({super.key, required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) => ScrollAffordance(
      builder: (scroll) => SingleChildScrollView(
        controller: scroll,
        child: ConstrainedBox(
          constraints: BoxConstraints(minHeight: bounds.maxHeight),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [child],
          ),
        ),
      ),
    ),
  );
}

/// Opens explanations on demand without changing a private operation's owner.
Future<T?> showHazeDetailsSheet<T>(
  BuildContext context, {
  required String title,
  required Widget child,
  Listenable? dismissalListenable,
  bool Function()? canDismiss,
  String closeLabel = ScreenCopy.close,
  String closeIdentifier = VaultSemanticIds.actionClose,
  Key? closeKey,
  T? closeResult,
}) => showHazeSheet<T>(
  context,
  dismissalListenable: dismissalListenable,
  canDismiss: canDismiss,
  closeResult: closeResult,
  builder: (context, onClose) => HazeSheetContents(
    title: title,
    closeLabel: closeLabel,
    closeIdentifier: closeIdentifier,
    closeKey: closeKey,
    onClose: onClose,
    child: child,
  ),
);

/// Shares the same route and dismissal fence with multi-step sheet contents.
Future<T?> showHazeSheet<T>(
  BuildContext context, {
  required Widget Function(BuildContext, VoidCallback?) builder,
  Listenable? dismissalListenable,
  bool Function()? canDismiss,
  T? closeResult,
}) async {
  final sheetMaxHeight = math.max(
    0.0,
    MediaQuery.sizeOf(context).height -
        MediaQuery.viewPaddingOf(context).top -
        HazeSheetTokens.topClearance,
  );
  final entry = _SheetDismissalEntry<T>(canDismiss?.call() ?? true);
  ModalRoute<T>? route;
  void updateDismissal() =>
      entry.canPopNotifier.value = canDismiss?.call() ?? true;
  dismissalListenable?.addListener(updateDismissal);
  try {
    return await showModalBottomSheet<T>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      // A guarded editor must not be dragged past its pending Save boundary.
      enableDrag: canDismiss == null,
      showDragHandle: false,
      backgroundColor: Colors.transparent,
      elevation: 0,
      barrierColor: HazeSheetTokens.scrim,
      sheetAnimationStyle: HazeMotion.reduced(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: HazeSheetTokens.enter,
              reverseDuration: HazeSheetTokens.exit,
            ),
      constraints: const BoxConstraints(maxWidth: HazeSizing.contentWidth),
      builder: (context) {
        if (canDismiss != null && route == null) {
          route = ModalRoute.of<T>(context);
          route?.registerPopEntry(entry);
        }
        Widget content() {
          final dismissible = canDismiss?.call() ?? true;
          return PopScope(
            canPop: dismissible,
            child: HazeFloatingSheet(
              maxHeight: sheetMaxHeight,
              child: builder(
                context,
                dismissible
                    ? () {
                        if (canDismiss?.call() ?? true) {
                          Navigator.of(context).pop(closeResult);
                        }
                      }
                    : null,
              ),
            ),
          );
        }

        return dismissalListenable == null
            ? content()
            : ListenableBuilder(
                listenable: dismissalListenable,
                builder: (context, _) => content(),
              );
      },
    );
  } finally {
    dismissalListenable?.removeListener(updateDismissal);
    route?.unregisterPopEntry(entry);
    entry.canPopNotifier.dispose();
  }
}

// Refresh the route fence immediately, before the next painted frame.
class _SheetDismissalEntry<T> extends PopEntry<T> {
  _SheetDismissalEntry(bool initial) : canPopNotifier = ValueNotifier(initial);
  @override
  final ValueNotifier<bool> canPopNotifier;
}

/// Existing detail disclosures render inline when combined in one review sheet.
class HazeInlineDetails extends InheritedWidget {
  const HazeInlineDetails({super.key, required super.child});
  @override
  bool updateShouldNotify(HazeInlineDetails oldWidget) => false;
}

class HazeDetailsRow extends StatelessWidget {
  const HazeDetailsRow({
    super.key,
    required this.label,
    required this.child,
    this.leading,
    this.semanticsIdentifier,
    this.reviewNavigation = false,
  });
  final String label;
  final Widget child;
  final Widget? leading;
  final String? semanticsIdentifier;
  final bool reviewNavigation;

  @override
  Widget build(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HazeInlineDetails>() != null
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              label,
              style: HazeSheetScope.contains(context)
                  ? HazeSheetTokens.groupTitle
                  : Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            child,
          ],
        )
      : HazeSettingsRow(
          label: label,
          leading: leading,
          semanticsIdentifier: semanticsIdentifier,
          reviewNavigation: reviewNavigation,
          onTap: () =>
              showHazeDetailsSheet<void>(context, title: label, child: child),
        );
}

/// A bounded scan window. The camera owner still controls capture and cleanup.
class HazeScanViewport extends StatelessWidget {
  const HazeScanViewport({
    super.key,
    required this.camera,
    required this.message,
    this.progress,
    this.verifying = false,
    this.maxSide = double.infinity,
  });
  final Widget camera;
  final String message;
  final double? progress;
  final bool verifying;
  final double maxSide;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Center(
        child: ConstrainedBox(
          constraints: BoxConstraints(maxWidth: maxSide),
          child: AspectRatio(
            key: const ValueKey('scan-viewport-square'),
            aspectRatio: 1,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(HazeRadii.surface),
              child: Stack(
                fit: StackFit.expand,
                children: [
                  camera,
                  IgnorePointer(child: CustomPaint(painter: _ScanCorners())),
                  if (verifying)
                    const ColoredBox(
                      color: Color(0xB3000000),
                      child: Center(
                        child: CircularProgressIndicator(color: Colors.white),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
      const SizedBox(height: HazeSpacing.md),
      Semantics(
        liveRegion: true,
        child: Text(message, style: Theme.of(context).textTheme.bodyMedium),
      ),
      const SizedBox(height: HazeSpacing.sm),
      ClipRRect(
        borderRadius: BorderRadius.circular(HazeRadii.progress),
        child: LinearProgressIndicator(
          minHeight: 6,
          borderRadius: BorderRadius.circular(HazeRadii.progress),
          value: verifying ? 1 : (progress ?? 0).clamp(0, 1),
          color: Theme.of(context).colorScheme.primary,
          backgroundColor: context.raisedSurface,
        ),
      ),
    ],
  );
}

class _ScanCorners extends CustomPainter {
  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = Colors.white
      ..strokeWidth = 3
      ..style = PaintingStyle.stroke
      ..strokeCap = StrokeCap.round;
    const inset = 16.0;
    const length = 20.0;
    for (final (x, y, dx, dy) in [
      (inset, inset, 1.0, 1.0),
      (size.width - inset, inset, -1.0, 1.0),
      (inset, size.height - inset, 1.0, -1.0),
      (size.width - inset, size.height - inset, -1.0, -1.0),
    ]) {
      canvas.drawPath(
        Path()
          ..moveTo(x, y + dy * length)
          ..lineTo(x, y)
          ..lineTo(x + dx * length, y),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_ScanCorners oldDelegate) => false;
}

/// Reserves the exact same square while a native QR presentation is preparing.
/// The supplied code retains its own quiet zone and square modules.
class HazeQrPlate extends StatelessWidget {
  const HazeQrPlate({super.key, this.child, this.size = 280});
  final Widget? child;
  final double size;
  static const quietZonePadding = 28.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final available = math.min(bounds.maxWidth, bounds.maxHeight);
      final extent = math.min(size, available);
      return Center(
        heightFactor: 1,
        child: SizedBox.square(
          key: const ValueKey('qr-plate-square'),
          dimension: extent,
          child: Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(HazeRadii.cameraQr),
            ),
            child: Padding(
              padding: const EdgeInsets.all(quietZonePadding),
              child:
                  child ??
                  ColoredBox(
                    color: context.raisedSurface,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(HazeSpacing.sm),
                        child: Text(
                          ScreenCopy.preparingQr,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodySmall,
                        ),
                      ),
                    ),
                  ),
            ),
          ),
        ),
      );
    },
  );
}

/// Compact non-secret preferences. Values wrap instead of truncating identity.
/// Applies the settings card's inset press surface without moving row content.
class HazeSettingsPressScope extends InheritedWidget {
  const HazeSettingsPressScope({super.key, required super.child});
  static bool contains(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HazeSettingsPressScope>() !=
      null;
  @override
  bool updateShouldNotify(HazeSettingsPressScope oldWidget) => false;
}

/// Lets row ink reach the shared card inset while preserving content positions.
class HazeSettingsPressSurface extends StatelessWidget {
  const HazeSettingsPressSurface({super.key, required this.builder});
  final Widget Function(BuildContext context, double inset) builder;
  @override
  Widget build(BuildContext context) {
    if (!HazeSettingsPressScope.contains(context)) return builder(context, 0);
    final theme = Theme.of(context);
    final pressed = theme.brightness == Brightness.dark
        ? const Color(0xFFFFFFFF).withValues(alpha: .08)
        : const Color(0xFF141818).withValues(alpha: .06);
    return Theme(
      data: theme.copyWith(
        highlightColor: pressed,
        splashFactory: NoSplash.splashFactory,
      ),
      child: LayoutBuilder(
        builder: (context, bounds) => OverflowBox(
          fit: OverflowBoxFit.deferToChild,
          minWidth: bounds.maxWidth + 24,
          maxWidth: bounds.maxWidth + 24,
          child: builder(context, 12),
        ),
      ),
    );
  }
}

class HazeSettingsRow extends StatelessWidget {
  const HazeSettingsRow({
    super.key,
    required this.label,
    this.value,
    this.semanticsValue,
    this.valueLayoutReferences,
    this.onTap,
    this.destructive = false,
    this.showChevron,
    this.leading,
    this.trailing,
    this.semanticsIdentifier,
    this.reviewNavigation = false,
  });
  final String label;
  final String? value;
  final String? semanticsValue;

  /// Reserves value height without rendering or exposing the reference labels.
  final List<String>? valueLayoutReferences;
  final VoidCallback? onTap;
  final bool destructive;
  final Widget? leading;
  final Widget? trailing;
  final String? semanticsIdentifier;
  final bool reviewNavigation;

  /// Retains the action marker while a temporary input fence disables the row.
  final bool? showChevron;

  @override
  Widget build(BuildContext context) {
    final content = onTap == null && showChevron == true
        ? Semantics(button: true, enabled: false, child: _content(context))
        : _content(context);
    return VaultIdentifiedSemantics(
      identifier: semanticsIdentifier,
      child: Semantics(value: semanticsValue, child: content),
    );
  }

  Widget _content(BuildContext context) => HazeSettingsPressSurface(
    builder: (context, inset) => Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(
          inset == 0 ? HazeRadii.surface : 12,
        ),
        overlayColor: inset == 0
            ? null
            : WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.pressed)
                    ? Theme.of(context).highlightColor
                    : null,
              ),
        splashFactory: inset == 0
            ? Theme.of(context).splashFactory
            : NoSplash.splashFactory,
        child: ConstrainedBox(
          constraints: const BoxConstraints(minHeight: HazeSizing.iconTarget),
          child: Padding(
            padding: EdgeInsets.symmetric(
              horizontal: inset,
              vertical: HazeSpacing.sm,
            ),
            child: LayoutBuilder(
              builder: (context, bounds) {
                final stacked = HazeFactRow.stacks(context, bounds.maxWidth);
                final labelText = Text(
                  label,
                  style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                    color: destructive
                        ? context.plumForeground
                        : onTap == null && showChevron == false
                        ? context.secondaryText
                        : Theme.of(context).colorScheme.onSurface,
                    fontSize: reviewNavigation ? 15 : 16,
                    height: reviewNavigation ? 21 / 15 : 22 / 16,
                    fontWeight: reviewNavigation
                        ? FontWeight.w500
                        : FontWeight.w400,
                  ),
                );
                return Row(
                  crossAxisAlignment: stacked
                      ? CrossAxisAlignment.start
                      : CrossAxisAlignment.center,
                  children: [
                    if (leading case final leading?) ...[
                      IconTheme(
                        data: IconThemeData(
                          size: 18,
                          color: context.secondaryText,
                        ),
                        child: leading,
                      ),
                      const SizedBox(width: HazeSpacing.sm),
                    ],
                    Expanded(
                      child: stacked && value != null
                          ? Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                labelText,
                                const SizedBox(height: HazeSpacing.xxs),
                                Align(
                                  alignment: AlignmentDirectional.centerEnd,
                                  child: _value(
                                    context,
                                    style: _valueStyle(context),
                                  ),
                                ),
                              ],
                            )
                          : labelText,
                    ),
                    if (!stacked && value != null) ...[
                      const SizedBox(width: HazeSpacing.sm),
                      Expanded(
                        child: _value(context, style: _valueStyle(context)),
                      ),
                    ],
                    if (trailing != null) ...[
                      const SizedBox(width: HazeSpacing.sm),
                      trailing!,
                    ],
                    const SizedBox(width: HazeSpacing.xs),
                    SizedBox(
                      width: 16,
                      child: !(showChevron ?? (onTap != null))
                          ? null
                          : const _HazeChevron(),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    ),
  );

  TextStyle? _valueStyle(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium?.copyWith(
        color: context.secondaryText,
        fontSize: 15,
        height: 22 / 15,
        fontWeight: FontWeight.w400,
      );

  Widget _value(BuildContext context, {TextStyle? style}) {
    final text = Text(value!, textAlign: TextAlign.end, style: style);
    final references = valueLayoutReferences;
    if (references == null) return text;
    return LayoutBuilder(
      builder: (context, bounds) {
        var height = 0.0;
        for (final reference in references) {
          final painter = TextPainter(
            text: TextSpan(
              text: reference,
              style: DefaultTextStyle.of(context).style.merge(style),
            ),
            textDirection: Directionality.of(context),
            textScaler: MediaQuery.textScalerOf(context),
            locale: Localizations.maybeLocaleOf(context),
          )..layout(maxWidth: bounds.maxWidth);
          height = math.max(height, painter.height);
          painter.dispose();
        }
        return ConstrainedBox(
          constraints: BoxConstraints(minHeight: height),
          child: text,
        );
      },
    );
  }
}

class _HazeChevron extends StatelessWidget {
  const _HazeChevron();

  @override
  Widget build(BuildContext context) => const ExcludeSemantics(
    child: VaultIcon(
      VaultGlyph.chevronRight,
      key: ValueKey('haze-chevron'),
      size: 16,
      color: Color(0xFF858686),
    ),
  );
}
