import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/shared_response_frame_source.dart';
import 'package:vault/data/shared_spend_service.dart';

final class _FailingFrameService implements SharedSpendService {
  _FailingFrameService(this.failure);

  final Object failure;

  @override
  Future<SharedSpendResponseFrame> responseFrame(
    String id,
    SharedSpendResponse response,
    int index,
  ) => Future<SharedSpendResponseFrame>.error(failure);

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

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
  Object? frameFailure;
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
    frameFailure = null;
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
        if (frameFailure != null) throw frameFailure!;
        if (heldFrame != null) return heldFrame!.future;
        return frame((call.arguments as Map)['index'] as int);
      }
      throw PlatformException(code: 'unavailable');
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('keeps issued frames caller-owned and erases all on close', () async {
    final response = await source();
    final first = await response.load(0);
    expect(first.isDark(0, 0), isTrue);
    final second = await response.load(1);
    expect(first.isDark(0, 0), isTrue);
    expect(second.isDark(0, 0), isTrue);
    response.close();
    expect(first.isDark(0, 0), isFalse);
    expect(second.isDark(0, 0), isFalse);
    expect(response.isClosed, isTrue);
    expect(frameCalls, 2);
  });

  test(
    'rejects a third outstanding frame before another native call',
    () async {
      final response = await source();
      final first = await response.load(0);
      final second = await response.load(1);

      await expectLater(
        response.load(0),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'code',
            'response_frame_busy',
          ),
        ),
      );
      expect(frameCalls, 2);
      expect(first.isClosed, isFalse);
      expect(second.isClosed, isFalse);

      response.close();
      expect(first.isClosed, isTrue);
      expect(second.isClosed, isTrue);
    },
  );

  test('prunes caller-closed frames without accumulating references', () async {
    final response = await source();
    final first = await response.load(0);
    final second = await response.load(1);
    first.close();

    final replacement = await response.load(0);
    expect(frameCalls, 3);
    expect(second.isClosed, isFalse);
    expect(replacement.isClosed, isFalse);

    response.close();
    expect(second.isClosed, isTrue);
    expect(replacement.isClosed, isTrue);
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

  test(
    'preserves a typed native frame failure and parsed diagnostic',
    () async {
      final response = await source();
      frameFailure = PlatformException(
        code: 'vault_native',
        details: const {
          'version': 1,
          'phase': 'signing-response-frame-0',
          'reason': 'native',
          'nativeStatus': 8,
        },
      );

      try {
        await response.load(0);
        fail('frame load unexpectedly succeeded');
      } on NativeFailure catch (failure) {
        expect(failure.code, 'native');
        expect(failure.diagnostic?.phase, 'signing-response-frame-0');
        expect(failure.diagnostic?.nativeStatus, 8);
      }
      expect(response.isClosed, isTrue);
    },
  );

  test('normalizes an untyped source error without exposing it', () async {
    final descriptor = await service.finish(id, binding);
    final response = SharedResponseFrameSource(
      service: _FailingFrameService(StateError('private payload')),
      response: descriptor,
    );

    await expectLater(
      response.load(0),
      throwsA(
        isA<NativeFailure>().having(
          (failure) => failure.code,
          'code',
          'response_frame_unavailable',
        ),
      ),
    );
    expect(response.isClosed, isTrue);
  });
}
