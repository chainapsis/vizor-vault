import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/qr_frame.dart';
import 'package:vault/data/shared_response_frame_source.dart';
import 'package:vault/data/shared_spend_service.dart';

import 'support/shared_spend_fixture_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final id = '11' * 32;
  final other = '22' * 32;
  late RecordingSharedSpendService service;

  setUp(() {
    service = RecordingSharedSpendService(canonicalRound: true)
      ..installChannel();
  });
  tearDown(() => service.dispose());

  Future<SharedSpendResponse> response({String? owner}) async {
    final session = await service.start(owner ?? id);
    service.prepareAdoptedSession(session);
    final ready = await service.acknowledgeRoundScanHidden(
      owner ?? id,
      sharedSpendFixtureHandle,
    ) as SharedRoundReviewed;
    return service.response(owner ?? id, ready.ready.binding);
  }

  ByteData frameEnvelope(
    SharedSpendResponse descriptor,
    Uint8List modules, {
    int size = 21,
  }) => codec.encodeSuccessEnvelope({
    'version': 1,
    'id': id,
    'displayId': descriptor.displayId,
    'index': 0,
    'count': descriptor.frameCount,
    'size': size,
    'modules': modules,
  });

  test('round ASCII buffer is owned in place and erased on close', () {
    final bytes = Uint8List.fromList(List.filled(117 * 117, 49));
    final frame = QrFrame.fromNativeBytes(117, bytes);
    expect(frame.size, 117);
    expect(frame.isDark(116, 116), isTrue);
    expect(bytes.every((value) => value == 1), isTrue);
    frame.close();
    expect(bytes.every((value) => value == 0), isTrue);
    expect(frame.isDark(116, 116), isFalse);
  });

  test('invalid round shape and partially decoded ASCII erase the buffer', () {
    for (final size in [20, 22, 121, 21.0, null]) {
      final bytes = Uint8List.fromList(List.filled(441, 49));
      expect(
        () => QrFrame.fromNativeBytes(size, bytes),
        throwsA(isA<NativeFailure>()),
      );
      expect(bytes.every((value) => value == 0), isTrue);
    }
    for (final bytes in [
      Uint8List.fromList(List.filled(440, 49)),
      Uint8List.fromList(List.filled(441, 49))..[220] = 50,
      Uint8List.fromList(List.filled(441, 1)),
    ]) {
      expect(
        () => QrFrame.fromNativeBytes(21, bytes),
        throwsA(isA<NativeFailure>()),
      );
      expect(bytes.every((value) => value == 0), isTrue);
    }
  });

  test('round decoder rejects strings and generic lists without fallback', () {
    for (final value in ['1' * 441, List.filled(441, 49)]) {
      expect(
        () => QrFrame.fromNativeBytes(21, value),
        throwsA(isA<NativeFailure>()),
      );
    }
    final ordinary = QrFrame.fromNative({'size': 21, 'modules': '1' * 441});
    expect(ordinary.isDark(0, 0), isTrue);
    ordinary.close();
  });

  test(
    'round channel requires bytes and exact four-field frame request',
    () async {
      final descriptor = await response();
      expect(descriptor.isSigningRound, isTrue);
      final frame = await service.responseFrame(id, descriptor, 1);
      frame.close();
      expect(service.channelCalls.last.arguments, {
        'version': 1,
        'id': id,
        'displayId': descriptor.displayId,
        'index': 1,
      });
      service.transformReply = (method, reply) {
        if (method != 'sharedSpendResponseFrame') return reply;
        return Map<Object?, Object?>.from(reply as Map)
          ..['modules'] = '1' * 441;
      };
      await expectLater(
        service.responseFrame(id, descriptor, 0),
        throwsA(isA<NativeFailure>()),
      );
    },
  );

  for (final readOnly in [false, true]) {
    test(
      'round source owns ${readOnly ? 'read-only' : 'mutable'} codec bytes',
      () async {
        final descriptor = await response();
        final envelope = frameEnvelope(
          descriptor,
          Uint8List.fromList(List.filled(21 * 21, 49)),
        );
        messenger.setMockMessageHandler(channel.name, (message) async {
          final call = codec.decodeMethodCall(message);
          expect(call.method, 'sharedSpendResponseFrame');
          expect(call.arguments, {
            'version': 1,
            'id': id,
            'displayId': descriptor.displayId,
            'index': 0,
          });
          return readOnly ? envelope.asUnmodifiableView() : envelope;
        });
        final source = SharedResponseFrameSource(
          service: service,
          response: descriptor,
        );

        final frame = await source.load(0);
        expect(frame.isDark(0, 0), isTrue);
        source.close();
        expect(frame.isDark(0, 0), isFalse);
        final original =
            (codec.decodeEnvelope(envelope.asUnmodifiableView())
                    as Map)['modules']
                as Uint8List;
        expect(original.every((value) => value == 49), isTrue);
      },
    );
  }

  test('malformed read-only round bytes keep their typed failure', () async {
    final descriptor = await response();
    final modules = Uint8List.fromList(List.filled(21 * 21, 49))..[220] = 50;
    final envelope = frameEnvelope(descriptor, modules);
    messenger.setMockMessageHandler(
      channel.name,
      (_) async => envelope.asUnmodifiableView(),
    );
    final source = SharedResponseFrameSource(
      service: service,
      response: descriptor,
    );

    await expectLater(
      source.load(0),
      throwsA(
        isA<NativeFailure>().having(
          (failure) => failure.code,
          'code',
          'invalid_shared_spend_frame',
        ),
      ),
    );
    expect(source.isClosed, isTrue);
    final original =
        (codec.decodeEnvelope(envelope.asUnmodifiableView()) as Map)['modules']
            as Uint8List;
    expect(original[220], 50);
    expect(original.where((value) => value == 49), hasLength(440));
  });

  test('oversized read-only round bytes fail before ownership', () async {
    final descriptor = await response();
    final envelope = frameEnvelope(
      descriptor,
      Uint8List.fromList(List.filled(121 * 121, 49)),
      size: 121,
    );
    messenger.setMockMessageHandler(
      channel.name,
      (_) async => envelope.asUnmodifiableView(),
    );
    final source = SharedResponseFrameSource(
      service: service,
      response: descriptor,
    );

    await expectLater(
      source.load(0),
      throwsA(
        isA<NativeFailure>().having(
          (failure) => failure.code,
          'code',
          'invalid_shared_spend_frame',
        ),
      ),
    );
    final original =
        (codec.decodeEnvelope(envelope.asUnmodifiableView()) as Map)['modules']
            as Uint8List;
    expect(original, hasLength(121 * 121));
    expect(original.every((value) => value == 49), isTrue);
  });

  test('late read-only round frame is owned and erased after close', () async {
    final descriptor = await response();
    final envelope = frameEnvelope(
      descriptor,
      Uint8List.fromList(List.filled(21 * 21, 49)),
    );
    final reply = Completer<ByteData?>();
    messenger.setMockMessageHandler(channel.name, (_) => reply.future);
    final source = SharedResponseFrameSource(
      service: service,
      response: descriptor,
    );

    final pending = source.load(0);
    await Future<void>.delayed(Duration.zero);
    source.close();
    reply.complete(envelope.asUnmodifiableView());
    await expectLater(
      pending,
      throwsA(
        isA<NativeFailure>().having(
          (failure) => failure.code,
          'code',
          'response_closed',
        ),
      ),
    );
    expect(source.isClosed, isTrue);
    final original =
        (codec.decodeEnvelope(envelope.asUnmodifiableView()) as Map)['modules']
            as Uint8List;
    expect(original.every((value) => value == 49), isTrue);
  });

  test(
    'round frame rejects malformed identity and extra reply fields',
    () async {
      final descriptor = await response();
      for (final mutation in <Map<String, Object>>[
        {'id': other},
        {'displayId': other},
        {'index': 1},
        {'count': 3},
        {'version': 1.0},
        {'presentationId': other},
      ]) {
        service.transformReply = (method, reply) =>
            method == 'sharedSpendResponseFrame'
            ? (Map<Object?, Object?>.from(reply as Map)..addAll(mutation))
            : reply;
        await expectLater(
          service.responseFrame(id, descriptor, 0),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  test(
    'round descriptor accepts thirty-two frames and rejects thirty-three',
    () async {
      for (final count in [1, 12, 13, 32, 33]) {
        service.transformReply = (method, reply) =>
            method == 'finishSharedSpend'
            ? (Map<Object?, Object?>.from(reply as Map)..['frameCount'] = count)
            : reply;
        if (count <= 32) {
          expect((await response()).frameCount, count);
        } else {
          await expectLater(response(), throwsA(isA<NativeFailure>()));
        }
      }
    },
  );

  test('lazy round source keeps caller-owned frames and erases a closed late reply', () async {
    service.presentationFrame = {'size': 21, 'modules': '1' * 441};
    final descriptor = await response();
    final source = SharedResponseFrameSource(
      service: service,
      response: descriptor,
    );
    final first = await source.load(0);
    final second = await source.load(1);
    expect(first.isDark(0, 0), isTrue);
    expect(second.isDark(0, 0), isTrue);
    first.close();
    final late = await service.responseFrame(id, descriptor, 0);
    final held = Completer<SharedSpendResponseFrame>();
    service.onResponseFrame = (_, _, _) => held.future;
    final pending = source.load(0);
    final rejected = expectLater(pending, throwsA(isA<NativeFailure>()));
    source.close();
    held.complete(late);
    await rejected;
    expect(late.frame.isDark(0, 0), isFalse);
    expect(second.isDark(0, 0), isFalse);
    expect(source.isClosed, isTrue);
  });

  test('typed foreign owner cannot replace the issued source frame', () async {
    service.presentationFrame = {'size': 21, 'modules': '1' * 441};
    final descriptor = await response();
    final source = SharedResponseFrameSource(
      service: service,
      response: descriptor,
    );
    final first = await source.load(0);
    final foreignDescriptor = await response(owner: other);
    final foreign = await service.responseFrame(other, foreignDescriptor, 1);
    service.onResponseFrame = (_, _, _) async => foreign;
    await expectLater(source.load(1), throwsA(isA<NativeFailure>()));
    expect(first.isDark(0, 0), isFalse);
    expect(foreign.frame.isDark(0, 0), isFalse);
    expect(source.isClosed, isTrue);
  });
  test(
    'ordinary channel keeps String matrices and rejects round bytes',
    () async {
      final ordinary = RecordingSharedSpendService()..installChannel();
      final binding = SharedSpendBinding.fromNative({
        'handle': id,
        'requestId': id,
        'requestDigest': id,
        'accountCommitment': id,
        'reviewHash': id,
        'effectHash': id,
        'shieldedSighash': id,
      });
      final descriptor = await ordinary.response(id, binding);
      expect(descriptor.isSigningRound, isFalse);
      (await ordinary.responseFrame(id, descriptor, 0)).close();
      ordinary.transformReply = (method, reply) =>
          method == 'sharedSpendResponseFrame'
          ? (Map<Object?, Object?>.from(reply as Map)
              ..['modules'] = Uint8List.fromList(List.filled(441, 49)))
          : reply;
      await expectLater(
        ordinary.responseFrame(id, descriptor, 0),
        throwsA(isA<NativeFailure>()),
      );
      await ordinary.dispose();
    },
  );

  test(
    'progress uses round limits only for the locally admitted scan',
    () async {
      final platform = PlatformSharedSpendService();
      final received = <SharedSpendEvent>[];
      final errors = <Object>[];
      final subscription = platform.events.listen(
        received.add,
        onError: errors.add,
      );
      addTearDown(subscription.cancel);
      Future<void> emit(String owner) => TestDefaultBinaryMessengerBinding
          .instance
          .defaultBinaryMessenger
          .handlePlatformMessage(
            'com.chainapsis.seal/native',
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('sharedSpendEvent', {
                'version': 1,
                'kind': 'sharedSpend',
                'id': owner,
                'phase': 'scanProgress',
                'result': {
                  'uniqueFragments': 512,
                  'expectedFragments': 180,
                  'lifetime': {'kind': 'timed', 'remainingMs': 1000},
                },
              }),
            ),
            (_) {},
          );
      await emit(id);
      expect(errors, hasLength(1));
      await platform.start(id);
      await emit(id);
      expect(received.single, isA<SharedSpendScanProgress>());
      await emit(other);
      expect(errors, hasLength(2));
      await platform.cancel(id);
      await emit(id);
      expect(errors, hasLength(3));
      expect(received, hasLength(1));
    },
  );

  test('generic and round progress enforce their separate upper bounds', () {
    Object event(int unique, int expected) => {
      'version': 1,
      'kind': 'sharedSpend',
      'id': id,
      'phase': 'scanProgress',
      'result': {
        'uniqueFragments': unique,
        'expectedFragments': expected,
        'lifetime': {'kind': 'timed', 'remainingMs': 1000},
      },
    };
    for (final round in [false, true]) {
      final unique = round ? 512 : 256;
      final expected = round ? 180 : 128;
      expect(
        SharedSpendEvent.fromNative(
          event(unique, expected),
          signingRound: round,
        ),
        isA<SharedSpendScanProgress>(),
      );
      for (final invalid in [
        event(unique + 1, expected),
        event(unique, expected + 1),
      ]) {
        expect(
          () => SharedSpendEvent.fromNative(invalid, signingRound: round),
          throwsA(isA<NativeFailure>()),
        );
      }
    }
  });
  test(
    'round lazy source reads first middle last and rejects one past',
    () async {
      service.transformReply = (method, reply) {
        final value = Map<Object?, Object?>.from(reply as Map);
        if (method == 'finishSharedSpend') value['frameCount'] = 32;
        if (method == 'sharedSpendResponseFrame') value['count'] = 32;
        return value;
      };
      final descriptor = await response();
      final source = SharedResponseFrameSource(
        service: service,
        response: descriptor,
      );
      for (final index in [0, 16, 31]) {
        (await source.load(index)).close();
      }
      await expectLater(source.load(32), throwsA(isA<NativeFailure>()));
      expect(service.frameRequests.map((call) => call.index), [0, 16, 31]);
      source.close();
    },
  );

  for (final field in ['displayId', 'index', 'count']) {
    test('typed mismatched $field closes and erases the source', () async {
      service.presentationFrame = {'size': 21, 'modules': '1' * 441};
      final descriptor = await response();
      final source = SharedResponseFrameSource(
        service: service,
        response: descriptor,
      );
      final first = await source.load(0);
      service.transformReply = (method, reply) {
        final value = Map<Object?, Object?>.from(reply as Map);
        if (field == 'displayId' && method == 'finishSharedSpend') {
          value['displayId'] = other;
        }
        if (field == 'count') {
          if (method == 'finishSharedSpend') value['frameCount'] = 3;
          if (method == 'sharedSpendResponseFrame') value['count'] = 3;
        }
        return value;
      };
      final otherDescriptor = await response();
      final mismatched = await service.responseFrame(
        id,
        otherDescriptor,
        field == 'index' ? 0 : 1,
      );
      service.onResponseFrame = (_, _, _) async => mismatched;
      await expectLater(source.load(1), throwsA(isA<NativeFailure>()));
      expect(first.isDark(0, 0), isFalse);
      expect(mismatched.frame.isDark(0, 0), isFalse);
      expect(source.isClosed, isTrue);
    });
  }
  test(
    'round metadata rejects non-integer version and eager frame arrays',
    () async {
      for (final mutation in <Map<String, Object>>[
        {'version': 1.0},
        {'id': other},
        {'frameCount': 0},
        {'frames': <Object>[]},
      ]) {
        service.transformReply = (method, reply) =>
            method == 'finishSharedSpend'
            ? (Map<Object?, Object?>.from(reply as Map)..addAll(mutation))
            : reply;
        await expectLater(response(), throwsA(isA<NativeFailure>()));
      }
    },
  );
}
