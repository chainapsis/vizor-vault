import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import 'app_theme.dart';
import 'design_tokens.dart';
import 'task_components.dart' show VaultListPressSurface;
import 'vault_sheet.dart' show VaultRowPress;

/// A committed-value toggle: pending admission disables input, not its paint.
class VaultToggle extends StatefulWidget {
  const VaultToggle({super.key, required this.value, required this.onChanged});

  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  State<VaultToggle> createState() => _VaultToggleState();
}

class _VaultToggleState extends State<VaultToggle> {
  bool _showFocus = false;
  double? _drag;

  @override
  void didUpdateWidget(VaultToggle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.onChanged == null || oldWidget.value != widget.value) {
      _drag = null;
    }
  }

  void _request(bool value) {
    final change = widget.onChanged;
    if (change != null && value != widget.value) change(value);
  }

  @override
  Widget build(BuildContext context) {
    final enabled = widget.onChanged != null;
    final scheme = Theme.of(context).colorScheme;
    final dark = Theme.of(context).brightness == Brightness.dark;
    final offTrack = dark ? AppColors.darkOffTrack : AppColors.lightRaised;
    return Semantics(
      toggled: widget.value,
      enabled: enabled,
      onTap: enabled ? () => _request(!widget.value) : null,
      child: ExcludeSemantics(
        child: FocusableActionDetector(
          enabled: enabled,
          mouseCursor: enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          onShowFocusHighlight: (visible) {
            if (mounted) setState(() => _showFocus = visible);
          },
          shortcuts: const {
            SingleActivator(LogicalKeyboardKey.space): ActivateIntent(),
            SingleActivator(LogicalKeyboardKey.enter): ActivateIntent(),
          },
          actions: {
            ActivateIntent: CallbackAction<ActivateIntent>(
              onInvoke: (_) {
                _request(!widget.value);
                return null;
              },
            ),
          },
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: enabled ? () => _request(!widget.value) : null,
            onHorizontalDragStart: enabled ? (_) => _drag = 0 : null,
            onHorizontalDragUpdate: enabled
                ? (details) {
                    if (_drag != null) _drag = _drag! + details.delta.dx;
                  }
                : null,
            onHorizontalDragCancel: enabled ? () => _drag = null : null,
            onHorizontalDragEnd: enabled
                ? (_) {
                    final drag = _drag;
                    _drag = null;
                    if (drag == null || drag == 0) return;
                    final direction =
                        Directionality.of(context) == TextDirection.ltr
                        ? 1
                        : -1;
                    _request(drag * direction > 0);
                  }
                : null,
            child: SizedBox(
              width: VaultToggleSizing.trackWidth,
              height: VaultSizing.iconTarget,
              child: Center(
                child: SizedBox(
                  width: VaultToggleSizing.trackWidth,
                  height: VaultToggleSizing.trackHeight,
                  child: DecoratedBox(
                    key: const ValueKey('settings-toggle-track'),
                    decoration: BoxDecoration(
                      color: widget.value ? context.seal : offTrack,
                      borderRadius: BorderRadius.circular(VaultRadii.pill),
                      border: Border.all(
                        color: _showFocus
                            ? scheme.onSurface
                            : widget.value
                            ? context.seal
                            : offTrack,
                        width: _showFocus
                            ? VaultToggleSizing.focusBorder
                            : VaultToggleSizing.border,
                      ),
                    ),
                    child: Padding(
                      padding: const EdgeInsets.all(VaultToggleSizing.inset),
                      child: AnimatedAlign(
                        duration: VaultMotion.reduced(context)
                            ? Duration.zero
                            : VaultMotion.feedback,
                        curve: VaultMotion.enter,
                        alignment: widget.value
                            ? AlignmentDirectional.centerEnd
                            : AlignmentDirectional.centerStart,
                        child: Container(
                          key: const ValueKey('settings-toggle-thumb'),
                          width: VaultToggleSizing.thumbWidth,
                          height: VaultToggleSizing.thumbHeight,
                          decoration: BoxDecoration(
                            color: AppColors.toggleThumb,
                            borderRadius: BorderRadius.circular(
                              VaultRadii.pill,
                            ),
                            border: widget.value
                                ? Border.all(color: scheme.outline)
                                : dark
                                ? null
                                : Border.all(
                                    color: AppColors.lightControlOutline,
                                  ),
                          ),
                        ),
                      ),
                    ),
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

/// Keeps the full Settings row and its toggle as one accessible control.
class VaultToggleTile extends StatelessWidget {
  const VaultToggleTile({
    super.key,
    required this.title,
    this.subtitle,
    required this.value,
    required this.onChanged,
  });

  final Widget title;
  final Widget? subtitle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  @override
  Widget build(BuildContext context) => MergeSemantics(
    child: VaultListPressSurface(
      builder: (context, inset) => VaultRowPress(
        onTap: onChanged == null ? null : () => onChanged!(!value),
        excludeFromSemantics: true,
        child: ListTile(
          contentPadding: EdgeInsets.symmetric(horizontal: inset),
          shape: inset == 0
              ? null
              : RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          enabled: onChanged != null,
          internalAddSemanticForOnTap: false,
          title: title,
          subtitle: subtitle,
          titleTextStyle: Theme.of(context).textTheme.bodyLarge?.copyWith(
            color: Theme.of(context).colorScheme.onSurface,
            fontSize: 16,
            height: 22 / 16,
            fontWeight: FontWeight.w400,
          ),
          subtitleTextStyle: Theme.of(context).textTheme.bodyMedium
              ?.copyWith(color: context.secondaryText),
          onTap: null,
          trailing: ExcludeFocus(
            child: VaultToggle(value: value, onChanged: onChanged),
          ),
        ),
      ),
    ),
  );
}
