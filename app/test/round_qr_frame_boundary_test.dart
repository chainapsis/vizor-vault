import 'support/response_schedule.dart';
import 'support/wallet_context_fixture.dart';

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/qr/response_limits.dart';
import 'package:vizor_vault/core/qr/qr_frame.dart';
import 'package:vizor_vault/features/signing/response/shared_response_frame_source.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';

import 'support/shared_spend_fixture_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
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
    'context': fixtureWalletContext().fields,
    'version': 1,
    'id': id,
    'displayId': descriptor.displayId,
    'index': 0,
    'count': descriptor.frameCount,
    'size': size,
    'modules': modules,
  });

  test('density changes preserve the next source or repair shard', () async {
    final original = SharedResponseFrameSource(
      service: service,
      response: await response(),
    );
    final coarse = original.advanceDensity()!;
    expect(original.frameCount, 2);
    expect(coarse.frameCount, 4);
    expect(coarse.repairFrameCount, 4);
    for (var i = 0; i < 4; i++) {
      expect(coarse.positionAfterChange(original, i), i * 2);
    }
    expect(coarse.advanceDensity(), isNull);
    coarse.close();
  });

  test('round packed buffer is owned in place and erased on close', () {
    final bytes = Uint8List.fromList(List.filled(1712, 128));
    final frame = QrFrame.fromNativeBytes(117, bytes);
    expect(frame.size, 117);
    expect(frame.isDark(116, 116), isTrue);
    expect(bytes.every((value) => value == 128), isTrue);
    frame.close();
    expect(bytes.every((value) => value == 0), isTrue);
    expect(frame.isDark(116, 116), isFalse);
  });

  test('invalid round shape and partially decoded packed erase the buffer', () {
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
      Uint8List.fromList(List.filled(56, 128))..[55] = 129,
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
          Uint8List.fromList(List.filled(56, 128)),
        );
        messenger.setMockMessageHandler(channel.name, (message) async {
          final call = codec.decodeMethodCall(message);
          expect(call.method, 'sharedSpendResponseFrame');
          expect(call.arguments, {
            'contextKind': 'base',
            'contextGeneration': '1',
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
        expect(original.every((value) => value == 128), isTrue);
      },
    );
  }

  test('malformed read-only round bytes keep their typed failure', () async {
    final descriptor = await response();
    final modules = Uint8List.fromList(List.filled(56, 128))..[55] = 129;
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
    expect(original[55], 129);
    expect(original.where((value) => value == 128), hasLength(55));
  });

  test('oversized read-only round bytes fail before ownership', () async {
    final descriptor = await response();
    final envelope = frameEnvelope(
      descriptor,
      Uint8List.fromList(List.filled(121 * 121, 128)),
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
    expect(original.every((value) => value == 128), isTrue);
  });

  test('late read-only round frame is owned and erased after close', () async {
    final descriptor = await response();
    final envelope = frameEnvelope(
      descriptor,
      Uint8List.fromList(List.filled(56, 128)),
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
    expect(original.every((value) => value == 128), isTrue);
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

  test('round descriptor enforces the primary frame ceiling', () async {
    const limit = ResponseLimits.maximumFrames;
    for (final count in [1, 12, 13, 32, limit, limit + 1]) {
      service.transformReply = (method, reply) => method == 'finishSharedSpend'
          ? (Map<Object?, Object?>.from(reply as Map)
              ..addAll(responseSchedule(count)))
          : reply;
      if (count <= limit) {
        expect((await response()).frameCount, count);
      } else {
        await expectLater(response(), throwsA(isA<NativeFailure>()));
      }
    }
  });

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
    'late retired frame erases only its own buffer and preserves the successor',
    () async {
      service.presentationFrame = {'size': 21, 'modules': '1' * 441};
      final original = await response();
      final late = await service.responseFrame(id, original, 1);
      final oldSource = SharedResponseFrameSource(
        service: service,
        response: original,
      );
      final started = Completer<void>();
      final held = Completer<SharedSpendResponseFrame>();
      service.frameRequests.clear();
      service.onResponseFrame = (owner, descriptor, index) {
        expect(owner, id);
        expect(identical(descriptor, original), isTrue);
        expect(index, 1);
        started.complete();
        return held.future;
      };
      final pending = oldSource.load(1);
      final rejected = expectLater(pending, throwsA(isA<NativeFailure>()));
      await started.future;
      oldSource.close();
      service.onResponseFrame = null;
      final successor = await response(owner: other);
      final currentSource = SharedResponseFrameSource(
        service: service,
        response: successor,
      );
      final current = await currentSource.load(0);
      held.complete(late);
      await rejected;

      expect(service.frameRequests, [
        (id: id, displayId: original.displayId, index: 1),
        (id: other, displayId: successor.displayId, index: 0),
      ]);
      expect(late.frame.isClosed, isTrue);
      expect(late.frame.isDark(0, 0), isFalse);
      expect(oldSource.isClosed, isTrue);
      expect(currentSource.isClosed, isFalse);
      expect(current.isClosed, isFalse);
      expect(current.isDark(0, 0), isTrue);
      currentSource.close();
      expect(current.isClosed, isTrue);
      expect(service.cancellations, isEmpty);
    },
  );

  test(
    'round event decoding uses one bounded codec independently of registration',
    () async {
      final platform = PlatformSigningRoundClient(
        selectedContext: fixtureWalletContext,
      );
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
            'com.keplr.vizor.vault/native',
            const StandardMethodCodec().encodeMethodCall(
              MethodCall('sharedSpendEvent', {
                'version': 1,
                'kind': 'sharedSpend',
                'id': owner,
                'phase': 'scanProgress',
                'result': {'uniqueFragments': 180, 'expectedFragments': 180},
              }),
            ),
            (_) {},
          );
      await emit(id);
      await platform.start(id);
      await emit(id);
      await emit(other);
      await platform.cancel(id);
      await emit(id);
      expect(errors, isEmpty);
      expect(received, everyElement(isA<SharedSpendScanProgress>()));
      expect(received.map((event) => event.id), [id, id, other, id]);
    },
  );

  test('round progress enforces both current upper bounds', () {
    Object event(int unique, int expected) => {
      'version': 1,
      'kind': 'sharedSpend',
      'id': id,
      'phase': 'scanProgress',
      'result': {'uniqueFragments': unique, 'expectedFragments': expected},
    };
    const unique = ResponseLimits.requestUniqueFragments;
    const expected = ResponseLimits.requestSourceParts;
    expect(
      SharedSpendEvent.fromNative(event(expected, expected)),
      isA<SharedSpendScanProgress>(),
    );
    for (final invalid in [
      event(unique + 1, expected),
      event(expected + 1, expected),
      event(expected, expected + 1),
    ]) {
      expect(
        () => SharedSpendEvent.fromNative(invalid),
        throwsA(isA<NativeFailure>()),
      );
    }
  });
  test(
    'round lazy source reads first middle last and rejects one past',
    () async {
      service.transformReply = (method, reply) {
        final value = Map<Object?, Object?>.from(reply as Map);
        if (method == 'finishSharedSpend') {
          value.addAll(responseSchedule(ResponseLimits.maximumFrames));
        }
        if (method == 'sharedSpendResponseFrame') {
          value['count'] = ResponseLimits.maximumFrames;
        }
        return value;
      };
      final descriptor = await response();
      final source = SharedResponseFrameSource(
        service: service,
        response: descriptor,
      );
      expect(source.repairFrameCount, ResponseLimits.maximumFrames);
      const positions = [
        0,
        ResponseLimits.maximumFrames ~/ 2,
        ResponseLimits.maximumFrames - 1,
        ResponseLimits.maximumFrames,
        2 * ResponseLimits.maximumFrames - 1,
      ];
      for (final position in positions) {
        (await source.load(position)).close();
      }
      await expectLater(
        source.load(2 * ResponseLimits.maximumFrames),
        throwsA(isA<NativeFailure>()),
      );
      expect(service.frameRequests.map((call) => call.index), positions);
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
          if (method == 'finishSharedSpend') value.addAll(responseSchedule(3));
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
