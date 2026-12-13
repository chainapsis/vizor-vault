import 'dart:typed_data';

import '../native/native_client.dart';
import 'response_limits.dart';

/// Owns mutable private QR modules; engine and immutable codec copies are not
/// covered by this buffer's erasure guarantee.
class QrFrame {
  QrFrame._(this.size, this._modules);
  final int size;
  final Uint8List _modules;
  bool _closed = false;
  bool get isClosed => _closed;
  bool isDark(int x, int y) => !_closed && _modules[y * size + x] == 1;

  factory QrFrame.fromNative(Object? value) {
    if (value is! Map ||
        value.length != 2 ||
        !value.containsKey('size') ||
        !value.containsKey('modules')) {
      throw const NativeFailure('invalid_qr_frame');
    }
    final size = value['size'];
    final modules = value['modules'];
    if (size is! int ||
        size < 21 ||
        size > ResponseLimits.maximumSide ||
        size % 4 != 1 ||
        modules is! String ||
        modules.length != size * size) {
      throw const NativeFailure('invalid_qr_frame');
    }
    final owned = Uint8List(modules.length);
    for (var index = 0; index < modules.length; index++) {
      final unit = modules.codeUnitAt(index);
      if (unit != 48 && unit != 49) {
        owned.fillRange(0, owned.length, 0);
        throw const NativeFailure('invalid_qr_frame');
      }
      owned[index] = unit - 48;
    }
    return QrFrame._(size, owned);
  }

  /// Takes ownership of one mutable ASCII working buffer. Callers copy unowned
  /// platform codec views before entry. Close erases this owned buffer, not
  /// platform codec copies.
  factory QrFrame.fromNativeBytes(Object? size, Object? modules) {
    if (modules is! Uint8List) {
      throw const NativeFailure('invalid_qr_frame');
    }
    if (size is! int ||
        size < 21 ||
        size > ResponseLimits.maximumSide ||
        size % 4 != 1 ||
        modules.length != size * size) {
      modules.fillRange(0, modules.length, 0);
      throw const NativeFailure('invalid_qr_frame');
    }
    for (var index = 0; index < modules.length; index++) {
      final unit = modules[index];
      if (unit != 48 && unit != 49) {
        modules.fillRange(0, modules.length, 0);
        throw const NativeFailure('invalid_qr_frame');
      }
      modules[index] = unit - 48;
    }
    return QrFrame._(size, modules);
  }

  void close() {
    _closed = true;
    _modules.fillRange(0, _modules.length, 0);
  }
}
