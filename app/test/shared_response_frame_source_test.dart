import 'support/packed_qr.dart';
import 'support/wallet_context_fixture.dart';
import 'support/credential_terminal_fixture.dart';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/signing/response/shared_response_frame_source.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';

final class _FailingFrameService implements SigningRoundClient {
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
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final id = '11' * 32;
  final displayId = '22' * 32;
  final binding = SharedRoundBinding.fromNative({
    'reviewId': '33' * 32,
    'binding': '77' * 32,
  });
  final service = PlatformSigningRoundClient(
    selectedContext: fixtureWalletContext,
    credentialOperations: const TerminalCredentialRunner(),
  );
  Completer<Object?>? heldFrame;
  Object? frameFailure;
  var frameCalls = 0;
  var coarse = false;
  final requestedSlots = <int>[];

  Map<String, Object> frame(int index) => {
    'version': 1,
    'id': id,
    'displayId': displayId,
    'index': index,
    'count': !coarse || index < 2 || index >= 14
        ? 2
        : index < 6
        ? 4
        : 8,
    'size': 21,
    'modules': packedQr(('1' * (21 * 21))),
  };

  Future<SharedResponseFrameSource> source() async {
    final response = await service.finish(id, binding);
    return SharedResponseFrameSource(service: service, response: response);
  }

  setUp(() {
    frameCalls = 0;
    coarse = false;
    requestedSlots.clear();
    heldFrame = null;
    frameFailure = null;
    // This scripts the channel boundary only. It does not admit a native
    // signing session, authenticate a key or create a signed transaction.
    mockCredentialMethods(messenger, channel, (call) async {
      if (call.method == 'finishSharedSpend') {
        return {
          'version': 1,
          'id': id,
          'phase': 'response',
          'displayId': displayId,
          'frameCount': 2,
          'coarserFrameCounts': coarse ? [4, 8] : <int>[],
          // Two slots for each unique fragment the cycles leave a receiver.
          'repairFrameCount': coarse ? 498 : 510,
        };
      }
      if (call.method == 'sharedSpendResponseFrame') {
        frameCalls++;
        requestedSlots.add((call.arguments as Map)['index'] as int);
        if (frameFailure != null) throw frameFailure!;
        if (heldFrame != null) return heldFrame!.future;
        return frame((call.arguments as Map)['index'] as int);
      }
      throw PlatformException(code: 'unavailable');
    });
  });
  tearDown(() => mockCredentialMethods(messenger, channel, null));

  test('cover erases issued matrices and blocks reads until resume', () async {
    final display = await source();
    final frame = await display.load(0);
    display.cover();
    expect(frame.isClosed, isTrue);
    await expectLater(display.load(0), throwsA(isA<NativeFailure>()));
    expect(frameCalls, 1);
    display.resume();
    final replay = await display.load(0);
    expect(replay.isClosed, isFalse);
    expect(requestedSlots, [0, 0]);
    display.close();
  });

  test(
    'inactive leaves the exact response open for foreground playback',
    () async {
      final frames = await source();
      frameFailure = PlatformException(code: 'vault_inactive');
      await expectLater(
        frames.load(0),
        throwsA(isA<NativeFailure>().having((e) => e.code, 'code', 'inactive')),
      );
      expect(frames.isClosed, isFalse);
      frameFailure = null;
      final resumed = await frames.load(0);
      expect(resumed.isClosed, isFalse);
      expect(requestedSlots, [0, 0]);
      frames.close();
    },
  );

  test(
    'density replacement erases old matrices and waits for the old native load',
    () async {
      coarse = true;
      final primary = await source();
      final issued = await primary.load(0);
      final hold = Completer<Object?>();
      heldFrame = hold;
      final retired = expectLater(
        primary.load(1),
        throwsA(isA<NativeFailure>()),
      );

      final medium = primary.advanceDensity()!;
      expect(primary.isClosed, isTrue);
      expect(issued.isClosed, isTrue);
      expect(medium.frameCount, 4);
      final ready = medium.load(0);

      expect(requestedSlots, [0, 1]);
      expect(medium.canAdvanceDensity, isFalse);
      expect(medium.advanceDensity(), isNull);
      expect(medium.response.coarserFrameCounts, [4, 8]);
      heldFrame = null;
      hold.complete(frame(1));
      await retired;
      final finalFrame = await ready;
      expect(requestedSlots, [0, 1, 2]);
      expect(identical(medium.response, primary.response), isTrue);
      medium.close();
      expect(finalFrame.isClosed, isTrue);
    },
  );

  test(
    'the first cycle continues after every cycle and only it has repair frames',
    () async {
      // Two frames, optional coarser cycles and the tail share 512 slots.
      for (final (hasCoarser, repairFrames, tailSlot) in [
        (false, 510, 2),
        (true, 498, 14),
      ]) {
        coarse = hasCoarser;
        requestedSlots.clear();
        final primary = await source();
        expect(primary.repairFrameCount, repairFrames);
        for (final position in [2, 3, 1 + repairFrames]) {
          (await primary.load(position)).close();
        }
        expect(requestedSlots, [
          tailSlot,
          tailSlot + 1,
          tailSlot + repairFrames - 1,
        ]);
        await expectLater(
          primary.load(2 + repairFrames),
          throwsA(isA<NativeFailure>()),
        );
        if (!hasCoarser) continue;
        requestedSlots.clear();
        final medium = (await source()).advanceDensity()!;
        expect(medium.repairFrameCount, 0);
        await expectLater(medium.load(4), throwsA(isA<NativeFailure>()));
        expect(requestedSlots, isEmpty);
      }
    },
  );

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
    for (final position in [-1, 2 + response.repairFrameCount]) {
      await expectLater(response.load(position), throwsA(isA<NativeFailure>()));
    }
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
