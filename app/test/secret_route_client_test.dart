import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/core/native/secret_route_client.dart';
import 'package:vizor_vault/core/native/secret_route_contract.dart';

const _codec = StandardMethodCodec();
const _ticket = SecretRouteTicket(1, 2, 3);

Map<String, Object?> _frame() => {
  ..._ticket.fields,
  'flow': 'unlock',
  'purpose': 'unlock',
  'method': 'pin',
  'actions': ['cancel', 'switchToPassword'],
  'feedback': 'none',
  'remainingMs': 0,
  'vault': null,
  'signing': null,
};

ByteData _status([int code = 0]) =>
    _codec.encodeSuccessEnvelope(Uint8List.fromList([1, code]));

Future<Object?> _incoming(String method, Object? arguments) async {
  final reply = Completer<ByteData?>();
  TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      .handlePlatformMessage(
        secretRouteChannelName,
        _codec.encodeMethodCall(MethodCall(method, arguments)),
        reply.complete,
      );
  final data = await reply.future;
  return data == null ? null : _codec.decodeEnvelope(data);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  PlatformSecretRouteClient? client;

  PlatformSecretRouteClient create() => client = PlatformSecretRouteClient();
  tearDown(() {
    client?.dispose();
    client = null;
    messenger.setMockMessageHandler(secretRouteChannelName, null);
  });

  group('one-use input ownership', () {
    test(
      'PIN seals synchronously and encoded bytes survive only until adoption',
      () async {
        final native = Completer<ByteData?>();
        ByteData? sent;
        messenger.setMockMessageHandler(secretRouteChannelName, (packet) {
          sent = packet;
          final call = _codec.decodeMethodCall(packet!);
          expect(call.method, 'submitCredential');
          expect((call.arguments as Map)['primary'], [48, 49, 50, 51, 52, 53]);
          expect((call.arguments as Map)['confirmation'], isNull);
          return native.future;
        });
        final c = create();
        final bytes = Uint8List.fromList([48, 49, 50, 51, 52, 53]);
        final payload = SecretPayload.pin(bytes);
        final submission = c.submit(_ticket, payload);
        expect(payload.isDisposed, isTrue);
        expect(bytes, everyElement(0));
        await Future<void>.delayed(Duration.zero);
        expect(sent!.buffer.asUint8List().any((b) => b != 0), isTrue);
        native.complete(_status());
        expect(await submission, SecretRouteStatus.accepted);
        expect(
          sent!.buffer.asUint8List(sent!.offsetInBytes, sent!.lengthInBytes),
          everyElement(0),
        );
        expect(
          () => c.submit(_ticket, payload),
          throwsA(isA<SecretRouteFailure>()),
        );
      },
    );

    test('both password fields are independently bounded and wiped', () async {
      messenger.setMockMessageHandler(secretRouteChannelName, (packet) async {
        final args = _codec.decodeMethodCall(packet!).arguments as Map;
        expect(args['primary'], List.filled(64, 65));
        expect(args['confirmation'], List.filled(64, 66));
        return _status();
      });
      final a = Uint8List.fromList(List.filled(64, 65));
      final b = Uint8List.fromList(List.filled(64, 66));
      final payload = SecretPayload.password(a, confirmation: b);
      expect(
        await create().submit(_ticket, payload),
        SecretRouteStatus.accepted,
      );
      expect(a, everyElement(0));
      expect(b, everyElement(0));
    });

    test('invalid input and an encoder exception wipe every transferred allocation', () {
      final a = Uint8List.fromList(List.filled(65, 65));
      final b = Uint8List.fromList(List.filled(8, 66));
      expect(
        () => SecretPayload.password(a, confirmation: b),
        throwsA(isA<SecretRouteFailure>()),
      );
      expect(a, everyElement(0));
      expect(b, everyElement(0));
      final digits = Uint8List.fromList([0, 1, 2, 3, 4, 5]);
      expect(
        () => SecretPayload.pin(digits),
        throwsA(isA<SecretRouteFailure>()),
      );
      expect(digits, everyElement(0));
      final owned = Uint8List.fromList(List.filled(8, 67));
      final payload = SecretPayload.password(owned);
      expect(
        () => payload.encodeOnce(
          (_, _) => throw StateError('public encoder failure'),
        ),
        throwsStateError,
      );
      expect(owned, everyElement(0));
      expect(payload.toString(), 'SecretPayload');
    });

    test(
      'late reply still clears owned encoding after caller/client disposal',
      () async {
        final native = Completer<ByteData?>();
        ByteData? encoded;
        messenger.setMockMessageHandler(secretRouteChannelName, (packet) {
          encoded = packet;
          return native.future;
        });
        final c = create();
        final work = c.submit(
          _ticket,
          SecretPayload.pin(Uint8List.fromList([49, 49, 49, 49, 49, 49])),
        );
        await Future<void>.delayed(Duration.zero);
        c.dispose();
        native.complete(_status());
        await work;
        expect(encoded!.buffer.asUint8List(), everyElement(0));
      },
    );
  });

  test(
    'retirement carries only identity and clears its owned packet',
    () async {
      final native = Completer<ByteData?>();
      ByteData? sent;
      messenger.setMockMessageHandler(secretRouteChannelName, (packet) {
        sent = packet;
        final call = _codec.decodeMethodCall(packet!);
        expect(call.method, 'retireCredential');
        expect(call.arguments, _ticket.fields);
        return native.future;
      });
      final work = create().retire(_ticket);
      await Future<void>.delayed(Duration.zero);
      expect(sent, isNotNull);
      native.complete(_status());
      expect(await work, SecretRouteStatus.accepted);
      expect(sent!.buffer.asUint8List(), everyElement(0));
    },
  );

  group('native replies cannot carry arbitrary exception data', () {
    for (final code in SecretRouteStatus.values) {
      test('fixed status ${code.name}', () async {
        messenger.setMockMessageHandler(
          secretRouteChannelName,
          (_) async => _status(code.index),
        );
        expect(await create().attach(), code);
      });
    }
    test('error envelopes and expanded success are rejected without decoding details', () async {
      for (final reply in [
        _codec.encodeErrorEnvelope(
          code: 'public',
          message: 'do not decode',
          details: {'private': 'fixture'},
        ),
        _codec.encodeSuccessEnvelope({'accepted': true}),
        _status(255),
        ByteData(4097),
        null,
      ]) {
        ByteData? sent;
        messenger.setMockMessageHandler(secretRouteChannelName, (packet) async {
          sent = packet;
          return reply;
        });
        final c = create();
        await expectLater(
          c.attach(),
          throwsA(
            predicate(
              (e) =>
                  e is SecretRouteFailure &&
                  e.toString() == 'SecretRouteFailure(transport)',
            ),
          ),
        );
        expect(sent!.buffer.asUint8List(), everyElement(0));
        c.dispose();
      }
    });
  });

  test(
    'incoming frames wait for their renderer; disposed pending ACK is false',
    () async {
      final c = create();
      final events = <SecretRouteEvent>[];
      final subscription = c.events.listen(events.add);
      var completed = false;
      final reply = _incoming('presentCredential', _frame()).then((v) {
        completed = true;
        return v;
      });
      await Future<void>.delayed(Duration.zero);
      expect(events.single, isA<CredentialPresentation>());
      expect(completed, isFalse);
      c.dispose();
      expect(await reply, {
        ..._ticket.fields,
        'surface': 'pin',
        'rendered': false,
      });
      events.single.acknowledge(true);
      await subscription.cancel();
    },
  );

  test('closed control shapes preserve exact ticket and do not replace the shared channel', () async {
    final c = create();
    final subscription = c.events.listen((event) => event.acknowledge(true));
    expect(await _incoming('activateCredential', _ticket.fields), {
      ..._ticket.fields,
      'accepted': true,
    });
    expect(
      await _incoming('concealCredential', {
        ..._ticket.fields,
        'reason': 'capture',
      }),
      {..._ticket.fields, 'surface': 'hidden', 'rendered': true},
    );
    expect(await _incoming('releaseCredential', _ticket.fields), {
      ..._ticket.fields,
      'surface': 'released',
      'rendered': true,
    });
    expect(
      await _incoming('activateCredential', {..._ticket.fields, 'extra': true}),
      isNull,
    );
    expect(await _incoming('submitCredential', _ticket.fields), isNull);
    expect(
      () => PlatformSecretRouteClient(),
      throwsA(isA<SecretRouteFailure>()),
    );
    await subscription.cancel();
  });

  test('invalid and oversized incoming data do not reach a renderer', () async {
    final c = create();
    final events = <SecretRouteEvent>[];
    final subscription = c.events.listen(events.add);
    for (final value in [
      {..._frame(), 'version': true},
      {..._frame(), 'revision': 0},
      {..._frame(), 'purpose': 'readSeed'},
      {..._frame(), 'secret': Uint8List(1)},
      {
        ..._frame(),
        'actions': ['cancel', 'cancel'],
      },
      {..._frame(), 'remainingMs': 5},
      {
        ..._frame(),
        'signing': {'kind': 'amount', 'display': '1 ZEC', 'fee': '1'},
      },
    ]) {
      expect(await _incoming('presentCredential', value), isNull);
    }
    final reply = Completer<ByteData?>();
    messenger.handlePlatformMessage(
      secretRouteChannelName,
      ByteData(4097),
      reply.complete,
    );
    expect(_codec.decodeEnvelope((await reply.future)!), isNull);
    expect(events, isEmpty);
    await subscription.cancel();
  });

  test('signing is native display only with no extra request facts', () {
    for (final display in [
      '1.25 ZEC',
      '0.00000001 TAZ',
      '${'1' * 19}.12345678 ZEC',
    ]) {
      final frame = CredentialRouteFrame.parse({
        ..._frame(),
        'flow': 'signing',
        'purpose': 'authorize',
        'actions': [],
        'signing': {'kind': 'amount', 'display': display},
      });
      expect(frame!.signing!.display, display);
      expect(frame.toString(), 'CredentialRouteFrame');
    }
    for (final kind in ['vote', 'request']) {
      expect(
        CredentialRouteFrame.parse({
          ..._frame(),
          'flow': 'signing',
          'purpose': 'authorize',
          'actions': [],
          'signing': {'kind': kind},
        }),
        isNotNull,
      );
    }
    expect(
      CredentialSigningHeader.parse({
        'kind': 'amount',
        'display': '1 ZEC',
        'address': 'fixture',
      }),
      isNull,
    );
    expect(
      CredentialSigningHeader.parse({'kind': 'amount', 'display': '1 BTC'}),
      isNull,
    );
    final max = {
      ..._frame(),
      'flow': 'phrase',
      'purpose': 'authorize',
      'actions': ['cancel'],
      'vault': {'name': 'x' * 128, 'number': 5},
    };
    expect(CredentialRouteFrame.parse(max), isNotNull);
    expect(
      _codec
          .encodeMethodCall(MethodCall('presentCredential', max))
          .lengthInBytes,
      lessThan(secretRouteEnvelopeLimit),
    );
  });
}
