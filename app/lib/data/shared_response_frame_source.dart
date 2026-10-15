import 'native_service.dart';
import 'qr_frame.dart';
import 'qr_frame_source.dart';
import 'shared_spend_service.dart';

/// Reads one matrix from an already admitted native response display.
///
/// The request controller owns native cancellation and hidden acknowledgement.
/// This source owns only its latest issued module buffer, never a response list.
final class SharedResponseFrameSource implements QrFrameSource {
  SharedResponseFrameSource({
    required SharedSpendService service,
    required SharedSpendResponse response,
  }) : _service = service,
       _response = response;

  final SharedSpendService _service;
  final SharedSpendResponse _response;
  QrFrame? _issued;
  bool _closed = false;
  bool _loading = false;

  @override
  int get frameCount => _response.frameCount;

  @override
  bool get isClosed => _closed;

  @override
  Future<QrFrame> load(int index) async {
    if (_closed) throw const NativeFailure('response_closed');
    if (index < 0 || index >= frameCount) {
      throw const NativeFailure('invalid_qr_frame_index');
    }
    if (_loading) throw const NativeFailure('response_frame_busy');
    _loading = true;
    try {
      final result = await _service.responseFrame(
        _response.id,
        _response,
        index,
      );
      if (_closed) {
        result.close();
        throw const NativeFailure('response_closed');
      }
      _issued?.close();
      _issued = result.frame;
      return result.frame;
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
    _issued?.close();
    _issued = null;
  }
}
