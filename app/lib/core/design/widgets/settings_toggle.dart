import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';

import '../theme/app_theme.dart';
import '../theme/design_tokens.dart';
import 'task_components.dart' show VaultListPressSurface;
import 'vault_focus_ring.dart';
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
    this.leading,
    this.settingsStyle = false,
  });

  final Widget title;
  final Widget? subtitle;
  final Widget? leading;
  final bool settingsStyle;
  final bool value;
  final ValueChanged<bool>? onChanged;

  Color _copyColor(BuildContext context, {required bool supporting}) {
    final focused = VaultFocusRing.focusedOf(context);
    if (onChanged == null || (supporting && (focused || settingsStyle))) {
      return Theme.of(context).brightness == Brightness.dark
          ? AppColors.darkBody
          : AppColors.lightBody;
    }
    return supporting
        ? context.secondaryText
        : Theme.of(context).colorScheme.onSurface;
  }

  @override
  Widget build(BuildContext context) {
    if (settingsStyle && MediaQuery.textScalerOf(context).scale(16) > 24) {
      // Keep full words readable when the scaled label and 48-point switch
      // target cannot share a line. The entire tile remains one control.
      return MergeSemantics(
        child: VaultListPressSurface(
          builder: (context, inset) => VaultRowPress(
            onTap: onChanged == null ? null : () => onChanged!(!value),
            excludeFromSemantics: true,
            child: Builder(
              builder: (rowContext) => Padding(
                padding: EdgeInsets.symmetric(horizontal: inset, vertical: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        if (leading != null) ...[
                          ExcludeSemantics(
                            child: IconTheme(
                              data: IconThemeData(
                                size: 20,
                                color: Theme.of(context).colorScheme.onSurface,
                              ),
                              child: leading!,
                            ),
                          ),
                          const SizedBox(width: 12),
                        ],
                        Expanded(
                          child: DefaultTextStyle.merge(
                            style: TextStyle(
                              fontSize: 16,
                              height: 22 / 16,
                              fontWeight: FontWeight.w500,
                              color: _copyColor(rowContext, supporting: false),
                            ),
                            child: title,
                          ),
                        ),
                      ],
                    ),
                    if (subtitle != null)
                      Padding(
                        padding: EdgeInsetsDirectional.only(
                          start: leading == null ? 0 : 32,
                          top: 8,
                        ),
                        child: DefaultTextStyle.merge(
                          style: TextStyle(
                            fontSize: 16,
                            height: 22 / 16,
                            color: _copyColor(rowContext, supporting: true),
                          ),
                          child: subtitle!,
                        ),
                      ),
                    Align(
                      alignment: AlignmentDirectional.centerEnd,
                      child: ExcludeFocus(
                        child: VaultToggle(value: value, onChanged: onChanged),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      );
    }
    return MergeSemantics(
      child: VaultListPressSurface(
        builder: (context, inset) => VaultRowPress(
          onTap: onChanged == null ? null : () => onChanged!(!value),
          excludeFromSemantics: true,
          child: Builder(
            builder: (rowContext) => ListTile(
              minTileHeight: settingsStyle ? 52 : null,
              minLeadingWidth: settingsStyle ? 20 : null,
              horizontalTitleGap: settingsStyle ? 12 : null,
              isThreeLine: false,
              titleAlignment: settingsStyle ? ListTileTitleAlignment.top : null,
              leading: leading == null
                  ? null
                  : ExcludeSemantics(
                      child: IconTheme(
                        data: IconThemeData(
                          size: 20,
                          color: Theme.of(context).colorScheme.onSurface,
                        ),
                        child: leading!,
                      ),
                    ),
              contentPadding: EdgeInsets.symmetric(horizontal: inset),
              shape: inset == 0
                  ? null
                  : RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
              enabled: onChanged != null,
              // ListTile resolves disabled ink separately from its text styles.
              textColor: onChanged == null
                  ? WidgetStateColor.resolveWith(
                      (_) => _copyColor(rowContext, supporting: false),
                    )
                  : null,
              internalAddSemanticForOnTap: false,
              title: title,
              subtitle: subtitle,
              titleTextStyle: Theme.of(context).textTheme.bodyLarge?.copyWith(
                color: _copyColor(rowContext, supporting: false),
                fontSize: 16,
                height: 22 / 16,
                fontWeight: settingsStyle ? FontWeight.w500 : FontWeight.w400,
              ),
              subtitleTextStyle: Theme.of(context).textTheme.bodyMedium
                  ?.copyWith(
                    color: _copyColor(rowContext, supporting: true),
                    fontSize: settingsStyle ? 16 : null,
                    height: settingsStyle ? 22 / 16 : null,
                  ),
              onTap: null,
              trailing: ExcludeFocus(
                child: VaultToggle(value: value, onChanged: onChanged),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
