import 'native_service.dart';
import 'qr_frame.dart';
import 'qr_frame_source.dart';
import 'shared_spend_service.dart';

/// Reads one matrix from an already admitted native response display.
///
/// The request controller owns native cancellation and hidden acknowledgement.
/// This source tracks at most two issued module buffers while callers own and
/// close each returned frame, never a response list.
final class SharedResponseFrameSource implements QrFrameSource {
  SharedResponseFrameSource({required this.service, required this.response});

  final SharedSpendService service;
  final SharedSpendResponse response;
  final List<QrFrame> _issued = [];
  bool _closed = false;
  bool _loading = false;

  @override
  int get frameCount => response.frameCount;

  @override
  bool get isClosed => _closed;

  @override
  Future<QrFrame> load(int index) async {
    if (_closed) throw const NativeFailure('response_closed');
    if (index < 0 || index >= frameCount) {
      throw const NativeFailure('invalid_qr_frame_index');
    }
    _issued.removeWhere((frame) => frame.isClosed);
    if (_issued.length >= 2) {
      throw const NativeFailure('response_frame_busy');
    }
    if (_loading) throw const NativeFailure('response_frame_busy');
    _loading = true;
    try {
      final result = await service.responseFrame(response.id, response, index);
      if (_closed) {
        result.close();
        throw const NativeFailure('response_closed');
      }
      if (result.id != response.id ||
          result.displayId != response.displayId ||
          result.index != index ||
          result.count != response.frameCount) {
        result.close();
        throw const NativeFailure('invalid_shared_spend_frame');
      }
      _issued.removeWhere((frame) => frame.isClosed);
      _issued.add(result.frame);
      return result.frame;
    } on NativeFailure {
      close();
      rethrow;
    } catch (_) {
      close();
      throw const NativeFailure('response_frame_unavailable');
    } finally {
      _loading = false;
    }
  }

  /// Erases the owned module buffer; native display retirement stays with its
  /// controller. A frame returned after this point is erased without exposure.
  void close() {
    _closed = true;
    for (final frame in _issued) {
      frame.close();
    }
    _issued.clear();
  }
}
