import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'vault_text_link.dart';

import '../theme/app_theme.dart';
import '../theme/theme.dart';
import '../theme/vault_icons.dart';
import '../../copy/screen_copy.dart';
import '../theme/design_tokens.dart';
import '../theme/tokens.dart' show VaultColors, VaultRadius, VaultSpace;
import '../motion/vault_motion.dart';
import 'vault_components.dart';
import 'vault_sheet.dart';
import 'scroll_affordance.dart';
import '../accessibility/vault_identified_semantics.dart';
import '../accessibility/vault_semantic_ids.dart';
import 'vault_icon.dart';
import 'vault_focus_ring.dart';

enum VaultButtonKind { primary, secondary, destructive }

/// A single action system across Welcome and operational screens.
class VaultButton extends StatefulWidget {
  const VaultButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.kind = VaultButtonKind.primary,
    this.icon,
    this.iconAlignment = IconAlignment.start,
    this.semanticsIdentifier,
    this.loading = false,
  });
  final String label;
  final VoidCallback? onPressed;
  final VaultButtonKind kind;
  final VaultGlyph? icon;
  final IconAlignment iconAlignment;
  final String? semanticsIdentifier;
  final bool loading;

  Widget _content() => Row(
    mainAxisSize: MainAxisSize.min,
    mainAxisAlignment: MainAxisAlignment.center,
    children: [
      if (iconAlignment == IconAlignment.start && icon != null) ...[
        VaultIcon(icon!, size: 18),
        const SizedBox(width: VaultSpacing.xs),
      ],
      Flexible(
        child: Text(loading ? '$label…' : label, textAlign: TextAlign.center),
      ),
      if (iconAlignment == IconAlignment.end && icon != null) ...[
        const SizedBox(width: VaultSpacing.xs),
        VaultIcon(icon!, size: 18),
      ],
    ],
  );

  @override
  State<VaultButton> createState() => _VaultButtonState();
}

class _VaultButtonState extends State<VaultButton> {
  final WidgetStatesController _states = WidgetStatesController();

  @override
  void initState() {
    super.initState();
    _syncAvailability();
  }

  @override
  void didUpdateWidget(covariant VaultButton oldWidget) {
    super.didUpdateWidget(oldWidget);
    _syncAvailability();
  }

  void _syncAvailability() {
    final disabled = widget.loading || widget.onPressed == null;
    _states.update(WidgetState.disabled, disabled);
    if (disabled) _states.update(WidgetState.pressed, false);
  }

  @override
  void dispose() {
    _states.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final inheritedStyle = FilledButtonTheme.of(context).style;
    final disabledStates = <WidgetState>{WidgetState.disabled};
    final disabledForeground =
        inheritedStyle?.foregroundColor?.resolve(disabledStates) ??
        (dark ? VaultColors.dark.ink : VaultColors.light.ink);
    final disabledBackground =
        inheritedStyle?.backgroundColor?.resolve(disabledStates) ??
        context.raisedSurface;
    final primaryForeground = dark
        ? VaultColors.dark.canvas
        : VaultColors.light.surfaceSunken;
    final primaryPressedForeground = dark
        ? VaultColors.light.canvas
        : VaultColors.light.surfaceSunken;
    final subtleStroke = BorderSide(
      color: Colors.white.withValues(alpha: .10),
      width: 1.5,
    );
    final content = widget._content();
    final action = widget.loading ? null : widget.onPressed;
    final primaryStyle =
        FilledButton.styleFrom(
          backgroundColor: scheme.primary,
          foregroundColor: primaryForeground,
          disabledBackgroundColor: disabledBackground,
          disabledForegroundColor: disabledForeground,
          side: subtleStroke,
          overlayColor: Colors.transparent,
        ).copyWith(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return disabledBackground;
            }
            if (states.contains(WidgetState.pressed)) {
              return VaultColors.light.primaryPressed;
            }
            return scheme.primary;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return disabledForeground;
            }
            if (states.contains(WidgetState.pressed)) {
              return primaryPressedForeground;
            }
            return primaryForeground;
          }),
        );
    final secondaryBackground = dark
        ? VaultColors.dark.surfaceSunken
        : VaultColors.light.surface;
    final secondaryPressed = dark
        ? VaultColors.dark.surfacePressed
        : VaultColors.light.surfaceSunken;
    final secondaryStyle =
        FilledButton.styleFrom(
          minimumSize: const Size.fromHeight(VaultSizing.primaryAction),
          backgroundColor: secondaryBackground,
          foregroundColor: scheme.onSurface,
          disabledBackgroundColor: disabledBackground,
          disabledForegroundColor: disabledForeground,
          overlayColor: Colors.transparent,
        ).copyWith(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return disabledBackground;
            }
            if (states.contains(WidgetState.pressed)) return secondaryPressed;
            return secondaryBackground;
          }),
        );
    final destructiveStyle =
        FilledButton.styleFrom(
          backgroundColor: VaultColors.destructiveButtonFill,
          foregroundColor: VaultColors.onDestructiveButton,
          disabledBackgroundColor: disabledBackground,
          disabledForegroundColor: disabledForeground,
          side: BorderSide(
            color: Colors.white.withValues(alpha: .10),
            width: 1.5,
          ),
          overlayColor: Colors.transparent,
        ).copyWith(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) {
              return disabledBackground;
            }
            if (states.contains(WidgetState.pressed)) {
              return VaultColors.destructiveButtonPressedFill;
            }
            return VaultColors.destructiveButtonFill;
          }),
        );
    final style = switch (widget.kind) {
      VaultButtonKind.secondary => secondaryStyle,
      VaultButtonKind.primary => primaryStyle,
      VaultButtonKind.destructive => destructiveStyle,
    };
    final button = ListenableBuilder(
      listenable: _states,
      child: content,
      builder: (context, child) => TweenAnimationBuilder<double>(
        tween: Tween(
          begin: 0,
          end: _states.value.contains(WidgetState.pressed) ? 1 : 0,
        ),
        duration: VaultMotion.press,
        curve: VaultMotion.easeOut,
        builder: (context, progress, _) {
          final fill = action == null
              ? disabledBackground
              : Color.lerp(
                  style.backgroundColor!.resolve({}),
                  style.backgroundColor!.resolve({WidgetState.pressed}),
                  progress,
                )!;
          final ink = action == null
              ? disabledForeground
              : Color.lerp(
                  style.foregroundColor!.resolve({}),
                  style.foregroundColor!.resolve({WidgetState.pressed}),
                  progress,
                )!;
          return FilledButton(
            statesController: _states,
            style: style.copyWith(
              animationDuration: Duration.zero,
              backgroundColor: WidgetStatePropertyAll(fill),
              foregroundColor: WidgetStatePropertyAll(ink),
            ),
            onPressed: action,
            child: DefaultTextStyle.merge(
              style: TextStyle(color: ink),
              child: IconTheme.merge(
                data: IconThemeData(color: ink),
                child: child!,
              ),
            ),
          );
        },
      ),
    );
    return VaultFocusRing(
      enabled: action != null,
      color: widget.kind == VaultButtonKind.destructive && !dark
          ? VaultColors.destructiveFocus
          : null,
      child: VaultIdentifiedSemantics(
        identifier: widget.semanticsIdentifier,
        child: button,
      ),
    );
  }
}

/// One status hierarchy for recoverable failures and blocked actions.
class VaultStatusPanel extends StatelessWidget {
  const VaultStatusPanel({
    super.key,
    required this.icon,
    required this.title,
    this.message,
    required this.primary,
    this.secondary,
    this.supportDetails,
    this.centerContent = false,
    this.supplement,
    this.badge,
  });

  final VaultGlyph icon;
  final String title;
  final String? message;
  final Widget primary;
  final Widget? secondary;
  final Widget? supportDetails;
  final bool centerContent;
  final Widget? supplement;
  final Widget? badge;

  @override
  Widget build(BuildContext context) {
    final content = <Widget>[
      Align(
        alignment: Alignment.center,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 310),
          child: VaultStatusBlock(
            icon: icon,
            title: title,
            body: message,
            liveRegion: true,
            badge: badge,
          ),
        ),
      ),
      const SizedBox(height: VaultSpacing.lg),
      if (supplement != null) ...[
        supplement!,
        const SizedBox(height: VaultSpacing.lg),
      ],
      VaultSupportActions(
        details: supportDetails,
        actions: [
          Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              primary,
              if (secondary case final secondary?) ...[
                const SizedBox(height: VaultSpacing.xs),
                secondary,
              ],
            ],
          ),
        ],
      ),
    ];
    if (centerContent) {
      return VaultShortStatusLayout(
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: VaultSpacing.md),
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
            padding: const EdgeInsets.symmetric(vertical: VaultSpacing.md),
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
class VaultShortStatusLayout extends StatelessWidget {
  const VaultShortStatusLayout({super.key, required this.child});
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
Future<T?> showVaultDetailsSheet<T>(
  BuildContext context, {
  required String title,
  required Widget child,
  Listenable? dismissalListenable,
  bool Function()? canDismiss,
  String closeLabel = ScreenCopy.close,
  String closeIdentifier = VaultSemanticIds.actionClose,
  Key? closeKey,
  T? closeResult,
}) => showVaultSheet<T>(
  context,
  dismissalListenable: dismissalListenable,
  canDismiss: canDismiss,
  closeResult: closeResult,
  builder: (context, onClose) => VaultSheetContents(
    title: title,
    closeLabel: closeLabel,
    closeIdentifier: closeIdentifier,
    closeKey: closeKey,
    onClose: onClose,
    child: child,
  ),
);

/// One support entry: inline in a sheet, a details sheet from a page.
class VaultSupportDetails extends StatefulWidget {
  const VaultSupportDetails({
    super.key,
    required this.details,
    this.onRouteChanged,
  });

  final Widget details;

  /// The observer used by the screen owner to retire this exact sheet route.
  final ValueChanged<ModalRoute<void>?>? onRouteChanged;

  @override
  State<VaultSupportDetails> createState() => _VaultSupportDetailsState();
}

class _VaultSupportDetailsState extends State<VaultSupportDetails> {
  bool _expanded = false;

  Future<void> _open(BuildContext context) async {
    try {
      await showVaultDetailsSheet<void>(
        context,
        title: ScreenCopy.detailsForSupport,
        child: Builder(
          builder: (sheetContext) {
            widget.onRouteChanged?.call(ModalRoute.of<void>(sheetContext));
            return widget.details;
          },
        ),
      );
    } finally {
      widget.onRouteChanged?.call(null);
    }
  }

  @override
  Widget build(BuildContext context) {
    final inline = VaultSheetScope.contains(context);
    final link = VaultIdentifiedSemantics(
      identifier: VaultSemanticIds.reviewSupportDetails,
      child: MergeSemantics(
        child: Semantics(
          expanded: inline ? _expanded : null,
          child: VaultTextLink(
            onPressed: inline
                ? () => setState(() => _expanded = !_expanded)
                : () => _open(context),
            style: TextButton.styleFrom(
              minimumSize: const Size(0, 44),
              foregroundColor: context.colors.ink,
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 10),
            ),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                Flexible(
                  child: Text(
                    ScreenCopy.detailsForSupport,
                    textAlign: TextAlign.center,
                    style: context.type.textLink,
                  ),
                ),
                const SizedBox(width: 4),
                // In a sheet the details open in place: down when closed,
                // up when open. From a page it opens another sheet: right.
                // Optical alignment: the centered glyph sits on the cap
                // middle; move it down to the lowercase middle of the label.
                Transform.translate(
                  offset: const Offset(0, 1.5),
                  child: AnimatedRotation(
                    turns: !inline ? 0 : (_expanded ? 0.75 : 0.25),
                    duration: VaultMotion.reduced(context)
                        ? Duration.zero
                        : VaultMotion.base,
                    curve: VaultMotion.easeOut,
                    child: const Icon(VaultIcons.chevronRight, size: 18),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
    if (!inline) return link;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        link,
        TweenAnimationBuilder<double>(
          tween: Tween(end: _expanded ? 1 : 0),
          duration: VaultMotion.reduced(context)
              ? Duration.zero
              : VaultMotion.base,
          curve: VaultMotion.easeOut,
          builder: (context, reveal, box) => reveal == 0
              ? const SizedBox(width: double.infinity)
              : ClipRect(
                  child: Align(
                    alignment: Alignment.topCenter,
                    heightFactor: reveal,
                    child: Opacity(
                      opacity: reveal,
                      child: SizedBox(width: double.infinity, child: box),
                    ),
                  ),
                ),
          child: Padding(
            padding: const EdgeInsets.only(top: VaultSpace.sm),
            child: DecoratedBox(
              decoration: ShapeDecoration(
                color: context.colors.surfaceSunken,
                shape: RoundedSuperellipseBorder(
                  borderRadius: BorderRadius.circular(VaultRadius.row),
                ),
              ),
              child: Padding(
                padding: const EdgeInsets.all(VaultSpace.md),
                child: DefaultTextStyle.merge(
                  style: context.type.callout.copyWith(
                    color: context.colors.inkSecondary,
                  ),
                  child: widget.details,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}

/// Keeps the support link 16 points above the task's action stack.
class VaultSupportActions extends StatelessWidget {
  const VaultSupportActions({super.key, this.details, required this.actions});

  final Widget? details;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      if (details case final details?) ...[
        VaultSupportDetails(details: details),
        if (actions.isNotEmpty) const SizedBox(height: VaultSpacing.md),
      ],
      for (var i = 0; i < actions.length; i++) ...[
        if (i > 0) const SizedBox(height: VaultSpacing.sm),
        actions[i],
      ],
    ],
  );
}

/// Shares the same route and dismissal fence with multi-step sheet contents.
Future<T?> showVaultSheet<T>(
  BuildContext context, {
  required Widget Function(BuildContext, VoidCallback?) builder,
  Listenable? dismissalListenable,
  bool Function()? canDismiss,
  T? closeResult,
}) async {
  final sheetMaxHeight = VaultFloatingSheet.maxHeightFor(context);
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
      barrierColor: VaultSheetTokens.scrim,
      sheetAnimationStyle: VaultMotion.reduced(context)
          ? AnimationStyle.noAnimation
          : const AnimationStyle(
              duration: VaultSheetTokens.enter,
              reverseDuration: VaultSheetTokens.exit,
            ),
      constraints: const BoxConstraints(maxWidth: VaultSizing.contentWidth),
      builder: (context) {
        if (canDismiss != null && route == null) {
          route = ModalRoute.of<T>(context);
          route?.registerPopEntry(entry);
        }
        Widget content() {
          final dismissible = canDismiss?.call() ?? true;
          void close() {
            if ((canDismiss?.call() ?? true) &&
                (ModalRoute.isCurrentOf(context) ?? true)) {
              Navigator.of(context).pop(closeResult);
            }
          }

          return PopScope(
            canPop: dismissible,
            child: VaultIosEdgeBack(
              enabled: dismissible,
              onBack: close,
              child: VaultFloatingSheet(
                maxHeight: sheetMaxHeight,
                child: builder(context, dismissible ? close : null),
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
class VaultInlineDetails extends InheritedWidget {
  const VaultInlineDetails({super.key, required super.child});
  @override
  bool updateShouldNotify(VaultInlineDetails oldWidget) => false;
}

class VaultDetailsRow extends StatelessWidget {
  const VaultDetailsRow({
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
      context.dependOnInheritedWidgetOfExactType<VaultInlineDetails>() != null
      ? Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              label,
              style: VaultSheetScope.contains(context)
                  ? VaultSheetTokens.groupTitle
                  : Theme.of(context).textTheme.titleMedium,
            ),
            const SizedBox(height: 12),
            child,
          ],
        )
      : VaultListRow(
          label: label,
          leading: leading,
          semanticsIdentifier: semanticsIdentifier,
          reviewNavigation: reviewNavigation,
          onTap: () =>
              showVaultDetailsSheet<void>(context, title: label, child: child),
        );
}

/// Reserves the exact same square while a native QR presentation is preparing.
/// The supplied code retains its own quiet zone and square modules.
class VaultQrPlate extends StatelessWidget {
  const VaultQrPlate({
    super.key,
    this.child,
    this.size = 280,
    this.padding = quietZonePadding,
  }) : assert(padding >= 0);
  final Widget? child;
  final double size;
  final double padding;
  static const quietZonePadding = 28.0;
  static const responseSide = 272.0;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, bounds) {
      final available = math.min(bounds.maxWidth, bounds.maxHeight);
      final extent = math.min(size, available);
      return Center(
        widthFactor: 1,
        heightFactor: 1,
        child: SizedBox.square(
          key: const ValueKey('qr-plate-square'),
          dimension: extent,
          child: Container(
            decoration: BoxDecoration(
              color: context.qrPlate,
              borderRadius: BorderRadius.circular(VaultRadii.cameraQr),
            ),
            child: Padding(
              padding: EdgeInsets.all(padding),
              child:
                  child ??
                  ColoredBox(
                    color: context.raisedSurface,
                    child: Center(
                      child: Padding(
                        padding: const EdgeInsets.all(VaultSpacing.sm),
                        child: Text(
                          ScreenCopy.preparingQr,
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyLarge,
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
/// Keeps existing row content geometry while card ink paints on its Material.
class VaultListPressSurface extends StatelessWidget {
  const VaultListPressSurface({super.key, required this.builder});
  final Widget Function(BuildContext context, double inset) builder;
  @override
  Widget build(BuildContext context) =>
      VaultCardPressScope.maybeOf(context) == null
      ? Material(color: Colors.transparent, child: builder(context, 0))
      : builder(context, 0);
}

class VaultListRow extends StatelessWidget {
  const VaultListRow({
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
    this.settingsStyle = false,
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
  final bool settingsStyle;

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

  Widget _content(BuildContext context) => VaultListPressSurface(
    builder: (context, inset) => VaultRowPress(
      onTap: onTap,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          minHeight: settingsStyle ? 60 : VaultSizing.iconTarget,
        ),
        child: Padding(
          padding: EdgeInsets.symmetric(
            horizontal: inset,
            vertical: settingsStyle ? 12 : VaultSpacing.sm,
          ),
          child: LayoutBuilder(
            builder: (context, bounds) {
              final focused = VaultFocusRing.focusedOf(context);
              final hasChevron = showChevron ?? (onTap != null);
              final reservesTrailingSlot = trailing != null || hasChevron;
              final stacked = settingsStyle
                  ? _settingsValueStacks(context, bounds.maxWidth, hasChevron)
                  : VaultFactRow.stacks(context, bounds.maxWidth);
              final destructiveColor =
                  destructive &&
                      focused &&
                      Theme.of(context).brightness == Brightness.dark
                  ? VaultColors.onDestructiveButton
                  : context.plumForeground;
              final labelText = Text(
                label,
                style: Theme.of(context).textTheme.bodyLarge?.copyWith(
                  color: destructive
                      ? destructiveColor
                      : !settingsStyle && onTap == null && showChevron == false
                      ? context.secondaryText
                      : Theme.of(context).colorScheme.onSurface,
                  fontSize: 16,
                  height: 22 / 16,
                  fontFamily: settingsStyle ? VaultType.uiFamily : null,
                  fontWeight: reviewNavigation || settingsStyle
                      ? FontWeight.w500
                      : FontWeight.w400,
                ),
              );
              return Row(
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  if (leading case final leading?) ...[
                    IconTheme(
                      data: IconThemeData(
                        size: settingsStyle ? 20 : 18,
                        color: settingsStyle
                            ? destructive
                                  ? destructiveColor
                                  : Theme.of(context).colorScheme.onSurface
                            : context.secondaryText,
                      ),
                      child: leading,
                    ),
                    const SizedBox(width: VaultSpacing.sm),
                  ],
                  Expanded(
                    child: stacked && value != null
                        ? Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              labelText,
                              const SizedBox(height: VaultSpacing.xxs),
                              Align(
                                alignment: AlignmentDirectional.centerStart,
                                child: _value(
                                  context,
                                  style: _valueStyle(context),
                                  textAlign: TextAlign.start,
                                ),
                              ),
                            ],
                          )
                        : labelText,
                  ),
                  if (!stacked && value != null) ...[
                    const SizedBox(width: VaultSpacing.sm),
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxWidth: settingsStyle
                            ? bounds.maxWidth
                            : bounds.maxWidth / 2,
                      ),
                      child: _value(context, style: _valueStyle(context)),
                    ),
                  ],
                  if (trailing != null) ...[
                    const SizedBox(width: VaultSpacing.sm),
                    trailing!,
                  ],
                  if (reservesTrailingSlot) ...[
                    const SizedBox(width: VaultSpacing.xs),
                    SizedBox(
                      width: settingsStyle ? 20 : 16,
                      child: hasChevron
                          ? settingsStyle
                                ? VaultIcon(
                                    VaultGlyph.chevronForward,
                                    key: const ValueKey('vault-chevron'),
                                    size: 20,
                                    color: context.mutedIcon,
                                  )
                                : const _VaultChevron()
                          : null,
                    ),
                  ],
                ],
              );
            },
          ),
        ),
      ),
    ),
  );

  TextStyle? _valueStyle(BuildContext context) =>
      Theme.of(context).textTheme.bodyMedium?.copyWith(
        fontFamily: settingsStyle ? VaultType.uiFamily : null,
        color: settingsStyle
            ? Theme.of(context).colorScheme.onSurface
            : context.secondaryText,
        fontSize: 16,
        height: 22 / 16,
        fontWeight: settingsStyle ? FontWeight.w500 : FontWeight.w400,
      );

  bool _settingsValueStacks(BuildContext context, double width, bool chevron) {
    if (value == null) return false;
    double textWidth(String text, TextStyle? style) {
      final painter = TextPainter(
        text: TextSpan(text: text, style: style),
        textDirection: Directionality.of(context),
        textScaler: MediaQuery.textScalerOf(context),
        locale: Localizations.maybeLocaleOf(context),
      )..layout();
      final result = painter.width;
      painter.dispose();
      return result;
    }

    final labelStyle = Theme.of(context).textTheme.bodyLarge?.copyWith(
      fontFamily: VaultType.uiFamily,
      fontSize: 16,
      height: 22 / 16,
      fontWeight: FontWeight.w500,
    );
    final occupied =
        (leading == null ? 0 : 32) +
        (trailing == null ? 0 : 48) +
        (chevron ? 28 : 0);
    return textWidth(label, labelStyle) +
            12 +
            textWidth(value!, _valueStyle(context)) >
        width - occupied;
  }

  Widget _value(
    BuildContext context, {
    TextStyle? style,
    TextAlign textAlign = TextAlign.end,
  }) {
    final text = Text(value!, textAlign: textAlign, style: style);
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

class _VaultChevron extends StatelessWidget {
  const _VaultChevron();

  @override
  Widget build(BuildContext context) => ExcludeSemantics(
    child: VaultIcon(
      VaultGlyph.chevronRight,
      key: const ValueKey('vault-chevron'),
      size: 16,
      color: VaultColors.light.inkTertiary,
    ),
  );
}
