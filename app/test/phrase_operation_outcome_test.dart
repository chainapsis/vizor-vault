import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/widgets.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';
import 'package:vizor_vault/features/recovery/state/word_display_controller.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';

import 'support/credential_operation_actor.dart';
import 'support/credential_terminal_fixture.dart';
import 'support/custody_fakes.dart';
import 'support/word_display_actor.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  for (final source in ['consume', 'terminal']) {
    for (final cancellation in ['throws', 'malformed']) {
      test(
        'Settings failed exposure from $source survives $cancellation cancellation with cleanup fenced',
        () async {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          final native = CredentialOperationActor();
          final runner = CredentialRouteController(native);
          final wordNative = WordDisplayActor();
          if (source == 'consume') {
            wordNative.heldConsume = Completer<WordDisplayReply>();
          }
          final signer = VaultController(CustodyObservationNative());
          final app = AppController(
            signer,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: 'android-strongbox',
            ),
            phraseService: PlatformPhraseViewClient(
              credentialOperations: runner,
            ),
          );
          WordDisplayController? display;
          NativeFailure? observed;
          addTearDown(() async {
            display?.dispose();
            app.dispose();
            signer.dispose();
            runner.dispose();
            if (!wordNative.terminal.isCompleted) {
              wordNative.end(WordDisplayEnd.cancelled);
            }
            await native.dispose();
            wordNative.delivered?.dispose();
            await wordNative.dispose();
            mockCredentialMethods(messenger, channel, null);
          });
          var cancellations = 0;
          mockCredentialMethods(messenger, channel, (call) async {
            final id = (call.arguments as Map)['id'];
            if (call.method == 'launchPhraseView') {
              return {'version': 1, 'id': id, 'status': 'readAuthorized'};
            }
            if (call.method == 'cancelPhraseView') {
              cancellations++;
              if (cancellation == 'throws') {
                throw PlatformException(code: 'synthetic_cancel_failure');
              }
              return {
                'version': 1,
                'id': id,
                'status': 'closed',
                'extra': true,
              };
            }
            throw StateError('unexpected public command');
          });
          await app.refreshInventory();
          app.selectSection(AppSection.settings);
          app.openPhraseView();
          app.acknowledgePhrase(true);
          final launch = app.launchPhraseView(
            viewAuthorized: (id, cancel, isCurrent) async {
              display = WordDisplayController(
                wordNative,
                WordDisplayRequest.phrase(id),
                cancelNative: cancel,
                isCurrent: isCurrent,
              );
              try {
                await display!.run();
              } on NativeFailure catch (failure) {
                observed = failure;
                rethrow;
              }
              return PhraseOutcome.closed;
            },
          );
          await Future<void>.delayed(Duration.zero);
          final owner = display!.words;
          if (source == 'consume') {
            expect(owner, isNull);
            // The actor's unused canary never became a controller-owned display.
            wordNative.delivered!.dispose();
          } else {
            expect(owner, isNotNull);
          }
          final failure = WordDisplayReply.parse(
            {
              ...display!.request.fields,
              'status': 'failed',
              'code': 'exposure',
            },
            display!.request,
            terminal: source == 'terminal',
          );
          if (source == 'consume') {
            wordNative.heldConsume!.complete(failure);
          } else {
            wordNative.terminal.complete(failure);
          }
          await launch;
          expect(
            observed,
            isA<WordDisplayTerminationFailure>()
                .having(
                  (e) => e.code,
                  'exposure cause',
                  'vault_recovery_screenshot_exposure',
                )
                .having((e) => e.cleanupUncertain, 'cleanup fence', isTrue),
          );
          expect(app.phraseMessage, AppMessage.phraseScreenshotExposure);
          if (owner != null) expect(owner.disposed, isTrue);
          expect(app.storageProblem.kind, VaultProblemKind.cleanupUncertain);
          expect(display!.words, isNull);
          expect(app.phraseBusy, isFalse);
          expect(cancellations, 1);
          expect(wordNative.reads.length, 1);
          expect(native.readyCalls, isEmpty);
        },
      );
    }
  }
  for (final reason in [
    WordDisplayEnd.exposure,
    WordDisplayEnd.interrupted,
    WordDisplayEnd.capture,
    WordDisplayEnd.expired,
  ]) {
    test(
      'authenticated W purpose retains exact ${reason.name} guidance until real terminal',
      () async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final native = CredentialOperationActor();
        final runner = CredentialRouteController(native);
        final wordNative = WordDisplayActor();
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          phraseService: PlatformPhraseViewClient(credentialOperations: runner),
        );
        WordDisplayController? display;
        addTearDown(() async {
          display?.dispose();
          app.dispose();
          signer.dispose();
          runner.dispose();
          await native.dispose();
          await wordNative.dispose();
          mockCredentialMethods(messenger, channel, null);
        });
        var cancellations = 0;
        mockCredentialMethods(messenger, channel, (call) async {
          final id = (call.arguments as Map)['id'];
          if (call.method == 'launchPhraseView') {
            return {'version': 1, 'id': id, 'status': 'readAuthorized'};
          }
          if (call.method == 'cancelPhraseView') {
            cancellations++;
            return {'version': 1, 'id': id, 'status': 'closed'};
          }
          throw StateError('unexpected public command');
        });
        await app.refreshInventory();
        app.selectSection(AppSection.settings);
        app.openPhraseView();
        app.acknowledgePhrase(true);
        final launch = app.launchPhraseView(
          viewAuthorized: (id, cancel, isCurrent) async {
            display = WordDisplayController(
              wordNative,
              WordDisplayRequest.phrase(id),
              cancelNative: cancel,
              isCurrent: isCurrent,
            );
            final terminal = await display!.run();
            return terminal.reason == WordDisplayEnd.closed
                ? PhraseOutcome.closed
                : PhraseOutcome.cancelled;
          },
        );
        await Future<void>.delayed(Duration.zero);
        expect(app.phraseBusy, isTrue);
        expect(display!.words, isNotNull);
        final owner = display!.words!;
        wordNative.end(reason);
        await launch;
        expect(owner.disposed, isTrue);
        expect(app.phraseBusy, isFalse);
        expect(app.phraseMessage, switch (reason) {
          WordDisplayEnd.exposure => AppMessage.phraseScreenshotExposure,
          WordDisplayEnd.interrupted => AppMessage.phraseInterrupted,
          WordDisplayEnd.capture => AppMessage.recoveryScreenCaptureActive,
          WordDisplayEnd.expired => AppMessage.phraseExpired,
          _ => throw StateError('unexpected public fixture'),
        });
        if (reason == WordDisplayEnd.exposure) {
          expect(app.recoveryMessage, AppMessage.phraseScreenshotExposure);
        }
        expect(cancellations, 1);
        expect(wordNative.reads.length, 1);
        expect(native.readyCalls, isEmpty);
      },
    );
  }
  test('Settings authenticates before consume and retains its private lease through W close', () async {
    binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    final native = CredentialOperationActor();
    final runner = CredentialRouteController(native);
    final wordNative = WordDisplayActor();
    final signer = VaultController(CustodyObservationNative());
    final app = AppController(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      phraseService: PlatformPhraseViewClient(credentialOperations: runner),
    );
    WordDisplayController? display;
    late String parent;
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      if (call.method == 'launchPhraseView') {
        parent = args['id'] as String;
        return {
          'version': 1,
          'operation': args['operation'],
          'next': 'needCredential',
          'purpose': 'authorize',
          'method': 'pin',
          'remainingDelayMs': 0,
          'token': Uint8List.fromList(List.filled(32, 1)),
          'feedback': 'none',
        };
      }
      if (call.method == 'cancelPhraseView') {
        wordNative.end(WordDisplayEnd.closed);
        return {'version': 1, 'id': args['id'], 'status': 'closed'};
      }
      throw StateError('unexpected public command');
    });
    addTearDown(() async {
      display?.dispose();
      app.dispose();
      signer.dispose();
      runner.dispose();
      await native.dispose();
      await wordNative.dispose();
      messenger.setMockMethodCallHandler(channel, null);
    });
    native.onSubmit = (operation, _) async => CredentialDone(
      operation,
      CredentialResult(CredentialOutcome.completed, null, false, {
        'version': 1,
        'id': parent,
        'status': 'readAuthorized',
      }),
    );
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    app.openPhraseView();
    app.acknowledgePhrase(true);
    final launch = app.launchPhraseView(
      viewAuthorized: (id, cancel, isCurrent) async {
        display = WordDisplayController(
          wordNative,
          WordDisplayRequest.phrase(id),
          cancelNative: cancel,
          isCurrent: isCurrent,
        );
        await display!.run();
        return PhraseOutcome.closed;
      },
    );
    await Future<void>.delayed(Duration.zero);
    expect(wordNative.reads, isEmpty);
    expect(app.phraseBusy, isTrue);
    await runner.submit(
      SecretPayload.pin(Uint8List.fromList([48, 49, 50, 51, 52, 53])),
    );
    await Future<void>.delayed(Duration.zero);
    expect(runner.frame, isNull);
    expect(display!.words, isNotNull);
    expect(app.phraseBusy, isTrue);
    await display!.close();
    await launch;
    expect(app.stage, AppStage.shell);
    expect(app.section, AppSection.settings);
    expect(app.busy, isFalse);
    expect(wordNative.reads.length, 1);
  });
}
