import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/recovery/state/word_display_controller.dart';

import 'support/word_display_actor.dart';

Future<void> flushWords() async {
  for (var i = 0; i < 10; i++) {
    await Future<void>.value();
  }
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  final request = WordDisplayRequest.setup('a' * 64, 2, 3);
  late WordDisplayActor native;
  late WordDisplayController controller;
  var current = true;
  setUp(() {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    native = WordDisplayActor();
    current = true;
    controller = WordDisplayController(
      native,
      request,
      cancelNative: native.cancel,
      isCurrent: () => current,
    );
  });
  tearDown(() async {
    controller.dispose();
    await native.dispose();
  });

  test('a known unavailable privacy fence prevents observation and consume before W starts', () async {
    native.wordPrivacy = const PrivacyCover(2, 1, PrivacyState.unavailable);
    await expectLater(
      controller.run(),
      throwsA(
        isA<WordDisplayTerminationFailure>().having(
          (e) => e.cleanupUncertain,
          'fence',
          isTrue,
        ),
      ),
    );
    expect(native.requests, isEmpty);
    expect(native.reads, isEmpty);
    expect(native.cancellations, 1);
    expect(controller.words, isNull);
  });
  test('observe before consume, one read, local clear before exact close, no reconstruction', () async {
    final run = controller.run();
    await flushWords();
    expect(native.requests, [
      request.method('awaitTerminal'),
      request.method('consume'),
    ]);
    final owner = controller.words!;
    expect(owner.disposed, isFalse);
    await expectLater(controller.run(), throwsA(isA<NativeFailure>()));
    final close = controller.close();
    expect(owner.disposed, isTrue);
    expect(controller.words, isNull);
    await close;
    expect((await run).reason, WordDisplayEnd.closed);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(native.reads.length, 1);
    expect(controller.words, isNull);
  });
  test('transient conceal drains its one-use display without cancelling the parent', () async {
    controller.dispose();
    controller = WordDisplayController(
      native,
      WordDisplayRequest.setup('b' * 64, 1, 4),
      cancelNative: native.cancel,
      isCurrent: () => current,
    );
    final run = controller.run();
    await flushWords();
    final owner = controller.words!;
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(owner.disposed, isTrue);
    expect(controller.words, isNull);
    expect(native.cancellations, 0);
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(
      native.reads.length,
      1,
      reason: 'Consumed words must never be replayed',
    );
    native.end(WordDisplayEnd.suspended);
    expect((await run).reason, WordDisplayEnd.suspended);
    controller.dispose();
    expect(native.cancellations, 0);
  });

  for (final background in [false, true]) {
    test(
      'setup consume inactive awaits the exact native terminal before deciding parent retirement; background=$background',
      () async {
        controller.dispose();
        controller = WordDisplayController(
          native,
          WordDisplayRequest.setup('b' * 64, 1, 4),
          cancelNative: native.cancel,
          isCurrent: () => current,
        );
        native.heldConsume = Completer<WordDisplayReply>();
        final run = controller.run();
        final ended = expectLater(
          run,
          background
              ? throwsA(
                  isA<WordDisplayTerminationFailure>().having(
                    (error) => error.code,
                    'code',
                    'vault_phrase_interrupted',
                  ),
                )
              : completion(
                  isA<WordDisplayTerminal>().having(
                    (reply) => reply.reason,
                    'reason',
                    WordDisplayEnd.suspended,
                  ),
                ),
        );
        await flushWords();
        native.heldConsume!.complete(
          const WordDisplayFailure(WordDisplayFailureCode.inactive),
        );
        await flushWords();
        native.delivered!.dispose();
        expect(controller.words, isNull);
        expect(controller.suspended, isTrue);
        expect(native.cancellations, 0);
        native.end(
          background ? WordDisplayEnd.interrupted : WordDisplayEnd.suspended,
        );
        await ended;
        expect(native.cancellations, background ? 1 : 0);
      },
    );
  }
  for (final state in [
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.detached,
  ]) {
    test(
      'lifecycle $state clears references before native drain, no grace or resume',
      () async {
        final drain = Completer<void>();
        controller.dispose();
        controller = WordDisplayController(
          native,
          request,
          cancelNative: () async {
            native.cancellations++;
            await drain.future;
            native.end(WordDisplayEnd.interrupted);
          },
          isCurrent: () => current,
        );
        final run = controller.run();
        final assertion = expectLater(
          run,
          throwsA(
            isA<NativeFailure>().having(
              (e) => e.code,
              'code',
              'vault_phrase_interrupted',
            ),
          ),
        );
        await flushWords();
        final owner = controller.words!;
        binding.handleAppLifecycleStateChanged(state);
        expect(owner.disposed, isTrue);
        expect(controller.words, isNull);
        expect(native.cancellations, 1);
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        expect(controller.words, isNull);
        expect(native.reads.length, 1);
        drain.complete();
        await assertion;
      },
    );
  }
  test('suspended consume joins the parked terminal before a fresh display is allowed', () async {
    native.heldConsume = Completer<WordDisplayReply>();
    var settled = false;
    final run = controller.run()..then((_) => settled = true);
    await flushWords();
    binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    native.delivered!.dispose();
    native.heldConsume!.complete(
      const WordDisplayTerminal(WordDisplayEnd.suspended),
    );
    await flushWords();
    expect(settled, isFalse);
    expect(native.cancellations, 0);
    native.end(WordDisplayEnd.suspended);
    expect((await run).reason, WordDisplayEnd.suspended);
    expect(native.reads, hasLength(1));
  });
  for (final replacement in [false, true]) {
    test(
      'late consume after ${replacement ? 'selection replacement' : 'native global cover'} is emptied',
      () async {
        native.heldConsume = Completer<WordDisplayReply>();
        final run = controller.run();
        await flushWords();
        final owner = native.delivered!;
        if (replacement) {
          current = false;
        } else {
          native.covers.add(const PrivacyCover(2, 1, PrivacyState.open));
        }
        native.heldConsume!.complete(owner);
        if (!replacement) native.end(WordDisplayEnd.suspended);
        await run;
        expect(owner.disposed, isTrue);
        expect(controller.words, isNull);
        expect(native.reads.length, 1);
        expect(native.cancellations, replacement ? 1 : 0);
      },
    );
  }
  test('same tuple, stale and ordinary unlock fact create no extra close/Ready dependency', () async {
    native.wordPrivacy = const PrivacyCover(2, 1, PrivacyState.locked);
    final run = controller.run();
    await flushWords();
    for (final cover in [
      const PrivacyCover(2, 1, PrivacyState.locked),
      const PrivacyCover(1, 1, PrivacyState.open),
      const PrivacyCover(2, 1, PrivacyState.open),
    ]) {
      native.covers.add(cover);
    }
    expect(native.cancellations, 0);
    expect(controller.words, isNotNull);
    await controller.close();
    await run;
  });
  test(
    'native exposure plus uncertain cleanup keeps both exact cause and fence',
    () async {
      final run = controller.run();
      final assertion = expectLater(
        run,
        throwsA(
          isA<WordDisplayTerminationFailure>()
              .having(
                (e) => e.code,
                'code',
                'vault_recovery_screenshot_exposure',
              )
              .having((e) => e.cleanupUncertain, 'cleanup fence', isTrue),
        ),
      );
      await flushWords();
      final owner = controller.words!;
      native.end(WordDisplayEnd.exposure, uncertain: true);
      await assertion;
      expect(owner.disposed, isTrue);
      expect(controller.words, isNull);
    },
  );
  test('Q handoff retires before the caller requests native Q and disposal does not cancel parent', () async {
    final run = controller.run();
    await flushWords();
    final owner = controller.words!;
    controller.beginContinuation();
    expect(owner.disposed, isTrue);
    controller.dispose();
    expect(native.cancellations, 0);
    native.end(WordDisplayEnd.continued);
    expect((await run).reason, WordDisplayEnd.continued);
  });
  test(
    'ambiguous consume closes exact native purpose once without replay',
    () async {
      native.heldConsume = Completer<WordDisplayReply>();
      final run = controller.run();
      final assertion = expectLater(run, throwsA(isA<NativeFailure>()));
      native.heldConsume!.completeError(StateError('synthetic transport loss'));
      await assertion;
      expect(native.cancellations, 1);
      expect(native.reads.length, 1);
      expect(controller.words, isNull);
      native.delivered!.dispose();
    },
  );
}
