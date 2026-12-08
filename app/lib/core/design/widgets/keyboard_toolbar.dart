import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'secret_text_field.dart';
import 'keyboard_inset_motion.dart';

/// Publishes focus and keyboard geometry only. Native owns the dismiss control;
/// Flutter alone dismisses its input connection without submitting the draft.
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
  late final bool _usesNative;
  late final bool _usesGeometry;
  KeyboardInsetMotion? _motion;
  bool _active = true;
  bool _updateScheduled = false;
  bool _inputFocused = false;
  bool _hideAccessories = false;
  FocusNode? _accessoryFocus;
  bool? _nativeVisible, _nativeDark, _nativeHideAccessories;
  Rect? _nativeControlRect;

  @override
  void initState() {
    super.initState();
    _usesNative = !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;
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
    if (_usesNative) FocusManager.instance.addListener(_focusChanged);
    _channel.setMethodCallHandler((call) async {
      if (!mounted) return;
      if (call.method == 'keyboardFrame') {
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
        setState(
          () => _motion = KeyboardInsetMotion.retarget(
            endInset: end,
            previous: _motion,
            currentInset: MediaQuery.viewInsetsOf(context).bottom,
          ),
        );
      } else if (_usesNative && call.method == 'dismiss') {
        _dismissInput();
      } else if (_usesNative && call.method == 'visibility') {
        final fields = call.arguments;
        Rect? rect;
        if (fields is Map && fields.length == 5 && fields['visible'] == true) {
          final coordinates = [
            for (final key in ['left', 'top', 'width', 'height']) fields[key],
          ];
          if (coordinates.every((value) => value is num && value.isFinite)) {
            final values = coordinates.cast<num>();
            if (values[0] >= 0 &&
                values[1] >= 0 &&
                values[2] == 48 &&
                values[3] == 48) {
              rect = Rect.fromLTWH(
                values[0].toDouble(),
                values[1].toDouble(),
                values[2].toDouble(),
                values[3].toDouble(),
              );
            }
          }
        }
        setState(() => _nativeControlRect = rect);
      }
    });
    unawaited(_channel.invokeMethod<void>('attachKeyboardFrame'));
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    setState(() {
      _active = state == AppLifecycleState.resumed;
      _nativeControlRect = null;
      if (_active) _nativeVisible = null;
    });
    if (_usesNative) _focusChanged();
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
      final hideAccessories =
          password?.enabled == true && !password!.showKeyboardDismissAction;
      final accessoryFocus = hideAccessories
          ? FocusManager.instance.primaryFocus
          : null;
      final focusChanged = !identical(_accessoryFocus, accessoryFocus);
      final inputFocused =
          !hideAccessories &&
          (password?.enabled == true ||
              (editable != null &&
                  !editable.readOnly &&
                  editable.keyboardType != TextInputType.none));
      if (_inputFocused != inputFocused ||
          _hideAccessories != hideAccessories ||
          focusChanged) {
        setState(() {
          _inputFocused = inputFocused;
          _hideAccessories = hideAccessories;
          _accessoryFocus = accessoryFocus;
          if (focusChanged && hideAccessories) _nativeHideAccessories = null;
        });
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    if (_usesGeometry) {
      WidgetsBinding.instance.removeObserver(this);
      if (_usesNative) {
        FocusManager.instance.removeListener(_focusChanged);
        _update(visible: false, dark: false, hideAccessories: false);
      }
      _channel.setMethodCallHandler(null);
    }
    super.dispose();
  }

  void _update({
    required bool visible,
    required bool dark,
    required bool hideAccessories,
  }) {
    unawaited(
      _channel.invokeMethod<void>('update', {
        'visible': visible,
        'dark': dark,
        'hideAccessories': hideAccessories,
      }),
    );
  }

  void _dismissInput() {
    setState(() => _nativeControlRect = null);
    FocusManager.instance.primaryFocus?.unfocus();
  }

  @override
  Widget build(BuildContext context) {
    final body = KeyboardInsetScope(
      shownInset: _motion?.shownInset ?? 0,
      progress:
          _motion?.progressAt(MediaQuery.viewInsetsOf(context).bottom) ?? 0,
      child: widget.child,
    );
    if (!_usesNative) return body;
    _focusChanged();
    final inset = MediaQuery.viewInsetsOf(context).bottom;
    final settled =
        _motion != null &&
        _motion!.endInset > 0 &&
        (inset - _motion!.endInset).abs() < .5 &&
        _motion!.progressAt(inset) >= .999;
    final visible = _active && _inputFocused && settled;
    final hideAccessories = _active && _hideAccessories;
    final dark = Theme.of(context).brightness == Brightness.dark;
    if (_nativeVisible != visible ||
        _nativeDark != dark ||
        _nativeHideAccessories != hideAccessories) {
      _nativeVisible = visible;
      _nativeDark = dark;
      _nativeHideAccessories = hideAccessories;
      _update(visible: visible, dark: dark, hideAccessories: hideAccessories);
    }
    final rect = _nativeControlRect;
    final size = MediaQuery.sizeOf(context);
    final accessibleControl =
        visible &&
        rect != null &&
        rect.right <= size.width &&
        rect.bottom <= size.height;
    return Stack(
      fit: StackFit.expand,
      children: [
        body,
        if (accessibleControl)
          Positioned.fromRect(
            rect: rect,
            child: ExcludeFocus(
              child: Semantics(
                container: true,
                identifier: 'vault.keyboard.dismiss',
                label: 'Done',
                button: true,
                onTap: _dismissInput,
                child: const SizedBox.expand(),
              ),
            ),
          ),
      ],
    );
  }
}
