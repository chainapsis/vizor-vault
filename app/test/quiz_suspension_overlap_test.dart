import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/quiz_display_contract.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/recovery/state/quiz_display_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';

import 'support/quiz_display_actor.dart';

void main() {
  for (final choose in [false, true]) {
    for (final dartCoverFirst in [false, true]) {
      for (final code in [
        WordDisplayFailureCode.inactive,
        WordDisplayFailureCode.staleRead,
      ]) {
        testWidgets(
          'queued quiz rejection drains before suspension and keeps stale failures terminal; '
          'choose=$choose dartCoverFirst=$dartCoverFirst code=${code.name}',
          (tester) async {
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
            final actor = QuizDisplayActor();
            final pending = Completer<QuizDisplayReply>();
            if (choose) {
              actor.heldAnswer = pending;
            } else {
              actor.heldAdvance = pending;
            }
            final original = quizFrame(round: 7, tries: 2);
            final failures = <NativeFailure>[];
            final suspended = <SetupFlowSnapshot>[];
            final controller = QuizDisplayController(
              client: actor,
              initial: original,
              isCurrent: () => true,
              cancelNative: actor.cancel,
              onFailure: (failure) async {
                failures.add(failure);
                await actor.cancel();
              },
              onComplete: (_) => fail('No terminal answer was accepted'),
              onSuspended: (frame) async => suspended.add(frame),
            );
            addTearDown(() async {
              controller.dispose();
              await actor.dispose();
              tester.binding.handleAppLifecycleStateChanged(
                AppLifecycleState.resumed,
              );
            });
            final opening = controller.run();
            if (choose) await opening;
            final current = controller.frame;
            final oldChoices = controller.choices;
            final exchange = choose ? controller.choose(1) : opening;
            if (dartCoverFirst) {
              tester.binding.handleAppLifecycleStateChanged(
                AppLifecycleState.inactive,
              );
              await tester.pump();
              expect(controller.choices, isNull);
              expect(oldChoices?.disposed, choose ? isTrue : isNull);
            }
            expect(
              suspended,
              isEmpty,
              reason: 'The native exchange has not drained',
            );
            expect(failures, isEmpty);
            // Native uses inactive only for the exact suspended display tuple.
            // A foreign/stale tuple remains staleRead, even during a Dart cover.
            pending.complete(QuizDisplayRejected(code));
            await exchange;
            if (!dartCoverFirst) {
              tester.binding.handleAppLifecycleStateChanged(
                AppLifecycleState.inactive,
              );
            }
            await tester.pump();
            tester.binding.handleAppLifecycleStateChanged(
              AppLifecycleState.resumed,
            );
            await tester.pump(const Duration(seconds: 1));
            expect(controller.choices, isNull);
            expect(controller.canChoose, isFalse);
            expect(oldChoices?.disposed, choose ? isTrue : isNull);
            expect(controller.frame, same(current));
            expect(current.id, original.id);
            expect(current.generation, original.generation);
            expect(current.revision, original.revision);
            expect(
              actor.advances,
              1,
              reason: 'The old controller must never replay',
            );
            expect(actor.answers, choose ? 1 : 0);
            if (code == WordDisplayFailureCode.inactive) {
              expect(failures, isEmpty);
              expect(actor.cancellations, 0);
              expect(suspended, [same(current)]);
              expect(suspended.single.round, 7);
              expect(suspended.single.triesLeft, 2);
            } else {
              expect(failures.map((failure) => failure.code), [
                'phrase_unavailable',
              ]);
              expect(actor.cancellations, 1);
              expect(suspended, isEmpty);
            }
          },
        );
      }
    }
  }
}
