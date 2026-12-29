import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:vizor_vault/core/native/privacy_event_client.dart';
import 'package:vizor_vault/core/qr/qr_frame.dart';
import 'package:vizor_vault/core/native/session_state.dart';
import 'package:vizor_vault/core/wallet/wallet_context.dart';
import 'package:vizor_vault/core/wallet/wallet_display_identity.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/qr/response_limits.dart';

typedef Reply = Map<String, dynamic>;

const maxFrameBytes = 1568;

class DeviceFailure implements Exception {
  const DeviceFailure({this.pinRefused = false});
  final bool pinRefused;
}

/// The private pipe is serialized. A truncated, oversized, stale or unexpected
/// reply ends the session, including any pending review. No command is retried.
class Device {
  Device._(this._process) : _reader = StreamIterator(_process.stdout) {
    unawaited(_process.stderr.drain<void>());
    unawaited(_watchExit());
  }

  void Function({bool mismatch})? onReset;

  Future<void> _watchExit() async {
    await _process.exitCode;
    // Drain a terminal refusal first so the caller can show the correct
    // fixed message. An idle helper must never leave a usable review open.
    await _pending;
    invalidate();
  }

  void invalidate({bool mismatch = false}) {
    if (_closed) return;
    unawaited(close());
    onReset?.call(mismatch: mismatch);
  }

  static Future<Device> prepare({String? executable}) async {
    final helper =
        executable ??
        File(
          Platform.resolvedExecutable,
        ).parent.parent.uri.resolve('Helpers/vault-sim').toFilePath();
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
    final facts = reply['identity'] as Reply;
    _profile(facts);
    upgrade = facts['upgrade'] as String;
    final context = WalletContextIdentity.parse({
      'kind': 'base',
      'generation': facts['generation'],
    });
    final revision = facts['revision'] as int;
    if (revision < 1) throw const DeviceFailure();
    state = SessionState(
      revision: revision,
      selection: SessionSelection.open,
      hidden: SessionHidden.none,
      context: context,
      storageFault: false,
      lockFailed: false,
      addition: false,
    );
  }

  final Process _process;
  final StreamIterator<List<int>> _reader;
  late final String commitment, upgrade;
  late String session, savedName;
  late int savedAvatar;
  late WalletDisplayIdentity identity;
  late final SessionState state;
  int _offset = 0;
  List<int> _fragment = const [];
  bool _closed = false;
  bool get closed => _closed;
  Future<void> _pending = Future.value();

  void _profile(Reply facts) {
    final selection = WalletSelectionController.parse(facts['session']);
    final display = WalletDisplayIdentity.fromNative({
      'version': 2,
      'name': facts['name'],
      'avatar': facts['avatar'],
      'shortId': facts['shortId'],
    });
    final avatar = facts['savedAvatar'] as int;
    if (avatar < 0 || avatar > 15) throw const DeviceFailure();
    savedName = facts['savedName'] as String;
    savedAvatar = avatar;
    session = selection;
    identity = display;
  }

  Future<void> updateProfile(String selected, String name, int avatar) async {
    if (selected != session || avatar < 0 || avatar > 15) {
      throw const DeviceFailure();
    }
    final label = utf8.encode(name);
    final fields = Uint8List(9 + label.length);
    try {
      for (var i = 0; i < 8; i++) {
        fields[i] = int.parse(selected.substring(2 * i, 2 * i + 2), radix: 16);
      }
      fields[8] = avatar;
      fields.setRange(9, fields.length, label);
      final reply = await _call(14, 'ready', data: fields);
      final facts = reply['identity'] as Reply;
      if (reply['account_commitment'] != commitment ||
          reply['network'] != 'testnet' ||
          facts['shortId'] != identity.shortId ||
          facts['generation'] != state.context.generation ||
          facts['savedAvatar'] != avatar ||
          facts['savedName'] != name ||
          facts['session'] == selected) {
        throw const DeviceFailure();
      }
      _profile(facts);
    } catch (_) {
      // A save may already have advanced the native selection. Never keep
      // using a stale profile if its receipt is missing or inconsistent.
      invalidate();
      rethrow;
    } finally {
      fields.fillRange(0, fields.length, 0);
      label.fillRange(0, label.length, 0);
    }
  }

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

  Future<Reply> _exchange(Uint8List packet, String expected) async {
    final receive = packet[0] == 10;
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
      if (expected == 'display' && body[0] == 0) {
        return {
          'event': 'display',
          'value': AccountDisplay.fromNative(body, receiveAddress: receive),
        };
      }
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
    Set<String> alternatives = const {},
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
        final result = await _exchange(
          packet,
          expected,
        ).timeout(const Duration(seconds: 30));
        if (result['event'] == expected ||
            alternatives.contains(result['event'])) {
          return result;
        }
        throw DeviceFailure(
          pinRefused: result['status'] == 'InvalidLease' && credential != null,
        );
      } catch (failure) {
        invalidate(mismatch: failure is DeviceFailure && failure.pinRefused);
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
      onReset?.call();
    } finally {
      await close();
    }
  }

  Future<void> beginAccount({required bool includeKeys}) =>
      _call(2, 'credential', data: [includeKeys ? 1 : 0]);
  Future<AccountDisplay> account(Uint8List pin) async =>
      (await _call(11, 'display', credential: pin))['value'] as AccountDisplay;
  Future<AccountDisplay> receive() async =>
      (await _call(10, 'display'))['value'] as AccountDisplay;
  Future<Reply> feed(Uint8List bytes) => _call(
    3,
    'progress',
    alternatives: const {'scan_ready', 'unsupported'},
    data: bytes,
  );
  Future<Reply> hidden() => _call(12, 'reviewed');
  Future<void> discardScan() => _call(13, 'cancelled');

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

  Future<void> reject() => _call(6, 'rejected');
  Future<void> done() => _call(7, 'ready');
  Future<Reply> redisplay() => _call(9, 'response_ready');
}
