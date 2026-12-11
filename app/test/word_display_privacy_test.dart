import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/recovery/state/word_display_controller.dart';

import 'support/credential_operation_actor.dart';
import 'support/word_display_actor.dart';

class _Words implements WordDisplayClient {
  _Words(this.actor, this.native, this.wordPrivacy);
  final WordDisplayActor actor;
  final CredentialOperationActor native;
  @override
  PrivacyCover? wordPrivacy;
  @override
  Stream<PrivacyCover> get privacyCovers => native.privacyCovers;
  @override
  Future<WordDisplayReply> consumeWords(WordDisplayRequest r) =>
      actor.consumeWords(r);
  @override
  Future<WordDisplayReply> awaitWordTerminal(WordDisplayRequest r) =>
      actor.awaitWordTerminal(r);
  void publish(PrivacyCover cover) {
    wordPrivacy = cover;
    native.covers.add(cover);
  }
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final setup in [false, true]) {
    test(
      'queued ${setup ? 'create' : 'Settings'} consume is retired under global cover; unsafe waits for fresh settlement tuple',
      () async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final native = CredentialOperationActor();
        final actor = WordDisplayActor()
          ..heldConsume = Completer<WordDisplayReply>();
        final state = setup ? PrivacyState.empty : PrivacyState.open;
        final first = PrivacyCover(1, 1, state);
        final words = _Words(actor, native, first);
        final privacy = PrivacyCoverController(native, clearInput: () {});
        words.publish(first);
        await privacy.acknowledgeFrame(first);
        expect(privacy.covered, isFalse);
        var borrowed = true, nativeCoverInstalled = false, closes = 0;
        final drain = Completer<void>();
        late WordDisplayController display;
        display = WordDisplayController(
          words,
          setup
              ? WordDisplayRequest.setup('b' * 64, 1, 4)
              : WordDisplayRequest.phrase('a' * 64),
          isCurrent: () => true,
          cancelNative: () async {
            closes++;
            await drain.future;
          },
        );
        native.onReady = (_) async {
          if (borrowed) return const PrivacyUnsafe();
          expect(display.words, isNull, reason: 'no W survives a release');
          nativeCoverInstalled = false;
          return const PrivacyReleased();
        };
        addTearDown(() async {
          display.dispose();
          privacy.dispose();
          await native.dispose();
          await actor.dispose();
        });
        final running = display.run();
        final ended = expectLater(
          running,
          setup
              ? completion(
                  isA<WordDisplayTerminal>().having(
                    (end) => end.reason,
                    'reason',
                    WordDisplayEnd.suspended,
                  ),
                )
              : throwsA(
                  isA<WordDisplayTerminationFailure>().having(
                    (e) => e.code,
                    'code',
                    'vault_phrase_interrupted',
                  ),
                ),
        );
        await _flush();
        // Fake-native ordering only: OS installs cover while Flutter event stalls.
        nativeCoverInstalled = true;
        final queued = actor.delivered!;
        actor.heldConsume!.complete(queued);
        await _flush();
        expect(display.words, same(queued));
        expect(nativeCoverInstalled, isTrue);
        expect(
          native.readyCalls.length,
          1,
          reason: 'ordinary W entry creates no Ready',
        );
        final covered = PrivacyCover(2, 1, state);
        words.publish(covered);
        expect(queued.disposed, isTrue);
        expect(display.words, isNull);
        await privacy.acknowledgeFrame(covered);
        expect(privacy.covered, isTrue);
        expect(nativeCoverInstalled, isTrue);
        expect(closes, 0, reason: 'native owns transient display drain');
        unawaited(() async {
          await drain.future;
          borrowed = false;
          actor.end(
            setup ? WordDisplayEnd.suspended : WordDisplayEnd.interrupted,
          );
          words.publish(PrivacyCover(3, 1, state));
        }());
        drain.complete();
        await ended;
        expect(privacy.current!.coverEpoch, 3);
        await privacy.acknowledgeFrame(privacy.current!);
        expect(privacy.covered, isFalse);
        expect(nativeCoverInstalled, isFalse);
        expect(
          closes,
          setup ? 0 : 1,
          reason: 'synchronous republish cannot reenter cancellation',
        );
        expect(actor.reads.length, 1);
        expect(display.words, isNull);
      },
    );
  }
  test('exposure plus uncertain cleanup keeps public unavailable cover and never reconstructs words', () async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final native = CredentialOperationActor();
    final actor = WordDisplayActor();
    const first = PrivacyCover(1, 1, PrivacyState.open);
    final words = _Words(actor, native, first);
    final privacy = PrivacyCoverController(native, clearInput: () {});
    words.publish(first);
    await privacy.acknowledgeFrame(first);
    native.onReady = (_) async => const PrivacyUnsafe();
    final display = WordDisplayController(
      words,
      WordDisplayRequest.phrase('a' * 64),
      isCurrent: () => true,
      cancelNative: () async {
        actor.end(WordDisplayEnd.exposure, uncertain: true);
      },
    );
    addTearDown(() async {
      display.dispose();
      privacy.dispose();
      await native.dispose();
      await actor.dispose();
    });
    final running = display.run();
    final ended = expectLater(
      running,
      throwsA(
        isA<WordDisplayTerminationFailure>()
            .having(
              (e) => e.code,
              'cause',
              'vault_recovery_screenshot_exposure',
            )
            .having((e) => e.cleanupUncertain, 'fence', isTrue),
      ),
    );
    await _flush();
    final owner = display.words!;
    const fault = PrivacyCover(2, 1, PrivacyState.unavailable);
    words.publish(fault);
    await ended;
    await privacy.acknowledgeFrame(fault);
    expect(owner.disposed, isTrue);
    expect(display.words, isNull);
    expect(privacy.covered, isTrue);
    privacy.setForeground(false);
    privacy.setForeground(true);
    expect(display.words, isNull);
    expect(actor.reads.length, 1);
  });
}
