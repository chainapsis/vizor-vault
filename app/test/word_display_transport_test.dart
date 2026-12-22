import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_operation_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const codec = StandardMethodCodec();
  final request = WordDisplayRequest.setup('a' * 64, 2, 3);
  final setup = WordDisplayRequest.setup('b' * 64, 7, 9);
  Map<String, Object> words(WordDisplayRequest r) => {
    ...r.fields,
    'status': 'words',
    'words': List.filled(24, 'fixture'),
  };
  late PlatformCredentialOperationClient client;
  final packets = <ByteData>[];
  setUp(() {
    client = PlatformCredentialOperationClient();
    packets.clear();
  });
  tearDown(() {
    client.dispose();
    messenger.setMockMessageHandler(credentialChannelName, null);
  });
  Future<void> reply(Object? value) async {
    messenger.setMockMessageHandler(credentialChannelName, (packet) async {
      packets.add(packet!);
      final encoded = codec.encodeSuccessEnvelope(value);
      return encoded.asUnmodifiableView();
    });
  }

  bool wiped(ByteData packet) => packet.buffer
      .asUint8List(packet.offsetInBytes, packet.lengthInBytes)
      .every((b) => b == 0);

  test('immutable engine replies decode consume and terminal without mutating borrows', () async {
    for (final r in [request, setup]) {
      for (final terminal in [false, true]) {
        final encoded = codec.encodeSuccessEnvelope(
          terminal
              ? {
                  ...r.fields,
                  'status': 'ended',
                  'reason': 'closed',
                  'cleanup': 'settled',
                }
              : words(r),
        );
        // Preserve a nonzero offset and bytes outside the borrowed view.
        final backing = Uint8List(encoded.lengthInBytes + 12)
          ..fillRange(0, encoded.lengthInBytes + 12, 77);
        backing.setRange(
          4,
          4 + encoded.lengthInBytes,
          encoded.buffer.asUint8List(
            encoded.offsetInBytes,
            encoded.lengthInBytes,
          ),
        );
        final before = Uint8List.fromList(backing);
        final borrowed = ByteData.view(
          backing.buffer,
          4,
          encoded.lengthInBytes,
        ).asUnmodifiableView();
        ByteData? sent;
        messenger.setMockMessageHandler(credentialChannelName, (packet) async {
          sent = packet;
          return borrowed;
        });
        final result = terminal
            ? await client.awaitWordTerminal(r)
            : await client.consumeWords(r);
        if (terminal) {
          expect(result, isA<WordDisplayTerminal>());
        } else {
          final owner = result as OwnedWordDisplay;
          expect(owner.word(23), 'fixture');
          owner.dispose();
        }
        expect(backing, before);
        expect(wiped(sent!), isTrue);
      }
    }
  });

  test('immutable engine rejection replies preserve fixed failures and borrowed bytes', () async {
    for (final raw in [
      ByteData(4097),
      ByteData(1),
      codec.encodeErrorEnvelope(code: 'denied', message: 'provider-private'),
      codec.encodeSuccessEnvelope({...words(request), 'id': 'c' * 64}),
    ]) {
      final before = Uint8List.fromList(
        raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
      );
      messenger.setMockMessageHandler(
        credentialChannelName,
        (_) async => raw.asUnmodifiableView(),
      );
      await expectLater(
        client.consumeWords(request),
        throwsA(
          isA<CredentialFailure>().having(
            (e) => e.code,
            'fixed code',
            CredentialFailureCode.transport,
          ),
        ),
      );
      expect(
        raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
        before,
      );
    }
  });

  test(
    'bounded consume transfers one disposable owner and clears owned requests',
    () async {
      for (final r in [request, setup]) {
        await reply(words(r));
        final owner = await client.consumeWords(r) as OwnedWordDisplay;
        expect(owner.disposed, isFalse);
        expect(owner.word(23).length, 7);
        expect(packets.every(wiped), isTrue);
        owner.dispose();
        owner.dispose();
        expect(owner.disposed, isTrue);
        expect(owner.word(0), isEmpty);
      }
    },
  );
  test('one parked observer does not hold consume, credentials or incoming privacy', () async {
    final pending = Completer<ByteData?>();
    final calls = <String>[];
    messenger.setMockMessageHandler(credentialChannelName, (packet) async {
      final call = codec.decodeMethodCall(packet!);
      calls.add(call.method);
      if (call.method.endsWith('awaitTerminal')) return pending.future;
      if (call.method.endsWith('consume')) {
        return codec.encodeSuccessEnvelope(words(request));
      }
      expect(call.method, 'revoke');
      return codec.encodeSuccessEnvelope({
        'version': 1,
        'operation': 'c' * 64,
        'next': 'done',
        'result': {
          'outcome': 'cancelled',
          'selectionSession': null,
          'biometricEnrollmentRetired': false,
          'value': null,
        },
      });
    });
    final observation = client.awaitWordTerminal(request);
    final owner = await client.consumeWords(request) as OwnedWordDisplay;
    expect(await client.revoke('c' * 64), isA<CredentialDone>());
    expect(calls, [
      request.method('awaitTerminal'),
      request.method('consume'),
      'revoke',
    ]);
    final privacy = client.privacyCovers.first;
    await messenger.handlePlatformMessage(
      credentialChannelName,
      codec.encodeMethodCall(
        const MethodCall('privacyCover', {
          'version': 1,
          'coverEpoch': 2,
          'selectionEpoch': 1,
          'state': 'open',
        }),
      ),
      (_) {},
    );
    expect((await privacy).coverEpoch, 2);
    pending.complete(
      codec.encodeSuccessEnvelope({
        ...request.fields,
        'status': 'ended',
        'reason': 'closed',
        'cleanup': 'settled',
      }),
    );
    expect(await observation, isA<WordDisplayTerminal>());
    owner.dispose();
  });
  test('strict correlation, closed fields, count and ASCII bounds reject partial replies', () async {
    for (final invalid in <Object?>[
      null,
      {...words(request), 'version': 1.0},
      {...words(request), 'id': 'b' * 64},
      {...words(request), 'generation': 1},
      {...words(request), 'status': 'unknown'},
      {...words(request), 'words': List.filled(23, 'fixture')},
      {...words(request), 'words': List.filled(25, 'fixture')},
      for (final word in ['', 'ABCDEFGHI', 'abcdefghi', 'one two', 'é', 3])
        {
          ...words(request),
          'words': [...List.filled(23, 'fixture'), word],
        },
      {
        ...setup.fields,
        'revision': 10,
        'status': 'words',
        'words': List.filled(24, 'fixture'),
      },
      {
        ...request.fields,
        'status': 'ended',
        'reason': 'unknown',
        'cleanup': 'settled',
      },
      {
        ...request.fields,
        'status': 'ended',
        'reason': 'exposure',
        'cleanup': 'unknown',
      },
      {...request.fields, 'status': 'failed', 'code': 'provider-text'},
    ]) {
      await reply(invalid);
      await expectLater(
        client.consumeWords(request),
        throwsA(isA<CredentialFailure>()),
      );
      expect(packets.every(wiped), isTrue);
    }
  });
  test(
    'every terminal cause preserves cleanup and every closed failure decodes',
    () async {
      for (final r in [request, setup]) {
        for (final reason in WordDisplayEnd.values) {
          if (!r.setup &&
              const {
                WordDisplayEnd.continued,
                WordDisplayEnd.suspended,
              }.contains(reason)) {
            await reply({
              ...r.fields,
              'status': 'ended',
              'reason': reason.name,
              'cleanup': 'settled',
            });
            await expectLater(
              client.awaitWordTerminal(r),
              throwsA(isA<CredentialFailure>()),
            );
            continue;
          }
          for (final cleanup in ['settled', 'uncertain']) {
            await reply({
              ...r.fields,
              'status': 'ended',
              'reason': reason.name,
              'cleanup': cleanup,
            });
            final end =
                await client.awaitWordTerminal(r) as WordDisplayTerminal;
            expect(end.reason, reason);
            expect(end.uncertain, cleanup == 'uncertain');
            if (reason == WordDisplayEnd.exposure) {
              expect(end.failure!.code, 'vault_recovery_screenshot_exposure');
            }
          }
        }
        for (final failure in WordDisplayFailureCode.values) {
          await reply({...r.fields, 'status': 'failed', 'code': failure.name});
          expect(
            (await client.consumeWords(r) as WordDisplayFailure).code,
            failure,
          );
        }
      }
    },
  );
  test('predecode cap, error envelopes, null, malformed and detached replies fail without mutating borrows', () async {
    for (final raw in <ByteData?>[
      null,
      ByteData(4097),
      ByteData(1),
      codec.encodeErrorEnvelope(
        code: 'denied',
        message: 'provider-private',
        details: words(request),
      ),
      codec.encodeSuccessEnvelope(words(request)),
    ]) {
      final held = Completer<ByteData?>();
      final before = raw == null
          ? null
          : Uint8List.fromList(
              raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
            );
      messenger.setMockMessageHandler(
        credentialChannelName,
        (_) => held.future,
      );
      final pending = client.consumeWords(request);
      final assertion = expectLater(pending, throwsA(isA<CredentialFailure>()));
      if (raw != null &&
          raw.lengthInBytes > 1 &&
          raw.getUint8(0) == 0 &&
          raw.lengthInBytes < 4096) {
        client.dispose();
      }
      held.complete(raw?.asUnmodifiableView());
      await assertion;
      if (raw != null) {
        expect(
          raw.buffer.asUint8List(raw.offsetInBytes, raw.lengthInBytes),
          before,
        );
      }
    }
  });
}
