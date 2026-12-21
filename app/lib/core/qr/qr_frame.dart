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
  bool isDark(int x, int y) {
    final bit = y * size + x;
    return !_closed && (_modules[bit >> 3] & (0x80 >> (bit & 7))) != 0;
  }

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
    final owned = Uint8List((modules.length + 7) >> 3);
    for (var index = 0; index < modules.length; index++) {
      final unit = modules.codeUnitAt(index);
      if (unit != 48 && unit != 49) {
        owned.fillRange(0, owned.length, 0);
        throw const NativeFailure('invalid_qr_frame');
      }
      if (unit == 49) owned[index >> 3] |= 0x80 >> (index & 7);
    }
    return QrFrame._(size, owned);
  }

  /// Takes ownership of one mutable MSB-first working buffer. Callers copy unowned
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
        modules.length != (size * size + 7) >> 3 ||
        (modules.last & 0x7f) != 0) {
      modules.fillRange(0, modules.length, 0);
      throw const NativeFailure('invalid_qr_frame');
    }
    return QrFrame._(size, modules);
  }

  void close() {
    _closed = true;
    _modules.fillRange(0, _modules.length, 0);
  }
}
