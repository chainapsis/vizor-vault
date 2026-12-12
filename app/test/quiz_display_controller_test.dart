import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/credential_operation_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/quiz_display_contract.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/recovery/state/quiz_display_controller.dart';
import 'package:vizor_vault/features/recovery/state/word_display_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/state/setup_flow_controller.dart';

import 'setup_backup_flow_test.dart' show BackupClient, flush;
import 'support/quiz_display_actor.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final choose in [false, true]) {
    test(
      'native inactive before the cover event suspends Q without cancelling or replay; choose=$choose',
      () async {
        final native = QuizDisplayActor();
        if (choose) {
          native.heldAnswer = Completer<QuizDisplayReply>();
        } else {
          native.heldAdvance = Completer<QuizDisplayReply>();
        }
        final suspended = <SetupFlowSnapshot>[];
        final quiz = QuizDisplayController(
          client: native,
          initial: quizFrame(),
          isCurrent: () => true,
          cancelNative: native.cancel,
          onFailure: (_) async => fail('Unexpected failure'),
          onComplete: (_) => fail('Not terminal'),
          onSuspended: (frame) async => suspended.add(frame),
        );
        final first = quiz.run();
        if (choose) await first;
        final pending = choose ? quiz.choose(1) : first;
        (choose ? native.heldAnswer! : native.heldAdvance!).complete(
          const QuizDisplayRejected(WordDisplayFailureCode.inactive),
        );
        await pending;
        await flush();
        expect(native.cancellations, 0);
        expect(quiz.choices, isNull);
        expect(suspended, hasLength(1));
        expect(native.advances, 1);
        expect(native.answers, choose ? 1 : 0);
        quiz.dispose();
        await native.dispose();
      },
    );
  }

  for (final continued in [false, true]) {
    test(
      'W handoff joins both receipts and preserves its suspended parent; continued=$continued',
      () async {
        final native = QuizDisplayActor()
          ..holdTerminal = true
          ..heldRelease = Completer<QuizDisplayReply>();
        final words = WordDisplayController(
          native,
          WordDisplayRequest.setup('b' * 64, 7, 10),
          cancelNative: native.cancel,
          isCurrent: () => true,
        );
        final running = words.run();
        await flush();
        final payload = words.words!;
        var joined = false;
        final handoff = words.releaseForQuiz(native);
        final assertion = expectLater(
          handoff,
          throwsA(isA<SetupDisplaySuspended>()),
        );
        handoff.then<void>(
          (_) => joined = true,
          onError: (Object _) => joined = true,
        );
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        native.end(
          continued ? WordDisplayEnd.continued : WordDisplayEnd.suspended,
        );
        await flush();
        expect(joined, isFalse);
        native.heldRelease!.complete(
          continued
              ? const SetupWordsRetired(false)
              : const QuizDisplayRejected(WordDisplayFailureCode.staleRead),
        );
        await assertion;
        await running;
        expect(payload.disposed, isTrue);
        expect(native.cancellations, 0);
        expect(native.releases, 1);
        words.dispose();
        await native.dispose();
      },
    );
  }

  for (final order in [true, false]) {
    test(
      'W joins both actual wiped exchange Futures, terminal first=$order',
      () async {
        final native = BackupClient();
        final flow = SetupFlowController(native);
        final run = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
        await flush();
        native.next = native.receipt(SetupFlowPhase.backupIntroduction, 3);
        await flow.continueFlow();
        native.next = native.receipt(SetupFlowPhase.wordsReady, 4);
        await flow.continueBackup(SetupBackupAction.revealWords);
        final frame = flow.publicFrame!;
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final client = PlatformCredentialOperationClient();
        const codec = StandardMethodCodec();
        final end = Completer<ByteData?>(), advance = Completer<ByteData?>();
        final packets = <String, ByteData>{};
        final request = WordDisplayRequest.setup(
          frame.id,
          frame.generation,
          frame.revision!,
        );
        messenger.setMockMessageHandler(credentialChannelName, (data) async {
          final call = codec.decodeMethodCall(data!);
          packets[call.method] = data;
          return switch (call.method) {
            'wordDisplay.setup.awaitTerminal' => end.future,
            'wordDisplay.setup.advance' => advance.future,
            _ => codec.encodeSuccessEnvelope({
              ...request.fields,
              'status': 'words',
              'words': List.filled(24, 'fixture'),
            }),
          };
        });
        final words = WordDisplayController(
          client,
          request,
          cancelNative: flow.cancel,
          isCurrent: () => flow.ownsWordDisplay(frame),
        );
        final wordRun = words.run();
        await flush();
        final owner = words.words!;
        native.next = SetupFlowSnapshot(
          id: frame.id,
          generation: frame.generation,
          revision: 5,
          phase: SetupFlowPhase.quizReady,
          round: 1,
          triesLeft: 3,
        );
        // The old public action must never bypass the coordinator.
        await flow.continueBackup(SetupBackupAction.beginQuiz);
        expect(native.actions, [SetupBackupAction.revealWords]);
        final start = flow.startQuiz(frame, () => words.releaseForQuiz(client));
        expect(owner.disposed, isTrue);
        await flush();
        void deliverEnd() => end.complete(
          codec.encodeSuccessEnvelope({
            ...request.fields,
            'status': 'ended',
            'reason': 'continued',
            'cleanup': 'settled',
          }),
        );
        void deliverAdvance() => advance.complete(
          codec.encodeSuccessEnvelope({
            ...request.fields,
            'status': 'retired',
            'cleanup': 'settled',
          }),
        );
        (order ? deliverEnd : deliverAdvance)();
        await flush();
        expect(native.actions, [SetupBackupAction.revealWords]);
        (order ? deliverAdvance : deliverEnd)();
        await start;
        expect(native.actions.last, SetupBackupAction.beginQuiz);
        for (final packet in packets.values) {
          expect(
            packet.buffer.asUint8List().every((byte) => byte == 0),
            isTrue,
          );
        }
        expect((await wordRun).reason, WordDisplayEnd.continued);
        words.dispose();
        client.dispose();
        messenger.setMockMessageHandler(credentialChannelName, null);
        final cancel = flow.cancel();
        await flush();
        await cancel;
        await run;
        flow.dispose();
      },
    );
  }

  test('W timeout cancels the exact parent and never begins Q', () async {
    final native = BackupClient();
    final flow = SetupFlowController(native);
    final run = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
    final failed = expectLater(run, throwsA(isA<NativeFailure>()));
    await flush();
    native.next = native.receipt(SetupFlowPhase.backupIntroduction, 3);
    await flow.continueFlow();
    native.next = native.receipt(SetupFlowPhase.wordsReady, 4);
    await flow.continueBackup(SetupBackupAction.revealWords);
    final frame = flow.publicFrame!;
    final client = QuizDisplayActor()..holdTerminal = true;
    final words = WordDisplayController(
      client,
      WordDisplayRequest.setup(frame.id, frame.generation, frame.revision!),
      cancelNative: flow.cancel,
      isCurrent: () => flow.ownsWordDisplay(frame),
    );
    final wordRun = words.run();
    await flush();
    final start = flow.startQuiz(frame, () => words.releaseForQuiz(client));
    await start;
    await failed;
    expect(native.actions, [SetupBackupAction.revealWords]);
    expect(native.cancellations, 1);
    client.end(WordDisplayEnd.cancelled);
    await wordRun;
    words.dispose();
    flow.dispose();
    await client.dispose();
  });

  test('beginQuiz product invocation has one coordinator source call site', () {
    final files = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'));
    final calls = <String>[];
    for (final file in files) {
      if (RegExp(
        r'\.continueBackup\(\s*frame,\s*SetupBackupAction\.beginQuiz\s*\)',
      ).hasMatch(file.readAsStringSync())) {
        calls.add(file.path);
      }
    }
    expect(calls, ['lib/features/setup/state/setup_flow_controller.dart']);
  });

  test('failed beginQuiz cancels once after successful W joins', () async {
    final native = BackupClient();
    final flow = SetupFlowController(native);
    final run = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
    final failed = expectLater(run, throwsA(isA<NativeFailure>()));
    await flush();
    native.next = native.receipt(SetupFlowPhase.backupIntroduction, 3);
    await flow.continueFlow();
    native.next = native.receipt(SetupFlowPhase.wordsReady, 4);
    await flow.continueBackup(SetupBackupAction.revealWords);
    native.backupFailure = const NativeFailure('vault_unavailable');
    bool joined = false;
    await flow.startQuiz(flow.publicFrame!, () async {
      joined = true;
    });
    await failed;
    expect(joined, isTrue);
    expect(native.cancellations, 1);
    expect(
      native.actions.where((a) => a == SetupBackupAction.beginQuiz).length,
      1,
    );
    flow.dispose();
  });

  for (final phase in [SetupFlowPhase.failed, SetupFlowPhase.cancelled]) {
    test('Q ${phase.name} keeps exposure cause with uncertain erase', () async {
      final native = BackupClient();
      final flow = SetupFlowController(native);
      final run = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
      final failed = expectLater(
        run,
        throwsA(
          isA<NativeFailure>().having(
            (e) => e.code,
            'specific cause',
            'vault_recovery_screenshot_exposure',
          ),
        ),
      );
      await flush();
      final frame = flow.publicFrame!;
      native.terminations[frame.generation]!.complete(
        SetupFlowSnapshot(
          id: frame.id,
          generation: frame.generation,
          revision: 3,
          phase: phase,
          code: phase == SetupFlowPhase.failed
              ? 'vault_recovery_screenshot_exposure'
              : null,
          quizEnd: SetupQuizEnd.exposure,
          quizCleanupUncertain: true,
        ),
      );
      await failed;
      expect(flow.cleanupUncertain, isTrue);
      flow.dispose();
    });
  }

  test(
    'native exposure during local failure cleanup keeps the cause and fence',
    () async {
      final native = BackupClient();
      final flow = SetupFlowController(native);
      final run = flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain);
      final failed = expectLater(
        run,
        throwsA(
          isA<NativeFailure>().having(
            (e) => e.code,
            'native cause',
            'vault_recovery_screenshot_exposure',
          ),
        ),
      );
      await flush();
      native.next = native.receipt(SetupFlowPhase.backupIntroduction, 3);
      await flow.continueFlow();
      native.next = native.receipt(SetupFlowPhase.wordsReady, 4);
      await flow.continueBackup(SetupBackupAction.revealWords);
      final words = flow.publicFrame!;
      native.next = SetupFlowSnapshot(
        id: words.id,
        generation: words.generation,
        revision: 5,
        phase: SetupFlowPhase.quizReady,
        round: 1,
        triesLeft: 3,
      );
      await flow.startQuiz(words, () async {});
      final initial = flow.publicFrame!;
      native.cancellation = SetupFlowSnapshot(
        id: words.id,
        generation: words.generation,
        revision: 6,
        phase: SetupFlowPhase.cancelled,
        quizEnd: SetupQuizEnd.exposure,
        quizCleanupUncertain: true,
      );
      await flow.failQuiz(initial, const NativeFailure('recovery_unavailable'));
      await failed;
      expect(flow.cleanupUncertain, isTrue);
      expect(native.cancellations, 1);
      flow.dispose();
    },
  );

  testWidgets('all 24 answers finish only through the last advance', (
    tester,
  ) async {
    final native = QuizDisplayActor();
    SetupFlowSnapshot? terminal;
    final quiz = QuizDisplayController(
      client: native,
      initial: quizFrame(),
      isCurrent: () => true,
      cancelNative: native.cancel,
      onFailure: (_) async => fail('valid complete quiz'),
      onComplete: (f) => terminal = f,
    );
    await quiz.run();
    for (var round = 1; round <= 24; round++) {
      expect(quiz.frame.round, round);
      expect(terminal, isNull);
      await quiz.choose(1);
      expect(terminal, isNull);
      await tester.pump(const Duration(milliseconds: 260));
    }
    expect(native.answers, 24);
    expect(native.advances, 25);
    expect(terminal?.phase, SetupFlowPhase.backupConfirmed);
    quiz.dispose();
    await native.dispose();
  });

  for (final feedback in QuizFeedback.values) {
    testWidgets('one answer and ordered successor after ${feedback.name}', (
      tester,
    ) async {
      final native = QuizDisplayActor()..feedback = feedback;
      final failures = <NativeFailure>[];
      final quiz = QuizDisplayController(
        client: native,
        initial: quizFrame(),
        isCurrent: () => true,
        cancelNative: native.cancel,
        onFailure: (failure) async => failures.add(failure),
        onComplete: (_) {},
      );
      await quiz.run();
      final owner = quiz.choices!;
      await quiz.choose(1);
      await quiz.choose(2);
      expect(native.answers, 1);
      expect(quiz.frame.revision, 10);
      expect(
        quiz.choices,
        feedback == QuizFeedback.correct ? same(owner) : isNull,
      );
      expect(owner.disposed, feedback == QuizFeedback.wrong);
      expect(quiz.selected, feedback == QuizFeedback.correct ? 1 : isNull);
      expect(quiz.answer?.feedback, feedback);
      await tester.pump(
        Duration(milliseconds: feedback == QuizFeedback.correct ? 260 : 520),
      );
      expect(owner.disposed, isTrue);
      expect(quiz.selected, isNull);
      expect(quiz.answer, isNull);
      expect(quiz.frame.revision, 11);
      expect(quiz.frame.round, feedback == QuizFeedback.correct ? 2 : 1);
      expect(quiz.frame.triesLeft, feedback == QuizFeedback.correct ? 3 : 2);
      expect(failures, isEmpty);
      await quiz.close();
      quiz.dispose();
      await native.dispose();
    });
  }

  testWidgets('Q advance timeout cancels and disposes its late owner', (
    tester,
  ) async {
    final pending = Completer<QuizDisplayReply>();
    final native = QuizDisplayActor()..heldAdvance = pending;
    int failures = 0;
    final quiz = QuizDisplayController(
      client: native,
      initial: quizFrame(),
      isCurrent: () => true,
      cancelNative: native.cancel,
      onFailure: (_) async {
        failures++;
        await native.cancel();
      },
      onComplete: (_) => fail('late terminal'),
    );
    final run = quiz.run();
    await tester.pump(const Duration(seconds: 5));
    await run;
    expect(failures, 1);
    expect(native.cancellations, 1);
    final late = publicQuizChoices(quizFrame());
    pending.complete(late);
    await tester.pump();
    expect(late.choices.disposed, isTrue);
    expect(quiz.choices, isNull);
    quiz.dispose();
    await native.dispose();
  });

  testWidgets(
    'cover during feedback disposes choices and suspends without replaying the answer',
    (tester) async {
      final native = QuizDisplayActor();
      final suspended = <SetupFlowSnapshot>[];
      final quiz = QuizDisplayController(
        client: native,
        initial: quizFrame(),
        isCurrent: () => true,
        cancelNative: native.cancel,
        onFailure: (_) async {},
        onComplete: (_) => fail('covered terminal'),
        onSuspended: (frame) async => suspended.add(frame),
      );
      await quiz.run();
      final owner = quiz.choices!;
      await quiz.choose(1);
      native.covers.add(const PrivacyCover(2, 1, PrivacyState.empty));
      await tester.pump(const Duration(seconds: 1));
      expect(owner.disposed, isTrue);
      expect(quiz.selected, isNull);
      expect(native.cancellations, 0);
      expect(native.advances, 1);
      expect(native.answers, 1);
      expect(suspended.single.revision, quizFrame().revision);
      quiz.dispose();
      await native.dispose();
    },
  );

  testWidgets(
    'transient resume waits for an accepted in-flight answer without replay',
    (tester) async {
      final native = QuizDisplayActor()
        ..heldAnswer = Completer<QuizDisplayReply>();
      final suspended = <SetupFlowSnapshot>[];
      final quiz = QuizDisplayController(
        client: native,
        initial: quizFrame(),
        isCurrent: () => true,
        cancelNative: native.cancel,
        onFailure: (_) async => fail('Unexpected failure'),
        onComplete: (_) => fail('Not terminal'),
        onSuspended: (frame) async => suspended.add(frame),
      );
      await quiz.run();
      final owner = quiz.choices!;
      final answer = quiz.choose(1);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      expect(owner.disposed, isTrue);
      expect(suspended, isEmpty);
      binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      native.heldAnswer!.complete(const QuizAnswered(QuizFeedback.wrong, 2));
      await answer;
      await tester.pump(const Duration(seconds: 1));
      expect(suspended, hasLength(1));
      expect(native.answers, 1);
      expect(native.advances, 1);
      expect(native.cancellations, 0);
      expect(quiz.choices, isNull);
      expect(quiz.canChoose, isFalse);
      quiz.dispose();
      await native.dispose();
    },
  );

  for (final background in [false, true]) {
    testWidgets(
      'late one-use choices after transient are disposed; background=$background',
      (tester) async {
        final native = QuizDisplayActor()
          ..heldAdvance = Completer<QuizDisplayReply>();
        final suspended = <SetupFlowSnapshot>[];
        final quiz = QuizDisplayController(
          client: native,
          initial: quizFrame(),
          isCurrent: () => true,
          cancelNative: native.cancel,
          onFailure: (_) async => fail('Unexpected failure'),
          onComplete: (_) => fail('Not terminal'),
          onSuspended: (frame) async => suspended.add(frame),
        );
        final run = quiz.run();
        binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        if (background) {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
        }
        final late = publicQuizChoices(quizFrame());
        native.heldAdvance!.complete(late);
        await run;
        await tester.pump();
        expect(late.choices.disposed, isTrue);
        expect(quiz.choices, isNull);
        expect(native.advances, 1);
        expect(native.cancellations, background ? 1 : 0);
        expect(suspended, hasLength(background ? 0 : 1));
        quiz.dispose();
        await native.dispose();
      },
    );
  }

  for (final exhausted in [true, false]) {
    testWidgets(
      'terminal advance alone publishes ${exhausted ? 'exhaustion' : 'completion'}',
      (tester) async {
        final native = QuizDisplayActor()
          ..feedback = exhausted ? QuizFeedback.wrong : QuizFeedback.correct;
        SetupFlowSnapshot? terminal;
        final quiz = QuizDisplayController(
          client: native,
          initial: quizFrame(round: exhausted ? 1 : 24, tries: 1),
          isCurrent: () => true,
          cancelNative: native.cancel,
          onFailure: (_) async => fail('valid terminal'),
          onComplete: (frame) => terminal = frame,
        );
        await quiz.run();
        await quiz.choose(1);
        expect(terminal, isNull);
        await tester.pump(Duration(milliseconds: exhausted ? 520 : 260));
        expect(
          terminal?.phase,
          exhausted
              ? SetupFlowPhase.backupExhausted
              : SetupFlowPhase.backupConfirmed,
        );
        expect(quiz.choices, isNull);
        expect(quiz.selected, isNull);
        quiz.dispose();
        await native.dispose();
      },
    );
  }
}
