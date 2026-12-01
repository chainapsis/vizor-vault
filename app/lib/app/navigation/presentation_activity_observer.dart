import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../../core/native/native_client.dart';
import '../../core/native/presentation_preferences_client.dart';

/// Reports deliberate input without creating or extending a protected owner.
class PresentationActivityObserver extends StatefulWidget {
  const PresentationActivityObserver({
    required this.child,
    this.service = const PlatformPresentationActivityClient(),
    super.key,
  });

  final Widget child;
  final PresentationActivityClient service;

  @override
  State<PresentationActivityObserver> createState() =>
      _PresentationActivityObserverState();
}

class _PresentationActivityObserverState
    extends State<PresentationActivityObserver>
    with WidgetsBindingObserver {
  bool _resumed = false;

  static const _deliberateActions = {
    ui.SemanticsAction.tap,
    ui.SemanticsAction.longPress,
    ui.SemanticsAction.scrollLeft,
    ui.SemanticsAction.scrollRight,
    ui.SemanticsAction.scrollUp,
    ui.SemanticsAction.scrollDown,
    ui.SemanticsAction.increase,
    ui.SemanticsAction.decrease,
    ui.SemanticsAction.moveCursorForwardByCharacter,
    ui.SemanticsAction.moveCursorBackwardByCharacter,
    ui.SemanticsAction.moveCursorForwardByWord,
    ui.SemanticsAction.moveCursorBackwardByWord,
    ui.SemanticsAction.setSelection,
    ui.SemanticsAction.copy,
    ui.SemanticsAction.cut,
    ui.SemanticsAction.paste,
    ui.SemanticsAction.setText,
    ui.SemanticsAction.customAction,
    ui.SemanticsAction.dismiss,
  };

  @override
  void initState() {
    super.initState();
    final binding = WidgetsBinding.instance;
    _resumed = binding.lifecycleState == AppLifecycleState.resumed;
    binding.addObserver(this);
    binding.addSemanticsActionListener(_onSemanticsAction);
    HardwareKeyboard.instance.addHandler(_onKeyEvent);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _resumed = state == AppLifecycleState.resumed;
  }

  void _onSemanticsAction(ui.SemanticsActionEvent event) {
    // Never inspect or forward action arguments, node IDs or private text.
    if (_deliberateActions.contains(event.type)) _noteActivity();
  }

  bool _onKeyEvent(KeyEvent event) {
    if (!event.synthesized) _noteActivity();
    return false;
  }

  void _noteActivity() {
    if (_resumed) unawaited(_notifyActivity());
  }

  Future<void> _notifyActivity() async {
    try {
      await widget.service.noteUserActivity();
    } on NativeFailure {
      // Do not retry or treat this hint as owner authority. Native still caps
      // its grant when the acknowledgment is unavailable.
    }
  }

  @override
  void dispose() {
    final binding = WidgetsBinding.instance;
    binding.removeObserver(this);
    binding.removeSemanticsActionListener(_onSemanticsAction);
    HardwareKeyboard.instance.removeHandler(_onKeyEvent);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Listener(
    behavior: HitTestBehavior.translucent,
    onPointerDown: (_) => _noteActivity(),
    onPointerMove: (event) {
      if (event.down) _noteActivity();
    },
    onPointerUp: (_) => _noteActivity(),
    onPointerSignal: (event) {
      if (event is PointerScrollEvent) _noteActivity();
    },
    onPointerPanZoomStart: (_) => _noteActivity(),
    onPointerPanZoomUpdate: (_) => _noteActivity(),
    child: widget.child,
  );
}
