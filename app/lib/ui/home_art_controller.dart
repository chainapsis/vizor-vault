import 'package:material_ui/material_ui.dart';

import '../data/home_art.dart';
import '../data/home_art_store.dart';

final class HomeArtController extends ChangeNotifier {
  HomeArtController(this._store);

  final HomeArtStore _store;
  HomeArt _value = HomeArt.defaultValue;
  bool _loaded = false, _busy = false, _disposed = false;

  HomeArt get value => _value;
  bool get loaded => _loaded;
  bool get busy => _busy;

  Future<void> load() async {
    if (_disposed || _busy || _loaded) return;
    _busy = true;
    notifyListeners();
    try {
      final value = await _store.read();
      if (_disposed) return;
      _value = value;
      _loaded = true;
    } catch (_) {
      // An unread preference is not an acknowledged default. Allow retry or
      // an explicit replacement through a successfully acknowledged write.
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<bool> select(HomeArt value) async {
    if (_disposed || _busy) return false;
    if (_loaded && _value == value) return true;
    _busy = true;
    notifyListeners();
    try {
      await _store.write(value);
      if (_disposed) return false;
      _value = value;
      _loaded = true;
      return true;
    } catch (_) {
      return false;
    } finally {
      _busy = false;
      if (!_disposed) notifyListeners();
    }
  }

  Future<bool> resetToDefault() => select(HomeArt.defaultValue);

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

class HomeArtScope extends InheritedNotifier<HomeArtController> {
  const HomeArtScope({
    super.key,
    required HomeArtController controller,
    required super.child,
  }) : super(notifier: controller);

  static HomeArtController? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HomeArtScope>()?.notifier;
}
