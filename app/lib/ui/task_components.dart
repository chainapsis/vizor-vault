import 'dart:math' as math;

import 'package:flutter/material.dart';

import 'app_theme.dart';
import 'copy/screen_copy.dart';
import 'design_tokens.dart';
import 'haze_components.dart';
import 'scroll_affordance.dart';
import 'vault_identified_semantics.dart';
import 'vault_semantic_ids.dart';

enum HazeButtonKind { primary, secondary, destructive }

/// A single action system across Welcome and operational screens.
class HazeButton extends StatelessWidget {
  const HazeButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.kind = HazeButtonKind.primary,
    this.semanticsIdentifier,
  });
  final String label;
  final VoidCallback? onPressed;
  final HazeButtonKind kind;
  final String? semanticsIdentifier;

  @override
  Widget build(BuildContext context) {
    final button = switch (kind) {
      HazeButtonKind.secondary => TextButton(
        style: TextButton.styleFrom(
          minimumSize: const Size.fromHeight(HazeSizing.action),
        ),
        onPressed: onPressed,
        child: Text(label, textAlign: TextAlign.center),
      ),
      HazeButtonKind.primary => FilledButton(
        onPressed: onPressed,
        child: Text(label, textAlign: TextAlign.center),
      ),
      HazeButtonKind.destructive => FilledButton(
        style: FilledButton.styleFrom(
          backgroundColor: Theme.of(context).colorScheme.error,
          foregroundColor: Theme.of(context).colorScheme.onError,
        ),
        onPressed: onPressed,
        child: Text(label, textAlign: TextAlign.center),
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

  final IconData icon;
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
      HazeStatusBlock(
        icon: icon,
        title: title,
        body: message,
        liveRegion: true,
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
}) async {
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
      showDragHandle: canDismiss == null,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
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
            child: Padding(
              padding: EdgeInsets.only(
                bottom: math.max(
                  MediaQuery.viewPaddingOf(context).bottom,
                  MediaQuery.viewInsetsOf(context).bottom,
                ),
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(context).height * 0.85,
                ),
                child: Padding(
                  padding: EdgeInsets.fromLTRB(
                    HazeSpacing.pageInset(MediaQuery.sizeOf(context).width),
                    canDismiss == null ? 0 : HazeSpacing.md,
                    HazeSpacing.pageInset(MediaQuery.sizeOf(context).width),
                    HazeSpacing.lg,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Row(
                        crossAxisAlignment:
                            canDismiss != null &&
                                MediaQuery.textScalerOf(context).scale(14) > 18
                            ? CrossAxisAlignment.start
                            : CrossAxisAlignment.center,
                        children: [
                          Expanded(
                            child: Text(
                              title,
                              style: Theme.of(context).textTheme.titleLarge,
                            ),
                          ),
                          VaultIdentifiedSemantics(
                            identifier: VaultSemanticIds.actionClose,
                            child: IconButton(
                              tooltip: ScreenCopy.close,
                              onPressed: dismissible
                                  ? () {
                                      if (canDismiss?.call() ?? true) {
                                        Navigator.of(context).pop();
                                      }
                                    }
                                  : null,
                              icon: const Icon(Icons.close_rounded),
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: HazeSpacing.sm),
                      Flexible(
                        child: canDismiss == null
                            ? SingleChildScrollView(child: child)
                            : ScrollAffordance(
                                expand: false,
                                builder: (scroll) => SingleChildScrollView(
                                  controller: scroll,
                                  child: child,
                                ),
                              ),
                      ),
                    ],
                  ),
                ),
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
    this.semanticsIdentifier,
  });
  final String label;
  final Widget child;
  final String? semanticsIdentifier;

  @override
  Widget build(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HazeInlineDetails>() != null
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(label, style: Theme.of(context).textTheme.titleMedium),
            const SizedBox(height: 12),
            child,
          ],
        )
      : HazeSettingsRow(
          label: label,
          semanticsIdentifier: semanticsIdentifier,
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
              padding: const EdgeInsets.all(28),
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
class HazeSettingsRow extends StatelessWidget {
  const HazeSettingsRow({
    super.key,
    required this.label,
    this.value,
    this.valueLayoutReferences,
    this.onTap,
    this.destructive = false,
    this.showChevron,
    this.trailing,
    this.semanticsIdentifier,
  });
  final String label;
  final String? value;

  /// Reserves value height without rendering or exposing the reference labels.
  final List<String>? valueLayoutReferences;
  final VoidCallback? onTap;
  final bool destructive;
  final Widget? trailing;
  final String? semanticsIdentifier;

  /// Retains the action marker while a temporary input fence disables the row.
  final bool? showChevron;

  @override
  Widget build(BuildContext context) {
    final content = onTap == null && showChevron == true
        ? Semantics(button: true, enabled: false, child: _content(context))
        : _content(context);
    return VaultIdentifiedSemantics(
      identifier: semanticsIdentifier,
      child: content,
    );
  }

  Widget _content(BuildContext context) => Material(
    color: Colors.transparent,
    child: InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(HazeRadii.surface),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: HazeSizing.iconTarget),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: HazeSpacing.sm),
          child: LayoutBuilder(
            builder: (context, bounds) {
              final stacked = HazeFactRow.stacks(context, bounds.maxWidth);
              final labelText = Text(
                label,
                style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                  color: destructive
                      ? const Color(0xFF772E89)
                      : onTap == null && showChevron == false
                      ? context.secondaryText
                      : null,
                ),
              );
              return Row(
                crossAxisAlignment: stacked
                    ? CrossAxisAlignment.start
                    : CrossAxisAlignment.center,
                children: [
                  Expanded(
                    child: stacked && value != null
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              labelText,
                              const SizedBox(height: HazeSpacing.xxs),
                              Align(
                                alignment: AlignmentDirectional.centerEnd,
                                child: _value(context),
                              ),
                            ],
                          )
                        : labelText,
                  ),
                  if (!stacked && value != null) ...[
                    const SizedBox(width: HazeSpacing.sm),
                    Expanded(
                      child: _value(
                        context,
                        style: Theme.of(context).textTheme.bodyMedium,
                      ),
                    ),
                  ],
                  if (trailing != null) ...[
                    const SizedBox(width: HazeSpacing.sm),
                    trailing!,
                  ],
                  const SizedBox(width: HazeSpacing.xs),
                  SizedBox(
                    width: HazeSizing.icon,
                    child: !(showChevron ?? (onTap != null))
                        ? null
                        : Padding(
                            padding: EdgeInsets.only(
                              top: stacked
                                  ? math.max(
                                      0.0,
                                      (MediaQuery.textScalerOf(context)
                                                      .scale(14) *
                                                  1.5 -
                                              HazeSizing.icon) /
                                          2,
                                    )
                                  : 0,
                            ),
                            child: Icon(
                              Icons.chevron_right,
                              size: HazeSizing.icon,
                              color: destructive
                                  ? Theme.of(context).colorScheme.error
                                  : context.secondaryText,
                            ),
                          ),
                  ),
                ],
              );
            },
          ),
        ),
      ),
    ),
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
