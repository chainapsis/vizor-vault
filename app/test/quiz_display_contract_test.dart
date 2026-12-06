import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_operation_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/quiz_display_contract.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';

import 'support/quiz_display_actor.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final q = jsonDecode(
    File('../fixtures/app/quiz_display_v1.json').readAsStringSync(),
  ) as Map;
  final w = jsonDecode(
    File('../fixtures/app/setup_display_advance_v1.json').readAsStringSync(),
  ) as Map;
  Object? copy(Object? value) => jsonDecode(jsonEncode(value));
  for (final (fixture, kind) in [
    (q, QuizReplyKind.advance),
    (w, QuizReplyKind.retireWords),
  ]) {
    for (final raw in fixture['validCases'] as List) {
      final c = raw as Map;
      test('closed fixture ${fixture['schema']} ${c['name']}', () {
        final request = Map<String, Object>.from(c['request'] as Map)
          ..remove('slot');
        final value = copy(c['reply']) as Map;
        final choices = value['choices'] as List?;
        final reply = QuizDisplayReply.parse(
          value,
          request,
          c['method'] == 'quizDisplay.setup.choose'
              ? QuizReplyKind.answer
              : kind,
        );
        if (reply is QuizChoices) reply.choices.dispose();
        expect(value, isEmpty);
        if (choices != null) {
          expect(choices.every((word) => word == null), isTrue);
        }
      });
    }
    for (final raw in fixture['failureCases'] as List) {
      final c = raw as Map;
      test('closed failure ${fixture['schema']} ${c['name']}', () {
        final value = copy(c['reply']);
        final reply = QuizDisplayReply.parse(
          value,
          Map<String, Object>.from(c['request']),
          kind,
        );
        expect(reply, isA<QuizDisplayRejected>());
        expect((reply as QuizDisplayRejected).code.name, c['name']);
      });
    }
  }
  for (final raw in q['malformedReplies'] as List) {
    final c = raw as Map;
    test('malformed Q fixture ${c['name']}', () {
      final base = c['base'] == 'failure'
          ? (q['failureCases'] as List).first
          : (q['validCases'] as List).singleWhere(
              (v) => v['name'] == c['base'],
            );
      final value = Map<Object?, Object?>.from(copy(base['reply']) as Map)
        ..addAll(copy(c['patch']) as Map);
      final kind = base['method'] == 'quizDisplay.setup.choose'
          ? QuizReplyKind.answer
          : QuizReplyKind.advance;
      final request = Map<String, Object>.from(base['request'])..remove('slot');
      expect(
        () => QuizDisplayReply.parse(value, request, kind),
        throwsA(isA<NativeFailure>()),
      );
      expect(value, isEmpty);
    });
  }
  test('paired Q termination receipt preserves cause and cleanup fence', () {
    for (final raw in q['terminalReceipts'] as List) {
      final value = copy(raw) as Map;
      final frame = SetupFlowSnapshot.parse(value, 'b' * 64, generation: 7);
      expect(frame.quizEnd?.name, value['quizEnd']);
      expect(frame.quizCleanupUncertain, value['cleanup'] == 'uncertain');
      for (final missing in ['quizEnd', 'cleanup']) {
        final invalid = Map.of(value)..remove(missing);
        expect(
          () => SetupFlowSnapshot.parse(invalid, 'b' * 64),
          throwsA(isA<NativeFailure>()),
        );
      }
    }
  });

  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const codec = StandardMethodCodec();
  late PlatformCredentialOperationClient client;
  setUp(() {
    client = PlatformCredentialOperationClient();
  });
  tearDown(() {
    client.dispose();
    messenger.setMockMessageHandler(credentialChannelName, null);
  });

  test('all Q commands wipe owned request before returning; borrowed reply is unchanged', () async {
    final p = QuizDisplayRequest(quizFrame());
    for (final kind in QuizReplyKind.values) {
      final raw = kind == QuizReplyKind.answer
          ? {
              ...p.fields,
              'status': 'answered',
              'feedback': 'correct',
              'triesLeft': 3,
            }
          : kind == QuizReplyKind.retireWords
          ? {
              ...(w['request'] as Map),
              'status': 'retired',
              'cleanup': 'settled',
            }
          : {
              ...p.fields,
              'phase': 'quizReady',
              'triesLeft': 3,
              'status': 'choices',
              'choices': quizCanaries,
            };
      final encoded = codec.encodeSuccessEnvelope(raw);
      final before = encoded.buffer.asUint8List().toList();
      ByteData? owned;
      messenger.setMockMessageHandler(credentialChannelName, (data) async {
        owned = data;
        final call = codec.decodeMethodCall(data!);
        expect(
          call.method,
          kind == QuizReplyKind.answer
              ? 'quizDisplay.setup.choose'
              : 'wordDisplay.setup.advance',
        );
        expect(
          (call.arguments as Map).containsKey('slot'),
          kind == QuizReplyKind.answer,
        );
        return encoded.asUnmodifiableView();
      });
      final reply = switch (kind) {
        QuizReplyKind.answer => await client.chooseQuiz(p, 1),
        QuizReplyKind.advance => await client.advanceQuiz(p),
        QuizReplyKind.retireWords => await client.retireSetupWords(
          WordDisplayRequest.setup('b' * 64, 7, 9),
        ),
      };
      expect(owned!.buffer.asUint8List().every((b) => b == 0), isTrue);
      expect(encoded.buffer.asUint8List(), before);
      if (reply is QuizChoices) reply.choices.dispose();
    }
  });
  test('cap, error envelope and stale correlation fail closed without provider text', () async {
    final p = QuizDisplayRequest(quizFrame());
    for (final raw in [
      ByteData(4097),
      codec.encodeErrorEnvelope(code: 'provider-private'),
      codec.encodeSuccessEnvelope({
        ...p.fields,
        'id': 'c' * 64,
        'status': 'failed',
        'code': 'denied',
      }),
    ]) {
      messenger.setMockMessageHandler(
        credentialChannelName,
        (_) async => raw.asUnmodifiableView(),
      );
      await expectLater(
        client.advanceQuiz(p),
        throwsA(isA<CredentialFailure>()),
      );
    }
  });
  test(
    'readSetupFlow never supplies a post-quiz frame before terminal advance',
    () async {
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final owner = quizFrame();
      final recovery = PlatformRecoveryClient();
      for (final phase in ['backupConfirmed', 'backupExhausted']) {
        messenger.setMockMethodCallHandler(
          channel,
          (_) async => {
            'version': 1,
            'id': owner.id,
            'generation': owner.generation,
            'revision': owner.revision! + 1,
            'phase': phase,
          },
        );
        await expectLater(recovery.read(owner), throwsA(isA<NativeFailure>()));
      }
      messenger.setMockMethodCallHandler(channel, null);
    },
  );
}
