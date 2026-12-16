part of 'qr_camera.dart';

/// Ephemeral control state for one mounted native camera; never a preference.
class QrCameraTorchController extends ChangeNotifier {
  Object? _owner;
  Future<void> Function(bool)? _write;
  bool _available = false, _enabled = false, _busy = false;
  bool _disposed = false, _notificationPending = false;
  bool get available => _available;
  bool get enabled => _enabled;
  bool get busy => _busy;

  void _notify() {
    if (_disposed) return;
    if (WidgetsBinding.instance.schedulerPhase ==
        SchedulerPhase.persistentCallbacks) {
      if (_notificationPending) return;
      _notificationPending = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        _notificationPending = false;
        if (!_disposed) notifyListeners();
      });
    } else {
      notifyListeners();
    }
  }

  void _attach(Object owner, Future<void> Function(bool) write) {
    if (_disposed) return;
    _owner = owner;
    _write = write;
    _available = _enabled = _busy = false;
    _notify();
  }

  void _observe(Object owner, bool available, bool enabled) {
    if (_disposed || !identical(_owner, owner)) return;
    _available = available;
    _enabled = enabled;
    _notify();
  }

  void _detach(Object owner) {
    if (!identical(_owner, owner)) return;
    _owner = null;
    _write = null;
    _available = _enabled = _busy = false;
    _notify();
  }

  Future<void> toggle() async {
    final write = _write;
    if (_disposed || !_available || _busy || write == null) return;
    final owner = _owner;
    _busy = true;
    _notify();
    try {
      await write(!_enabled);
    } catch (_) {
      // Hardware rejection does not become a QR/decode failure. Only native
      // torch-state events change the selected state.
    } finally {
      if (!_disposed && identical(_owner, owner)) {
        _busy = false;
        _notify();
      }
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _owner = null;
    _write = null;
    super.dispose();
  }
}

class QrCameraTorchHost extends StatefulWidget {
  const QrCameraTorchHost({super.key, required this.builder});
  final Widget Function(BuildContext, QrCameraTorchController) builder;
  @override
  State<QrCameraTorchHost> createState() => _QrCameraTorchHostState();
}

class _QrCameraTorchHostState extends State<QrCameraTorchHost> {
  final controller = QrCameraTorchController();
  @override
  Widget build(BuildContext context) => _QrCameraTorchScope(
    controller: controller,
    child: widget.builder(context, controller),
  );
  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }
}

class _QrCameraTorchScope extends InheritedWidget {
  const _QrCameraTorchScope({required this.controller, required super.child});
  final QrCameraTorchController controller;
  @override
  bool updateShouldNotify(_QrCameraTorchScope oldWidget) =>
      controller != oldWidget.controller;
}
