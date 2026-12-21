import 'qr_frame.dart';

/// A bounded owner-backed source for private QR matrices.
///
/// Callers own every [QrFrame] returned by [load] and must close it when it is
/// replaced or no longer visible.
abstract class QrFrameSource {
  int get frameCount;

  /// Frames that automatic playback shows after the first [frameCount] before
  /// it starts again. A scanner can use them in place of frames that it missed.
  int get repairFrameCount;

  bool get isClosed;

  /// Loads the frame at a playback [position]. Below [frameCount] it is the
  /// part that its label names; after it, up to [repairFrameCount] more
  /// continue automatic playback.
  Future<QrFrame> load(int position);
}

/// A replacement can re-display the same logical shard with larger modules.
abstract interface class DensityFrameSource implements QrFrameSource {
  int positionAfterChange(QrFrameSource previous, int position);
}
