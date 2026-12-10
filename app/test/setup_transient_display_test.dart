import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/recovery/screens/word_display_screen.dart';
import 'package:vizor_vault/features/recovery/screens/quiz_display_screen.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/setup/model/setup_lock_options.dart';
import 'package:vizor_vault/features/setup/state/setup_flow_controller.dart';

import 'setup_backup_flow_test.dart' show flush;
import 'support/custody_fakes.dart';
import 'support/quiz_display_actor.dart';
import 'support/word_display_actor.dart';

class _Setup extends RecordingRecoveryService {
  final resumes = <SetupFlowSnapshot>[];
  int cancellations = 0;
  bool refuseBeginQuiz = false;
  int inactiveResumes = 0;
  SetupFlowSnapshot frame(SetupFlowSnapshot old, SetupFlowPhase phase) =>
      SetupFlowSnapshot(
        id: old.id,
        generation: old.generation,
        revision: old.revision! + 1,
        phase: phase,
        biometricNotice: phase == SetupFlowPhase.backupIntroduction
            ? SetupBiometricNotice.later
            : null,
        round: phase == SetupFlowPhase.quizReady ? old.round ?? 1 : null,
        triesLeft: phase == SetupFlowPhase.quizReady
            ? old.triesLeft ?? 3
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
    return frame(old, old.phase);
  }

  @override
  Future<SetupFlowSnapshot> cancel(SetupFlowSnapshot old) {
    cancellations++;
    return super.cancel(old);
  }
}

class _Words implements WordDisplayClient {
  @override
  PrivacyCover? wordPrivacy;
  final covers = StreamController<PrivacyCover>.broadcast(sync: true);
  final terminals = <int, Completer<WordDisplayReply>>{};
  final reads = <WordDisplayRequest>[];
  final payloads = <OwnedWordDisplay>[];
  @override
  Stream<PrivacyCover> get privacyCovers => covers.stream;
  @override
  Future<WordDisplayReply> awaitWordTerminal(WordDisplayRequest request) =>
      terminals
          .putIfAbsent(request.revision!, Completer<WordDisplayReply>.new)
          .future;
  @override
  Future<WordDisplayReply> consumeWords(WordDisplayRequest request) async {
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

void main() {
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
    expect(native.cancellations, 0);
    expect(await flow.resumeDisplay(original), isFalse);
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
