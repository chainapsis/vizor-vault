import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/core/qr/qr_frame.dart';
import 'package:vizor_vault/core/qr/response_limits.dart';

typedef Reply = Map<String, dynamic>;

const maxFrameBytes = 1568;

// Only fixed local messages cross the failure boundary.
class DeviceFailure implements Exception {
  const DeviceFailure([
    this.message = 'The test vault closed. Unlock it again.',
  ]);
  final String message;
}

/// The private pipe is serialized. A truncated, oversized, stale or unexpected
/// reply ends the session, including any pending review. No command is retried.
class Device {
  Device._(this._process) : _reader = StreamIterator(_process.stdout) {
    unawaited(_process.stderr.drain<void>());
    unawaited(_watchExit());
  }

  void Function()? onUnexpectedExit;

  Future<void> _watchExit() async {
    await _process.exitCode;
    // Drain a terminal refusal first so the caller can show the correct
    // fixed message. An idle helper must never leave a usable review open.
    await _pending;
    if (!_closed) {
      unawaited(close());
      onUnexpectedExit?.call();
    }
  }

  static Future<Device> prepare({String? executable}) async {
    final helper =
        executable ??
        File(Platform.resolvedExecutable).parent.parent.uri
            .resolve('Helpers/vault-sim')
            .toFilePath();
    final process = await Process.start(
      helper,
      ['gui-device'],
      includeParentEnvironment: false,
      environment: {'TMPDIR': Directory.systemTemp.path},
    );
    final device = Device._(process);
    try {
      await device._call(1, 'credential');
      return device;
    } catch (_) {
      await device.close();
      rethrow;
    }
  }

  Future<void> unlock(Uint8List pin) async {
    final reply = await _call(11, 'ready', credential: pin);
    if (reply['network'] != 'testnet' ||
        !isPrivateOperationId(reply['account_commitment'])) {
      throw const DeviceFailure();
    }
    commitment = reply['account_commitment'] as String;
  }

  final Process _process;
  final StreamIterator<List<int>> _reader;
  late final String commitment;
  int _offset = 0;
  List<int> _fragment = const [];
  bool _closed = false;
  bool get closed => _closed;
  Future<void> _pending = Future.value();

  Future<Uint8List> _read(int length) async {
    final bytes = Uint8List(length);
    var written = 0;
    try {
      while (written < length) {
        if (_offset == _fragment.length) {
          if (!await _reader.moveNext()) throw const DeviceFailure();
          _fragment = _reader.current;
          _offset = 0;
        }
        final n = (length - written).clamp(0, _fragment.length - _offset);
        bytes.setRange(written, written + n, _fragment, _offset);
        _fragment.fillRange(_offset, _offset + n, 0);
        written += n;
        _offset += n;
      }
      return bytes;
    } catch (_) {
      bytes.fillRange(0, bytes.length, 0);
      rethrow;
    }
  }

  Future<Reply> _exchange(Uint8List packet) async {
    try {
      _process.stdin.add(packet);
      await _process.stdin.flush();
    } finally {
      packet.fillRange(0, packet.length, 0);
    }
    final length = ByteData.sublistView(await _read(4)).getUint32(0);
    if (length < 2 || length > 8192 + 2 * ResponseLimits.maximumReviewBytes) {
      throw const DeviceFailure();
    }
    final body = await _read(length);
    try {
      return jsonDecode(utf8.decode(body)) as Reply;
    } finally {
      body.fillRange(0, body.length, 0);
    }
  }

  Future<Reply> _call(
    int op,
    String expected, {
    List<int> data = const [],
    Uint8List? credential,
    String? alternative,
  }) {
    final digits = credential?.length ?? 0;
    if (_closed ||
        (credential != null && digits != 6) ||
        digits + data.length > maxFrameBytes) {
      credential?.fillRange(0, digits, 0);
      throw const DeviceFailure();
    }
    final packet = Uint8List(3 + digits + data.length);
    packet[0] = op;
    ByteData.sublistView(packet).setUint16(1, packet.length - 3);
    if (credential != null) {
      packet.setRange(3, 3 + digits, credential);
      credential.fillRange(0, digits, 0);
    }
    packet.setRange(3 + digits, packet.length, data);
    final next = _pending.then((_) async {
      try {
        if (_closed) throw const DeviceFailure();
        final result = await _exchange(packet)
            .timeout(const Duration(seconds: 30));
        if (result['event'] == expected ||
            (alternative != null && result['event'] == alternative)) {
          return result;
        }
        if (result['status'] == 'InvalidLease' && credential != null) {
          throw const DeviceFailure('PIN refused. Use the public test PIN.');
        }
        if (op == 3) {
          throw DeviceFailure(switch (result['status']) {
            'NetworkMismatch' => 'This request is for another network.',
            'BindingMismatch' => 'This request does not match the test vault.',
            'ResourceLimit' => 'The request exceeds the Vault limits.',
            _ => 'Vault refused this request. Check the Testnet frames.',
          });
        }
        throw const DeviceFailure();
      } catch (failure) {
        unawaited(close());
        if (failure is DeviceFailure) rethrow;
        throw const DeviceFailure();
      } finally {
        packet.fillRange(0, packet.length, 0);
      }
    });
    _pending = next.then<void>((_) {}, onError: (Object _) {});
    return next;
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _process.stdin.close();
    } on IOException {
      // A terminal native refusal closes the pipe first.
    }
    await _reader.cancel();
    await _process.exitCode;
  }

  Future<void> cancel() async {
    if (_closed) return;
    try {
      await _call(8, 'cancelled');
    } finally {
      await close();
    }
  }

  Future<void> beginAccount() => _call(2, 'credential');
  Future<Reply> account(Uint8List pin) =>
      _call(11, 'account_ready', credential: pin);
  Future<Reply> feed(Uint8List bytes) =>
      _call(3, 'progress', alternative: 'reviewed', data: bytes);
  Future<void> beginSigning(String binding) {
    if (!isPrivateOperationId(binding)) throw const DeviceFailure();
    final bytes = Uint8List(32);
    for (var i = 0; i < bytes.length; i++) {
      bytes[i] = int.parse(binding.substring(i * 2, i * 2 + 2), radix: 16);
    }
    return _call(4, 'credential', data: bytes);
  }

  Future<Reply> sign(Uint8List pin) =>
      _call(11, 'response_ready', credential: pin);

  Future<({int side, Uint8List modules})> matrix(
    int density,
    int slot,
    int absolute,
  ) async {
    final frame = await _call(
      5,
      'frame',
      data: [density, slot >> 8, slot & 255],
    );
    final side = frame['side'];
    if (frame['slot'] != absolute || side is! int) throw const DeviceFailure();
    final length = QrFrame.byteLength(side);
    final bytes = base64Decode(frame['modules'] as String);
    if (bytes.length != length) {
      bytes.fillRange(0, bytes.length, 0);
      throw const DeviceFailure();
    }
    return (side: side, modules: bytes);
  }

  Future<Reply> receive() => _call(10, 'address_ready');

  Future<void> reject() => _call(6, 'rejected');
  Future<void> done() => _call(7, 'ready');
  Future<Reply> redisplay() => _call(9, 'response_ready');
}
