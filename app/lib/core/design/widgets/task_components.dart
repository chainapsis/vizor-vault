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

part 'task_status_panel.dart';
part 'task_support_details.dart';
part 'task_detail_sheet.dart';
part 'task_list_row.dart';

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
