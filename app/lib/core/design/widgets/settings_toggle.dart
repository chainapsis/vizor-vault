import 'dart:async';

import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import '../theme/theme.dart';

/// A committed-value toggle: a temporary input fence keeps its idle paint.
class VaultSettingsToggle extends StatefulWidget {
  const VaultSettingsToggle({
    super.key,
    required this.value,
    required this.available,
    required this.onChanged,
    this.changing = false,
  });

  final bool value, available, changing;
  final ValueChanged<bool>? onChanged;

  @override
  State<VaultSettingsToggle> createState() => _VaultSettingsToggleState();
}

class _VaultSettingsToggleState extends State<VaultSettingsToggle> {
  Timer? _progressDelay;
  bool _showProgress = false, _showFocus = false;
  double? _drag;

  bool get _enabled => widget.available && widget.onChanged != null;

  @override
  void initState() {
    super.initState();
    _updateProgress();
  }

  void _updateProgress() {
    _progressDelay?.cancel();
    _showProgress = false;
    if (widget.changing) {
      _progressDelay = Timer(const Duration(milliseconds: 300), () {
        if (mounted) setState(() => _showProgress = true);
      });
    }
  }

  @override
  void didUpdateWidget(VaultSettingsToggle oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!_enabled || oldWidget.value != widget.value) _drag = null;
    if (oldWidget.changing != widget.changing) _updateProgress();
  }

  void _request(bool value) {
    if (_enabled && value != widget.value) widget.onChanged!(value);
  }

  @override
  Widget build(BuildContext context) => Semantics(
    toggled: widget.value,
    enabled: _enabled,
    onTap: _enabled ? () => _request(!widget.value) : null,
    child: ExcludeSemantics(
      child: IgnorePointer(
        ignoring: !_enabled,
        child: FocusableActionDetector(
          enabled: _enabled,
          mouseCursor: _enabled
              ? SystemMouseCursors.click
              : SystemMouseCursors.basic,
          onShowFocusHighlight: (show) {
            if (mounted) setState(() => _showFocus = show);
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
            dragStartBehavior: DragStartBehavior.down,
            onTap: _enabled ? () => _request(!widget.value) : null,
            onHorizontalDragStart: _enabled ? (_) => _drag = 0 : null,
            onHorizontalDragUpdate: _enabled
                ? (details) {
                    if (_drag != null) _drag = _drag! + details.delta.dx;
                  }
                : null,
            onHorizontalDragCancel: _enabled ? () => _drag = null : null,
            onHorizontalDragEnd: _enabled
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
            child: DecoratedBox(
              position: DecorationPosition.foreground,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                border: _showFocus && _enabled
                    ? Border.all(color: context.colors.ink, width: 2)
                    : null,
              ),
              child: Stack(
                alignment: Alignment.center,
                children: [
                  // The platform control paints the committed value only.
                  // This wrapper owns gestures, including directional drag.
                  ExcludeFocus(
                    child: IgnorePointer(
                      child: Switch.adaptive(
                        value: widget.value,
                        activeTrackColor: context.colors.ok,
                        onChanged: widget.available ? (_) {} : null,
                      ),
                    ),
                  ),
                  if (_showProgress)
                    const IgnorePointer(
                      child: SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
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

  @override
  void dispose() {
    _progressDelay?.cancel();
    super.dispose();
  }
}
