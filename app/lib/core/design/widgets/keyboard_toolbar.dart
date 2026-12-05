import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'secret_text_field.dart';

/// Publishes focus and keyboard geometry only. Native owns the dismiss control;
/// Flutter alone dismisses its input connection without submitting the draft.
class VaultKeyboardToolbar extends StatefulWidget {
  const VaultKeyboardToolbar({required this.child, super.key});

  final Widget child;

  /// Fixed action docks leave the floating control's trailing lane clear.
  static double trailingSpaceOf(BuildContext context) =>
      context
              .dependOnInheritedWidgetOfExactType<_KeyboardToolbarVisibility>()
              ?.visible ==
          true
      ? 64
      : 0;

  @override
  State<VaultKeyboardToolbar> createState() => _VaultKeyboardToolbarState();
}

class _VaultKeyboardToolbarState extends State<VaultKeyboardToolbar>
    with WidgetsBindingObserver {
  static const _channel = MethodChannel(
    'com.keplr.vizor.vault/keyboard_toolbar',
  );
  late final bool _usesNative;
  bool _active = true;
  bool _updateScheduled = false;
  bool _inputFocused = false;
  bool? _nativeVisible, _nativeDark;

  @override
  void initState() {
    super.initState();
    _usesNative = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
    if (!_usesNative) return;
    _active =
        WidgetsBinding.instance.lifecycleState == null ||
        WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
    WidgetsBinding.instance.addObserver(this);
    FocusManager.instance.addListener(_focusChanged);
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'dismiss') {
        FocusManager.instance.primaryFocus?.unfocus();
      }
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() {
      _active = state == AppLifecycleState.resumed;
      if (_active) _nativeVisible = null;
    });
    _focusChanged();
  }

  void _focusChanged() {
    if (_updateScheduled) return;
    _updateScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _updateScheduled = false;
      if (!mounted) return;
      // A route replacement can leave primaryFocus pointing at a deactivated
      // element during build. Inspect ancestry only after the tree is finalized.
      final focusContext = FocusManager.instance.primaryFocus?.context;
      final editable = focusContext?.mounted == true
          ? focusContext!.findAncestorStateOfType<EditableTextState>()?.widget
          : null;
      final password = focusContext?.mounted == true
          ? focusContext!.findAncestorWidgetOfExactType<VaultSecretTextField>()
          : null;
      final inputFocused =
          password?.enabled == true ||
          (editable != null &&
              !editable.readOnly &&
              editable.keyboardType != TextInputType.none);
      if (_inputFocused != inputFocused) {
        setState(() => _inputFocused = inputFocused);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    if (_usesNative) {
      WidgetsBinding.instance.removeObserver(this);
      FocusManager.instance.removeListener(_focusChanged);
      _update(visible: false, dark: false);
      _channel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  void _update({required bool visible, required bool dark}) {
    unawaited(
      _channel.invokeMethod<void>('update', {'visible': visible, 'dark': dark}),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!_usesNative) return widget.child;
    _focusChanged();
    final visible =
        _active && _inputFocused && MediaQuery.viewInsetsOf(context).bottom > 0;
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (_nativeVisible != visible || _nativeDark != dark) {
      _nativeVisible = visible;
      _nativeDark = dark;
      _update(visible: visible, dark: dark);
    }
    return _KeyboardToolbarVisibility(visible: visible, child: widget.child);
  }
}

class _KeyboardToolbarVisibility extends InheritedWidget {
  const _KeyboardToolbarVisibility({
    required this.visible,
    required super.child,
  });
  final bool visible;

  @override
  bool updateShouldNotify(_KeyboardToolbarVisibility oldWidget) =>
      visible != oldWidget.visible;
}
