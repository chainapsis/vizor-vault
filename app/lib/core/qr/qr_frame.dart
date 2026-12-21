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

  static int byteLength(int size) {
    if (size < 21 || size > ResponseLimits.maximumSide || size % 4 != 1) {
      throw const NativeFailure('invalid_qr_frame');
    }
    return (size * size + 7) >> 3;
  }

  /// Takes ownership of one mutable MSB-first working buffer. Callers copy unowned
  /// platform codec views before entry. Close erases this owned buffer, not
  /// platform codec copies.
  factory QrFrame.fromNativeBytes(Object? size, Object? modules) {
    if (modules is! Uint8List) {
      throw const NativeFailure('invalid_qr_frame');
    }
    try {
      if (size is! int ||
          modules.length != byteLength(size) ||
          (modules.last & 0x7f) != 0) {
        throw const NativeFailure('invalid_qr_frame');
      }
    } catch (_) {
      modules.fillRange(0, modules.length, 0);
      rethrow;
    }
    return QrFrame._(size, modules);
  }

  void close() {
    _closed = true;
    _modules.fillRange(0, _modules.length, 0);
  }
}
