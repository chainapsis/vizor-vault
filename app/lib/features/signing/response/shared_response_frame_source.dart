import 'dart:async';

import '../../../core/native/native_client.dart';
import '../../../core/qr/qr_frame.dart';
import '../../../core/qr/qr_frame_source.dart';
import '../native/signing_round_client.dart';

/// Reads one matrix from an already admitted native response display.
///
/// The request controller owns native cancellation and hidden acknowledgement.
/// This source tracks at most two issued module buffers while callers own and
/// close each returned frame, never a response list.
final class SharedResponseFrameSource implements DensityFrameSource {
  SharedResponseFrameSource({required this.service, required this.response})
    : _density = 0,
      _frameOffset = 0,
      _previousLoad = null;

  SharedResponseFrameSource._(
    this.service,
    this.response,
    this._density,
    this._frameOffset,
    this._previousLoad,
  );

  final SigningRoundClient service;
  final SharedSpendResponse response;
  final int _density;
  final int _frameOffset;
  final Future<void>? _previousLoad;
  final List<QrFrame> _issued = [];
  bool _closed = false;
  Completer<void>? _loading;
  bool _covered = false;
  int _coverGeneration = 0;
  int _loadGeneration = 0;

  // The covered screen removes the player. Its replacement can mount before
  // the original native read drains, but must never overlap that read.
  void cover() {
    _covered = true;
    _coverGeneration++;
    _eraseFrames();
  }

  void resume() => _covered = false;

  bool get canAdvanceDensity =>
      !_covered &&
      !_closed &&
      _density < 1 &&
      _density < response.coarserFrameCounts.length;

  /// Keeps the display owner, but retires this player's matrices.
  SharedResponseFrameSource? advanceDensity() {
    if (!canAdvanceDensity) return null;
    close();
    return SharedResponseFrameSource._(
      service,
      response,
      _density + 1,
      response.primarySlots,
      _loading?.future ?? _previousLoad,
    );
  }

  @override
  int get frameCount => _density == 0
      ? response.frameCount
      : response.coarserFrameCounts[_density - 1];

  @override
  int get repairFrameCount =>
      _density == 0 ? response.repairFrameCount : frameCount;

  @override
  int positionAfterChange(QrFrameSource previous, int position) {
    if (previous is! SharedResponseFrameSource ||
        !identical(response, previous.response) ||
        previous._density != 0 ||
        _density != 1) {
      return 0;
    }
    return 2 * position;
  }

  @override
  bool get isClosed => _closed;

  @override
  Future<QrFrame> load(int position) async {
    if (_closed) throw const NativeFailure('response_closed');
    if (_covered) throw const NativeFailure('inactive');
    if (position < 0 || position >= frameCount + repairFrameCount) {
      throw const NativeFailure('invalid_qr_frame_index');
    }
    final generation = _coverGeneration;
    if (_loading case final pending? when _loadGeneration != generation) {
      await pending.future;
      if (_closed) throw const NativeFailure('response_closed');
      if (generation != _coverGeneration) throw const NativeFailure('inactive');
    }
    _issued.removeWhere((frame) => frame.isClosed);
    if (_issued.length >= 2) {
      throw const NativeFailure('response_frame_busy');
    }
    if (_loading != null) throw const NativeFailure('response_frame_busy');
    _loadGeneration = generation;
    final load = _loading = Completer<void>();
    final slot = _frameOffset + position;
    try {
      if (_previousLoad case final previous?) await previous;
      if (_closed) throw const NativeFailure('response_closed');
      if (generation != _coverGeneration) throw const NativeFailure('inactive');
      final result = await service.responseFrame(response.id, response, slot);
      if (_closed) {
        result.close();
        throw const NativeFailure('response_closed');
      }
      if (result.id != response.id ||
          result.displayId != response.displayId ||
          result.index != slot ||
          result.count != frameCount) {
        result.close();
        throw const NativeFailure('invalid_shared_spend_frame');
      }
      if (generation != _coverGeneration) {
        result.close();
        throw const NativeFailure('inactive');
      }
      _issued.removeWhere((frame) => frame.isClosed);
      _issued.add(result.frame);
      return result.frame;
    } on NativeFailure catch (failure) {
      if (failure.code != 'inactive') close();
      rethrow;
    } catch (_) {
      close();
      throw const NativeFailure('response_frame_unavailable');
    } finally {
      _loading = null;
      load.complete();
    }
  }

  /// Erases the owned module buffer; native display retirement stays with its
  /// controller. A frame returned after this point is erased without exposure.
  void close() {
    _closed = true;
    _eraseFrames();
  }

  void _eraseFrames() {
    for (final frame in _issued) {
      frame.close();
    }
    _issued.clear();
  }
}
