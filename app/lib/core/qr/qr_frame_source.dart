import 'qr_frame.dart';

/// A bounded owner-backed source for private QR matrices.
///
/// Callers own every [QrFrame] returned by [load] and must close it when it is
/// replaced or no longer visible.
abstract class QrFrameSource {
  int get frameCount;

  /// Whether each frame has a repair frame, which a scanner can use in place of
  /// one that it missed.
  bool get hasRepairFrames;

  bool get isClosed;

  Future<QrFrame> load(int index, {bool repair = false});
}
