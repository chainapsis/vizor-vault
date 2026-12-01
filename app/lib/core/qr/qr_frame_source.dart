import 'qr_frame.dart';

/// A bounded owner-backed source for private QR matrices.
///
/// Callers own every [QrFrame] returned by [load] and must close it when it is
/// replaced or no longer visible.
abstract class QrFrameSource {
  int get frameCount;

  bool get isClosed;

  Future<QrFrame> load(int index);
}
