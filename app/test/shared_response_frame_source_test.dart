import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/shared_response_frame_source.dart';
import 'package:vault/data/shared_spend_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final id = '11' * 32;
  final displayId = '22' * 32;
  final binding = SharedSpendBinding.fromNative({
    'handle': '33' * 32,
    'requestId': '44' * 32,
    'requestDigest': '55' * 32,
    'accountCommitment': '66' * 32,
    'reviewHash': '77' * 32,
    'effectHash': '88' * 32,
    'shieldedSighash': '99' * 32,
  });
  final service = PlatformSharedSpendService();
  Completer<Object?>? heldFrame;
  var frameCalls = 0;

  Map<String, Object> frame(int index) => {
    'version': 1,
    'id': id,
    'displayId': displayId,
    'index': index,
    'count': 2,
    'size': 21,
    'modules': '1' * (21 * 21),
  };

  Future<SharedResponseFrameSource> source() async {
    final response = await service.finish(id, binding);
    return SharedResponseFrameSource(service: service, response: response);
  }

  setUp(() {
    frameCalls = 0;
    heldFrame = null;
    // This scripts the channel boundary only. It does not admit a native
    // signing session, authenticate a key or create a signed transaction.
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'finishSharedSpend') {
        return {
          'version': 1,
          'id': id,
          'phase': 'response',
          'displayId': displayId,
          'frameCount': 2,
          'lifetime': {'kind': 'timed', 'remainingMs': 120000},
        };
      }
      if (call.method == 'sharedSpendResponseFrame') {
        frameCalls++;
        if (heldFrame != null) return heldFrame!.future;
        return frame((call.arguments as Map)['index'] as int);
      }
      throw PlatformException(code: 'unavailable');
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('retains only the latest owned frame and erases on close', () async {
    final response = await source();
    final first = await response.load(0);
    expect(first.isDark(0, 0), isTrue);
    final second = await response.load(1);
    expect(first.isDark(0, 0), isFalse);
    expect(second.isDark(0, 0), isTrue);
    response.close();
    expect(second.isDark(0, 0), isFalse);
    expect(response.isClosed, isTrue);
    expect(frameCalls, 2);
  });

  test(
    'late frame after closure is never returned and cannot reopen source',
    () async {
      final response = await source();
      heldFrame = Completer<Object?>();
      final pending = response.load(0);
      final rejected = expectLater(pending, throwsA(isA<NativeFailure>()));
      response.close();
      heldFrame!.complete(frame(0));
      await rejected;
      await expectLater(response.load(1), throwsA(isA<NativeFailure>()));
      expect(response.isClosed, isTrue);
      expect(frameCalls, 1);
    },
  );

  test('bounds indexes and prevents overlapping frame calls', () async {
    final response = await source();
    await expectLater(response.load(2), throwsA(isA<NativeFailure>()));
    expect(frameCalls, 0);
    heldFrame = Completer<Object?>();
    final pending = response.load(0);
    await expectLater(response.load(1), throwsA(isA<NativeFailure>()));
    heldFrame!.complete(frame(0));
    (await pending).close();
    response.close();
    expect(frameCalls, 1);
  });
}
