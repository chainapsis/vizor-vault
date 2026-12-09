import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'keyboard_dismiss_dock.dart';
import 'keyboard_inset_motion.dart';
import 'secret_text_field.dart';

/// OS geometry drives the viewport. Flutter owns the shared dismiss dock.
class VaultKeyboardToolbar extends StatefulWidget {
  const VaultKeyboardToolbar({required this.child, super.key});
  final Widget child;

  @override
  State<VaultKeyboardToolbar> createState() => _VaultKeyboardToolbarState();
}

class _VaultKeyboardToolbarState extends State<VaultKeyboardToolbar>
    with WidgetsBindingObserver {
  static const _channel = MethodChannel(
    'com.keplr.vizor.vault/keyboard_toolbar',
  );
  late final bool _usesDismiss;
  late final bool _usesGeometry;
  KeyboardInsetMotion? _motion;
  bool _active = true;
  bool _updateScheduled = false;
  bool _inputFocused = false;
  bool _dismissing = false;
  bool _dismissPresented = false;
  double _settledInset = 0;
  Size? _settledWindowSize, _motionWindowSize;

  @override
  void initState() {
    super.initState();
    _usesDismiss = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
    _usesGeometry =
        !kIsWeb &&
        const {
          TargetPlatform.iOS,
          TargetPlatform.android,
        }.contains(defaultTargetPlatform);
    if (!_usesGeometry) return;
    _active =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    if (_usesDismiss) FocusManager.instance.addListener(_focusChanged);
    _channel.setMethodCallHandler((call) async {
      if (!mounted || call.method != 'keyboardFrame') return;
      final fields = call.arguments;
      if (fields is! Map ||
          fields.length != 2 ||
          !fields.keys.every(const {'startInset', 'endInset'}.contains)) {
        return;
      }
      final start = fields['startInset'], end = fields['endInset'];
      if (start is! double ||
          end is! double ||
          !start.isFinite ||
          !end.isFinite ||
          start < 0 ||
          end < 0) {
        return;
      }
      setState(() {
        final view = View.of(context);
        _motionWindowSize = view.physicalSize / view.devicePixelRatio;
        _motion = KeyboardInsetMotion.retarget(
          endInset: end,
          previous: _motion,
          currentInset: MediaQuery.viewInsetsOf(context).bottom,
        );
      });
    });
    unawaited(_channel.invokeMethod<void>('attachKeyboardFrame'));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() => _active = state == AppLifecycleState.resumed);
    if (_usesDismiss) _focusChanged();
  }

  void _focusChanged() {
    if (_updateScheduled) return;
    _updateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateScheduled = false;
      if (!mounted) return;
      final context = FocusManager.instance.primaryFocus?.context;
      final editable = context?.mounted == true
          ? context!.findAncestorStateOfType<EditableTextState>()?.widget
          : null;
      final password = context?.mounted == true
          ? context!.findAncestorWidgetOfExactType<VaultSecretTextField>()
          : null;
      final inputFocused = password?.enabled == true
          ? password!.showKeyboardDismissAction
          : editable != null &&
                !editable.readOnly &&
                editable.keyboardType != TextInputType.none;
      final dismissing =
          inputFocused || password?.showKeyboardDismissAction == false
          ? false
          : _dismissing;
      if (_inputFocused != inputFocused || _dismissing != dismissing) {
        setState(() {
          _inputFocused = inputFocused;
          _dismissing = dismissing;
        });
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    if (_usesGeometry) {
      WidgetsBinding.instance.removeObserver(this);
      if (_usesDismiss) FocusManager.instance.removeListener(_focusChanged);
      _channel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_usesDismiss) _focusChanged();
    final media = MediaQuery.of(context);
    final inset = media.viewInsets.bottom;
    // Window metrics and keyboard notifications can arrive in either order.
    // An old window's settled endpoint must not restore the cleared floor.
    if (_settledWindowSize != media.size) {
      _settledInset = 0;
      _settledWindowSize = media.size;
    }
    final settled =
        _motion != null &&
        _motion!.endInset > 0 &&
        (inset - _motion!.endInset).abs() < .5 &&
        _motion!.progressAt(inset) >= .999;
    // Accessory rows may resize during an ordinary field transfer. A settled
    // control stays in place until focus exits or the keyboard starts closing.
    if (!_active || inset <= 0) _dismissing = false;
    if (!_active ||
        (!_inputFocused && !_dismissing) ||
        inset <= 0 ||
        _motion?.endInset == 0) {
      _dismissPresented = false;
      _settledInset = 0;
    } else if (settled && _motionWindowSize == media.size) {
      _dismissPresented = true;
      _settledInset = math.max(_settledInset, inset);
    }
    // A field transfer can briefly report a shorter accessory row while the
    // visible keyboard stays open. Keep the settled viewport until closing;
    // sample only endpoints so animation overshoot cannot become the floor.
    final viewportInset = _usesDismiss ? math.max(inset, _settledInset) : inset;
    final keyboardProgress = _motionWindowSize == media.size
        ? _motion?.progressAt(inset) ?? 0.0
        : 0.0;
    final eligible = _usesDismiss && _active && (_inputFocused || _dismissing);
    return KeyboardDismissScope(
      progress: eligible ? (_dismissPresented ? 1.0 : keyboardProgress) : 0.0,
      enabled: eligible && _inputFocused && !_dismissing && _dismissPresented,
      onDismiss: () {
        setState(() => _dismissing = true);
        FocusManager.instance.primaryFocus?.unfocus();
      },
      child: KeyboardInsetScope(
        targetInset: _motion?.endInset ?? 0,
        shownInset: _motion?.shownInset ?? 0,
        progress: _motion?.progressAt(inset) ?? 0,
        child: MediaQuery(
          data: media.copyWith(
            viewInsets: media.viewInsets.copyWith(bottom: viewportInset),
          ),
          child: widget.child,
        ),
      ),
    );
  }
}
