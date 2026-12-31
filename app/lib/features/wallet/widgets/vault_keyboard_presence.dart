import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

import '../../../app/app_privacy_host.dart';
import '../../../app/privacy_cover_controller.dart';
import '../../../core/design/theme/design_tokens.dart' show VaultMotion;
import '../../../core/design/widgets/vault_sheet.dart';
import '../../settings/state/vault_keyboard_preference.dart';
import 'vault_keyboard.dart';

/// Input surface mode for the shared zero-retention Vault keyboard.
enum VaultKeyboardMode {
  /// Full 3-page ASCII keyboard for passwords and passphrase accounts.
  full,

  /// Lowercase a-z BIP-39 recovery word keyboard with docked autocomplete chips.
  bip39Word,
}

/// Platform-matched keyboard motion.
///
/// iOS uses a critically damped spring (ratio 1.0, k=330) reaching ~79% travel
/// at ~160ms with zero overshoot and settling smoothly around ~450ms.
/// Android matches Material 3 WindowInsetsAnimation IME motion (250ms).
abstract final class VaultKeyboardMotion {
  static final SpringDescription iosSpring = SpringDescription.withDampingRatio(
    mass: 1.0,
    stiffness: 330.0,
    ratio: 1.0,
  );
  static const Tolerance iosTolerance = Tolerance(
    distance: 1e-3,
    velocity: 1e-2,
  );
  static const Duration androidDuration = Duration(milliseconds: 250);
  static const Curve androidCurve = Cubic(.05, .7, .1, 1);

  static bool get isApple => defaultTargetPlatform == TargetPlatform.iOS;
}

/// What the mounted form lends the keyboard. Nothing typed is kept here.
final class VaultKeyboardClient {
  const VaultKeyboardClient({
    this.mode = VaultKeyboardMode.full,
    this.allowSpace = false,
    this.signing = false,
    this.onPointerDown,
    required this.onKey,
    required this.onDelete,
    required this.onSystemKeyboard,
    this.onDismiss,
    this.onSubmit,
    this.submitLabel,
    this.submitHighlighted = false,
    this.suggestions = const [],
    this.onSuggestion,
  });

  final VaultKeyboardMode mode;
  final bool allowSpace;
  final bool signing;
  final VoidCallback? onPointerDown;
  final ValueChanged<int> onKey;
  final VoidCallback onDelete;
  final VoidCallback onSystemKeyboard;
  final VoidCallback? onDismiss;
  final VoidCallback? onSubmit;
  final String? submitLabel;
  final bool submitHighlighted;

  /// Public BIP-39 dictionary indices lent for the current frame only.
  final List<int> suggestions;
  final void Function(int slot, int index)? onSuggestion;
}

/// Presentation only: one keyboard position shared by the panel and every
/// secret input surface. Stores zero typed characters.
final class VaultKeyboardPresence extends ChangeNotifier {
  VaultKeyboardPresence(TickerProvider vsync)
    : _position = AnimationController(vsync: vsync) {
    _position.addStatusListener(_handleStatus);
  }

  void _handleStatus(AnimationStatus status) {
    if (_disposed) return;
    if (status == AnimationStatus.completed ||
        status == AnimationStatus.dismissed) {
      // SpringSimulation stops once within tolerance; snap the sub-pixel tail
      // so resting layout and close-completion listeners see exact 0 / 1.
      if (_position.value != _target) {
        _position.value = _target;
      }
      if (!open && _target == 0) {
        _closing = false;
        _route = null;
      }
    }
  }

  final AnimationController _position;
  Object? _owner;
  Route<dynamic>? _route;
  VaultKeyboardClient? _client;
  VaultKeyboardMode _mode = VaultKeyboardMode.full;
  bool _allowSpace = false;
  bool _signing = false;
  double _target = 0;
  bool _closing = false;
  bool _disposed = false;

  /// The panel and the fields count as one input area for outside taps.
  static const tapGroup = #vaultKeyboardInput;

  /// 0 is off screen and 1 is fully open.
  Animation<double> get position => _position;
  bool get open => _client != null;
  bool get closing => _closing;
  bool get routeCurrent => _route?.isCurrent ?? true;
  VaultKeyboardMode get mode => _mode;
  bool get allowSpace => _allowSpace;
  bool get signing => _signing;
  String? get submitLabel => _client?.submitLabel;
  bool get submitHighlighted => _client?.submitHighlighted ?? false;
  bool get canDismiss => _client?.onDismiss != null;
  List<int> get suggestions => _client?.suggestions ?? const [];

  /// Identifies the prompt whose page and Shift state the panel shows.
  Object? get owner => _owner;

  void pointerDown() => _client?.onPointerDown?.call();
  void key(int code) => _client?.onKey(code);
  void delete() => _client?.onDelete();
  void useSystemKeyboard() => _client?.onSystemKeyboard();
  void dismiss() => _client?.onDismiss?.call();
  void submit() => _client?.onSubmit?.call();
  void chooseSuggestion(int slot, int index) =>
      _client?.onSuggestion?.call(slot, index);

  void show(
    Object owner,
    VaultKeyboardClient client, {
    required bool move,
    Route<dynamic>? route,
  }) {
    if (_disposed) return;
    final previous = _client;
    final changed =
        !identical(_owner, owner) ||
        !identical(_route, route) ||
        previous == null ||
        previous.mode != client.mode ||
        previous.allowSpace != client.allowSpace ||
        previous.signing != client.signing ||
        previous.submitLabel != client.submitLabel ||
        previous.submitHighlighted != client.submitHighlighted ||
        (previous.onDismiss != null) != (client.onDismiss != null) ||
        !listEquals(previous.suggestions, client.suggestions);
    _owner = owner;
    _route = route;
    _client = client;
    _mode = client.mode;
    _allowSpace = client.allowSpace;
    _signing = client.signing;
    _closing = false;
    if (changed) _notify();
    _moveTo(1, move: move);
  }

  /// Only the prompt that opened the keyboard may close it.
  void hide(Object owner, {required bool move}) {
    if (_disposed || !identical(_owner, owner)) return;
    if (_client == null &&
        (move ||
            (!_closing && !_position.isAnimating && _position.value == 0))) {
      return;
    }
    _client = null;
    if (!move) _route = null;
    _closing = move && _position.value > 0;
    _moveTo(0, move: move);
    _notify();
  }

  /// Concealment, inactivity and Reduce Motion end any travel at once.
  void settle() {
    final wasClosing = _closing;
    _closing = false;
    if (!open) _route = null;
    if (!_disposed && _position.isAnimating) {
      _jump();
      _notify();
    } else if (wasClosing) {
      _notify();
    }
  }

  void _moveTo(double target, {required bool move}) {
    final retarget = target != _target;
    _target = target;
    if (!move) {
      _closing = false;
      _jump();
    } else if (retarget) {
      if (VaultKeyboardMotion.isApple) {
        _position.animateWith(
          SpringSimulation(
            VaultKeyboardMotion.iosSpring,
            _position.value,
            target,
            _position.velocity,
            tolerance: VaultKeyboardMotion.iosTolerance,
          ),
        );
      } else {
        _position.animateTo(
          target,
          duration: VaultKeyboardMotion.androidDuration,
          curve: VaultKeyboardMotion.androidCurve,
        );
      }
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
      _position.stop();
      SchedulerBinding.instance.addPostFrameCallback((_) => _jump());
      SchedulerBinding.instance.ensureVisualUpdate();
      return;
    }
    _position.value = _target;
  }

  // A form can release the keyboard while the tree is locked for disposal.
  void _notify() {
    if (_disposed) return;
    if (SchedulerBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (!_disposed) notifyListeners();
      });
      SchedulerBinding.instance.ensureVisualUpdate();
      return;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _client = null;
    _route = null;
    _closing = false;
    _position.dispose();
    super.dispose();
  }
}

class VaultKeyboardScope extends InheritedWidget {
  const VaultKeyboardScope({
    super.key,
    required this.presence,
    this.preference,
    required super.child,
  });

  final VaultKeyboardPresence presence;
  final VaultKeyboardPreference? preference;

  static VaultKeyboardPresence of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<VaultKeyboardScope>()!.presence;

  static VaultKeyboardPresence? maybeOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<VaultKeyboardScope>()?.presence;

  static VaultKeyboardPreference? preferenceOf(BuildContext context) =>
      context.getInheritedWidgetOfExactType<VaultKeyboardScope>()?.preference;

  @override
  bool updateShouldNotify(VaultKeyboardScope oldWidget) =>
      !identical(presence, oldWidget.presence) ||
      !identical(preference, oldWidget.preference);
}

/// Hoisted single keyboard host inside [AppPrivacyHost], shared by
/// CredentialRoutePresenter, PassphraseAccountScreen, and RecoveryInputScreen.
class VaultKeyboardHost extends StatefulWidget {
  const VaultKeyboardHost({super.key, this.preference, required this.child});

  final VaultKeyboardPreference? preference;
  final Widget child;

  @override
  State<VaultKeyboardHost> createState() => _VaultKeyboardHostState();
}

class _VaultKeyboardHostState extends State<VaultKeyboardHost>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _keyboard = VaultKeyboardPresence(this);
  int _sheets = 0;

  void _trackSheet(Future<void> completed) {
    setState(() => _sheets++);
    completed.whenComplete(() {
      if (mounted) setState(() => _sheets--);
    });
  }

  PrivacyCoverController? _privacy;

  bool get _active =>
      WidgetsBinding.instance.lifecycleState == null ||
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;

  bool get _covered => _privacy?.covered ?? false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final privacy = AppPrivacyScope.maybeOf(context);
    if (!identical(privacy, _privacy)) {
      _privacy?.removeListener(_privacyChanged);
      _privacy = privacy;
      _privacy?.addListener(_privacyChanged);
    }
    if (!_active || _covered || VaultMotion.reduced(context)) {
      _scheduleSettle();
    }
  }

  void _privacyChanged() {
    if (_covered) _scheduleSettle();
    if (mounted) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _scheduleSettle();
    if (mounted) setState(() {});
  }

  @override
  void didChangeAccessibilityFeatures() {
    if (mounted && VaultMotion.reduced(context)) _scheduleSettle();
  }

  void _scheduleSettle() {
    WidgetsBinding.instance.addPostFrameCallback((_) => _keyboard.settle());
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _privacy?.removeListener(_privacyChanged);
    _keyboard.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => VaultKeyboardScope(
    presence: _keyboard,
    preference: widget.preference,
    child: Stack(
      fit: StackFit.expand,
      children: [
        VaultSheetActivity(
          visible: _sheets > 0,
          track: _trackSheet,
          child: widget.child,
        ),
        if (_active && !_covered) VaultKeyboardPanel(presence: _keyboard),
      ],
    ),
  );
}
