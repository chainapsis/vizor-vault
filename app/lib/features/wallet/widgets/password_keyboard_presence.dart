import 'package:flutter/foundation.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// Close to each platform's own keyboard, which publishes no shared constant.
abstract final class PasswordKeyboardMotion {
  static const _ios = Duration(milliseconds: 250);
  static const _android = Duration(milliseconds: 285);
  static const _iosCurve = Cubic(.38, .7, .125, 1);
  static const _androidCurve = Cubic(.2, 0, 0, 1);

  static bool get _apple => defaultTargetPlatform == TargetPlatform.iOS;
  static Duration get duration => _apple ? _ios : _android;
  static Curve get curve => _apple ? _iosCurve : _androidCurve;
}

/// What the mounted form lends the keyboard. Nothing typed is kept here.
final class PasswordKeyboardClient {
  const PasswordKeyboardClient({
    required this.signing,
    required this.onKey,
    required this.onDelete,
    required this.onSystemKeyboard,
  });
  final bool signing;
  final ValueChanged<int> onKey;
  final VoidCallback onDelete, onSystemKeyboard;
}

/// Presentation only: one keyboard position shared by the panel and the form.
/// It outlives a replaced form, so a retry or a switch to PIN continues from
/// the current position. Input retirement never waits for it.
final class PasswordKeyboardPresence extends ChangeNotifier {
  PasswordKeyboardPresence(TickerProvider vsync)
    : _position = AnimationController(vsync: vsync);

  final AnimationController _position;
  Object? _owner;
  PasswordKeyboardClient? _client;
  bool _signing = false;
  double _target = 0;
  bool _disposed = false;

  /// The panel and the fields count as one input area for outside taps.
  static const tapGroup = #passwordKeyboardInput;

  /// 0 is off screen and 1 is fully open.
  Animation<double> get position => _position;
  bool get open => _client != null;
  bool get signing => _signing;

  /// Identifies the prompt whose page and Shift state the panel shows.
  Object? get owner => _owner;

  void key(int code) => _client?.onKey(code);
  void delete() => _client?.onDelete();
  void useSystemKeyboard() => _client?.onSystemKeyboard();

  void show(Object owner, PasswordKeyboardClient client, {required bool move}) {
    if (_disposed) return;
    final changed = !identical(_owner, owner) || _client == null;
    _owner = owner;
    _client = client;
    _signing = client.signing;
    if (changed) notifyListeners();
    _moveTo(1, move: move);
  }

  /// Only the prompt that opened the keyboard may close it.
  void hide(Object owner, {required bool move}) {
    if (_disposed || !identical(_owner, owner) || _client == null) return;
    _client = null;
    _moveTo(0, move: move);
    _notifyAfterFrame();
  }

  /// Concealment, inactivity and Reduce Motion end any travel at once.
  void settle() {
    if (!_disposed && _position.isAnimating) _jump();
  }

  void _moveTo(double target, {required bool move}) {
    final retarget = target != _target;
    _target = target;
    if (!move) {
      _jump();
    } else if (retarget) {
      _position.animateTo(
        target,
        duration: PasswordKeyboardMotion.duration,
        curve: PasswordKeyboardMotion.curve,
      );
    }
  }

  /// Setting a position notifies its listeners at once, which a tree that is
  /// building or disposing a form cannot accept.
  void _jump() {
    if (_disposed || !_position.isAnimating && _position.value == _target) {
      return;
    }
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) => _jump());
      return;
    }
    _position.value = _target;
  }

  // A form can release the keyboard while the tree is locked for disposal.
  void _notifyAfterFrame() {
    SchedulerBinding.instance.addPostFrameCallback((_) {
      if (!_disposed) notifyListeners();
    });
    SchedulerBinding.instance.ensureVisualUpdate();
  }

  @override
  void dispose() {
    _disposed = true;
    _client = null;
    _position.dispose();
    super.dispose();
  }
}

class PasswordKeyboardScope extends InheritedWidget {
  const PasswordKeyboardScope({
    super.key,
    required this.presence,
    required super.child,
  });
  final PasswordKeyboardPresence presence;

  static PasswordKeyboardPresence of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<PasswordKeyboardScope>()!.presence;

  @override
  bool updateShouldNotify(PasswordKeyboardScope oldWidget) =>
      !identical(presence, oldWidget.presence);
}
