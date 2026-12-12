import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/quiz_display_contract.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/recovery/screens/word_display_screen.dart';
import 'package:vizor_vault/features/recovery/screens/quiz_display_screen.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/setup/state/setup_flow_controller.dart';

import 'setup_backup_flow_test.dart' show flush;
import 'support/custody_fakes.dart';
import 'support/credential_operation_actor.dart';
import 'support/quiz_display_actor.dart';
import 'support/word_display_actor.dart';

class _Setup extends RecordingRecoveryService {
  _Setup({this.quizRound = 1, this.quizTries = 3});
  final int quizRound, quizTries;
  final resumes = <SetupFlowSnapshot>[];
  int cancellations = 0;
  bool refuseBeginQuiz = false;
  int inactiveResumes = 0;
  Completer<SetupFlowSnapshot>? heldResume;
  SetupFlowSnapshot frame(SetupFlowSnapshot old, SetupFlowPhase phase) =>
      SetupFlowSnapshot(
        id: old.id,
        generation: old.generation,
        revision: old.revision! + 1,
        phase: phase,
        round: phase == SetupFlowPhase.quizReady
            ? old.round ?? quizRound
            : null,
        triesLeft: phase == SetupFlowPhase.quizReady
            ? old.triesLeft ?? quizTries
            : null,
      );
  @override
  Future<SetupFlowSnapshot> continueFlow(
    SetupFlowSnapshot old,
    SetupCredentialMethod method,
    bool useBiometrics,
  ) async => frame(old, SetupFlowPhase.backupIntroduction);
  @override
  Future<SetupFlowSnapshot> continueBackup(
    SetupFlowSnapshot old,
    SetupBackupAction action,
  ) async {
    if (action == SetupBackupAction.beginQuiz && refuseBeginQuiz) {
      throw const NativeFailure('vault_inactive');
    }
    return frame(
      old,
      action == SetupBackupAction.beginQuiz
          ? SetupFlowPhase.quizReady
          : SetupFlowPhase.wordsReady,
    );
  }

  @override
  Future<SetupFlowSnapshot> resumeDisplay(SetupFlowSnapshot old) async {
    resumes.add(old);
    if (inactiveResumes > 0) {
      inactiveResumes--;
      throw const NativeFailure('vault_inactive');
    }
    return heldResume?.future ?? frame(old, old.phase);
  }

  @override
  Future<SetupFlowSnapshot> cancel(SetupFlowSnapshot old) {
    cancellations++;
    return super.cancel(old);
  }
}

class _Words implements WordDisplayClient {
  bool Function()? covered;
  int blockedReads = 0;
  @override
  PrivacyCover? wordPrivacy;
  final covers = StreamController<PrivacyCover>.broadcast(sync: true);
  final terminals = <int, Completer<WordDisplayReply>>{};
  final reads = <WordDisplayRequest>[];
  final payloads = <OwnedWordDisplay>[];
  @override
  Stream<PrivacyCover> get privacyCovers => covers.stream;
  @override
  Future<WordDisplayReply> awaitWordTerminal(WordDisplayRequest request) {
    if (covered?.call() == true) {
      blockedReads++;
      return Future.value(
        const WordDisplayFailure(WordDisplayFailureCode.inactive),
      );
    }
    return terminals
        .putIfAbsent(request.revision!, Completer<WordDisplayReply>.new)
        .future;
  }

  @override
  Future<WordDisplayReply> consumeWords(WordDisplayRequest request) async {
    if (covered?.call() == true) {
      blockedReads++;
      return const WordDisplayFailure(WordDisplayFailureCode.inactive);
    }
    reads.add(request);
    final words = publicWordDisplay(request);
    payloads.add(words);
    return words;
  }

  Future<void> dispose() async {
    for (final terminal in terminals.values) {
      if (!terminal.isCompleted) {
        terminal.complete(const WordDisplayTerminal(WordDisplayEnd.cancelled));
      }
    }
    await covers.close();
  }
}

class _CoveredQuiz extends QuizDisplayActor {
  _CoveredQuiz(this.privacy);
  final PrivacyCoverController privacy;
  int blockedReads = 0;
  @override
  Future<QuizDisplayReply> advanceQuiz(QuizDisplayRequest request) {
    if (privacy.covered) {
      blockedReads++;
      return Future.value(
        const QuizDisplayRejected(WordDisplayFailureCode.inactive),
      );
    }
    return super.advanceQuiz(request);
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final announcements = <String>[];
  setUp(() {
    announcements.clear();
    binding.defaultBinaryMessenger.setMockDecodedMessageHandler(
      SystemChannels.accessibility,
      (event) async {
        if (event is Map && event['type'] == 'announce') {
          announcements.add((event['data'] as Map)['message'] as String);
        }
        return null;
      },
    );
  });
  tearDown(() {
    binding.defaultBinaryMessenger.setMockDecodedMessageHandler(
      SystemChannels.accessibility,
      null,
    );
  });
  for (final quiz in [false, true]) {
    for (final (initialCover, unknownLifecycle) in [
      (false, false),
      (true, false),
      (true, true),
    ]) {
      testWidgets(
        'setup read waits for actual privacy release; quiz=$quiz initialCover=$initialCover unknownLifecycle=$unknownLifecycle',
        (tester) async {
          if (unknownLifecycle) {
            expect(tester.binding.lifecycleState, isNull);
          } else {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
          }
          final credentials = CredentialOperationActor();
          final privacy = PrivacyCoverController(
            credentials,
            clearInput: () {},
          );
          const cover = PrivacyCover(1, 1, PrivacyState.empty);
          credentials.covers.add(cover);
          if (!initialCover) await privacy.acknowledgeFrame(cover);
          final native = _Setup();
          final flow = SetupFlowController(native);
          final words = _Words()..covered = () => privacy.covered;
          final choices = _CoveredQuiz(privacy);
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            flow.dispose();
            privacy.dispose();
            await words.dispose();
            await choices.dispose();
            await credentials.dispose();
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
          });
          flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain).ignore();
          await flush();
          await flow.continueFlow();
          await flow.continueBackup(SetupBackupAction.revealWords);
          if (quiz) await flow.startQuiz(flow.publicFrame!, () async {});
          final original = flow.publicFrame!;
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: AppPrivacyScope(
                privacy: privacy,
                child: ListenableBuilder(
                  listenable: flow,
                  builder: (_, _) {
                    final frame = flow.publicFrame;
                    if (frame == null) return const SizedBox.shrink();
                    return quiz
                        ? SetupQuizDisplayScreen(
                            key: ValueKey(frame.revision),
                            client: choices,
                            flow: flow,
                            frame: frame,
                            onBack: null,
                          )
                        : SetupWordDisplayScreen(
                            key: ValueKey(frame.revision),
                            client: words,
                            flow: flow,
                            frame: frame,
                            onBack: null,
                          );
                  },
                ),
              ),
            ),
          );
          await tester.pump();
          expect(
            find.text(
              'You can turn this on later in Settings › Unlock method.',
            ),
            findsNothing,
            reason:
                'The lock-method note must not follow the word/quiz display',
          );
          if (!initialCover) {
            await tester.pumpAndSettle();
            privacy.setForeground(false);
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            if (!quiz) {
              words.terminals[original.revision]!.complete(
                const WordDisplayTerminal(WordDisplayEnd.suspended),
              );
            }
            await tester.pump();
            privacy.setForeground(true);
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
            for (var i = 0; i < 4; i++) {
              await tester.pump();
              await tester.runAsync(() => Future<void>.delayed(Duration.zero));
            }
          }
          expect(privacy.covered, isTrue);
          expect(announcements, isEmpty);
          expect(
            words.blockedReads + choices.blockedReads,
            0,
            reason: 'Native rejects awaitTerminal, consume and quiz advance while its cover is held',
          );
          expect(native.cancellations, 0);
          expect(
            quiz ? choices.advances : words.reads.length,
            initialCover ? 0 : 1,
          );
          await privacy.acknowledgeFrame(cover);
          await tester.pumpAndSettle();
          expect(privacy.covered, isFalse);
          expect(native.cancellations, 0);
          expect(
            quiz ? choices.advances : words.reads.length,
            initialCover ? 1 : 2,
          );
          expect(flow.publicFrame!.id, original.id);
          expect(flow.publicFrame!.generation, original.generation);
          expect(
            flow.publicFrame!.revision,
            original.revision! + (initialCover ? 0 : 1),
          );
          expect(
            quiz
                ? choices.lastChoices!.choices.disposed
                : words.payloads.last.disposed,
            isFalse,
          );
          expect(
            find.text(
              'You can turn this on later in Settings › Unlock method.',
            ),
            findsNothing,
          );
          final expected = quiz
              ? 'Select word 1. 3 wrong picks left.'
              : 'Your secret passphrase is shown again.';
          expect(announcements, initialCover ? isEmpty : [expected]);
          await privacy.acknowledgeFrame(cover);
          await tester.pump();
          expect(announcements, initialCover ? isEmpty : [expected]);
          await flow.cancel();
        },
      );
    }
  }
  test('concurrent resume waits for the active transition before reporting success', () async {
    final native = _Setup();
    final flow = SetupFlowController(native);
    addTearDown(flow.dispose);
    flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain).ignore();
    await flush();
    await flow.continueFlow();
    await flow.continueBackup(SetupBackupAction.revealWords);
    final original = flow.publicFrame!;
    final held = native.heldResume = Completer<SetupFlowSnapshot>();
    final first = flow.resumeDisplay(original);
    var secondSettled = false;
    final second = flow.resumeDisplay(original).then((value) {
      secondSettled = true;
      return value;
    });
    await flush();
    final settledBeforeReply = secondSettled;
    native.heldResume = null;
    held.completeError(const NativeFailure('vault_inactive'));
    expect(await first, isFalse);
    expect(await second, isTrue);
    expect(
      settledBeforeReply,
      isFalse,
      reason: 'A skipped native call cannot acknowledge a resumed display',
    );
    expect(native.resumes, hasLength(2));
    expect(flow.publicFrame!.revision, original.revision! + 1);
    expect(native.cancellations, 0);
    await flow.cancel();
  });
  for (final choose in [false, true]) {
    for (final dartCoverFirst in [false, true]) {
      testWidgets(
        'queued quiz suspension refreshes the retained round without replay; '
        'choose=$choose dartCoverFirst=$dartCoverFirst',
        (tester) async {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          final native = _Setup(quizRound: 7, quizTries: 2)
            ..inactiveResumes = dartCoverFirst ? 0 : 1;
          final flow = SetupFlowController(native);
          final actor = QuizDisplayActor();
          final pending = Completer<QuizDisplayReply>();
          if (choose) {
            actor.heldAnswer = pending;
          } else {
            actor.heldAdvance = pending;
          }
          addTearDown(() async {
            flow.dispose();
            await actor.dispose();
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
          });
          flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain).ignore();
          await flush();
          await flow.continueFlow();
          await flow.continueBackup(SetupBackupAction.revealWords);
          await flow.startQuiz(flow.publicFrame!, () async {});
          final original = flow.publicFrame!;
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: ListenableBuilder(
                listenable: flow,
                builder: (_, _) {
                  final frame = flow.publicFrame;
                  if (frame == null) return const SizedBox.shrink();
                  return SetupQuizDisplayScreen(
                    key: ValueKey(frame.revision),
                    client: actor,
                    flow: flow,
                    frame: frame,
                    onBack: null,
                  );
                },
              ),
            ),
          );
          await tester.pumpAndSettle();
          final oldChoices = actor.lastChoices?.choices;
          if (choose) {
            await tester.tap(
              find.byKey(ValueKey(('quiz-option', original.revision, 1))),
            );
            await tester.pump();
          }
          expect(actor.answers, choose ? 1 : 0);
          if (dartCoverFirst) {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            await tester.pump();
          }
          expect(
            native.resumes,
            isEmpty,
            reason: 'Wait for the queued exchange to drain',
          );
          pending.complete(
            const QuizDisplayRejected(WordDisplayFailureCode.inactive),
          );
          await tester.pump();
          await flush();
          if (!dartCoverFirst) {
            // Native cover can precede Flutter lifecycle delivery. Its public
            // resume rejection must defer until an explicit foreground event.
            expect(native.resumes, hasLength(1));
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.inactive,
            );
            await tester.pump();
          }
          expect(flow.publicFrame, same(original));
          expect(native.cancellations, 0);
          expect(oldChoices?.disposed, choose ? isTrue : isNull);
          for (final word in quizCanaries) {
            expect(find.text(word), findsNothing);
          }
          actor.heldAdvance = null;
          actor.heldAnswer = null;
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
          await flush();
          await tester.pumpAndSettle();
          final fresh = flow.publicFrame!;
          expect(native.resumes, hasLength(dartCoverFirst ? 1 : 2));
          expect(fresh.id, original.id);
          expect(fresh.generation, original.generation);
          expect(fresh.revision, original.revision! + 1);
          expect(fresh.round, 7);
          expect(fresh.triesLeft, 2);
          expect(native.cancellations, 0);
          expect(actor.advances, 2);
          expect(
            actor.answers,
            choose ? 1 : 0,
            reason: 'Never replay a rejected pick',
          );
          final freshChoices = actor.lastChoices!.choices;
          expect(freshChoices.disposed, isFalse);
          expect(freshChoices, isNot(same(oldChoices)));
          expect([
            for (var i = 0; i < 5; i++) freshChoices.word(i),
          ], unorderedEquals(quizCanaries));
          await tester.pump(const Duration(seconds: 1));
          expect(actor.advances, 2);
          await flow.cancel();
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }
  test('native inactive at the W handoff waits for explicit resume without cancelling or renewing the parent', () async {
    final native = _Setup()
      ..refuseBeginQuiz = true
      ..inactiveResumes = 1;
    final flow = SetupFlowController(native);
    flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain).ignore();
    await flush();
    await flow.continueFlow();
    await flow.continueBackup(SetupBackupAction.revealWords);
    final original = flow.publicFrame!;
    expect(await flow.startQuiz(original, () async {}), isTrue);
    expect(flow.ownsWordDisplay(original), isTrue);
    expect(
      flow.nativeCovered,
      isFalse,
      reason: 'A suspended exchange no longer owns a native presentation',
    );
    expect(native.cancellations, 0);
    expect(await flow.resumeDisplay(original), isFalse);
    expect(flow.nativeCovered, isFalse);
    expect(flow.publicFrame, same(original));
    expect(native.resumes, hasLength(1));
    expect(await flow.resumeDisplay(original), isTrue);
    expect(flow.publicFrame!.generation, original.generation);
    expect(flow.publicFrame!.revision, original.revision! + 1);
    expect(native.resumes, hasLength(2));
    expect(native.cancellations, 0);
    await flow.cancel();
    flow.dispose();
  });
  for (final (quiz, focusOnly) in [
    for (final quiz in [false, true])
      for (final focusOnly in [false, true]) (quiz, focusOnly),
  ]) {
    testWidgets(
      'setup ${quiz ? 'quiz' : 'words'} returns with a fresh display on the same parent; focusOnly=$focusOnly',
      (tester) async {
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );
        final native = _Setup()..inactiveResumes = focusOnly ? 1 : 0;
        final flow = SetupFlowController(native);
        final words = _Words();
        final choices = QuizDisplayActor();
        addTearDown(() async {
          flow.dispose();
          await words.dispose();
          await choices.dispose();
        });
        flow.run(RecoveryMode.create, RecoveryProfile.iosKeychain).ignore();
        await flush();
        await flow.continueFlow();
        await flow.continueBackup(SetupBackupAction.revealWords);
        if (quiz) await flow.startQuiz(flow.publicFrame!, () async {});
        final original = flow.publicFrame!;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: ListenableBuilder(
              listenable: flow,
              builder: (_, _) {
                final frame = flow.publicFrame;
                if (frame == null) return const SizedBox.shrink();
                return quiz
                    ? SetupQuizDisplayScreen(
                        key: ValueKey(frame.revision),
                        client: choices,
                        flow: flow,
                        frame: frame,
                        onBack: null,
                      )
                    : SetupWordDisplayScreen(
                        key: ValueKey(frame.revision),
                        client: words,
                        flow: flow,
                        frame: frame,
                        onBack: null,
                      );
              },
            ),
          ),
        );
        await tester.pumpAndSettle();
        final oldWords = quiz ? null : words.payloads.single;
        final oldChoices = quiz ? choices.lastChoices!.choices : null;
        const cover = PrivacyCover(2, 1, PrivacyState.empty);
        if (focusOnly) {
          if (quiz) {
            choices.wordPrivacy = cover;
            choices.covers.add(cover);
          } else {
            words.wordPrivacy = cover;
            words.covers.add(cover);
          }
        } else {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.inactive,
          );
        }
        if (!quiz) {
          words.terminals[original.revision]!.complete(
            const WordDisplayTerminal(WordDisplayEnd.suspended),
          );
        }
        await tester.pump();
        expect(oldWords?.disposed ?? oldChoices!.disposed, isTrue);
        for (var i = 0; i < 4; i++) {
          await tester.pump();
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        }
        expect(native.resumes, hasLength(focusOnly ? 1 : 0));
        expect(flow.publicFrame, same(original));
        expect(native.cancellations, 0);
        if (focusOnly) {
          // Native republishes the same tuple once window focus returns.
          (quiz ? choices.covers : words.covers).add(cover);
        } else {
          tester.binding.handleAppLifecycleStateChanged(
            AppLifecycleState.resumed,
          );
        }
        await flush();
        for (var i = 0; i < 4; i++) {
          await tester.pump();
          await tester.runAsync(() => Future<void>.delayed(Duration.zero));
        }
        await tester.pumpAndSettle();
        expect(
          native.resumes,
          hasLength(focusOnly ? 2 : 1),
          reason:
              'active=${flow.active} cancelling=${flow.cancelling} owns=${quiz ? flow.ownsQuiz(original) : flow.ownsWordDisplay(original)} phase=${flow.publicFrame?.phase}',
        );
        expect(flow.publicFrame!.id, original.id);
        expect(flow.publicFrame!.generation, original.generation);
        expect(flow.publicFrame!.revision, original.revision! + 1);
        expect(native.cancellations, 0);
        if (quiz) {
          expect(choices.advances, 2);
          expect(choices.answers, 0);
          expect(choices.lastChoices!.choices.disposed, isFalse);
          expect(flow.publicFrame!.round, original.round);
          expect(flow.publicFrame!.triesLeft, original.triesLeft);
        } else {
          expect(words.reads.map((read) => read.revision), [
            original.revision,
            original.revision! + 1,
          ]);
          expect(words.payloads.last.disposed, isFalse);
        }
        await flow.cancel();
        await tester.pumpWidget(const SizedBox.shrink());
      },
    );
  }
}
