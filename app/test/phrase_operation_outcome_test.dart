import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';

import 'support/credential_operation_actor.dart';
import 'support/credential_terminal_fixture.dart';
import 'support/custody_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final fixture = jsonDecode(
    File('../fixtures/app/credential_operation_v1.json').readAsStringSync(),
  ) as Map;
  final outcomes =
      (fixture['phraseFinalObservation'] as Map)['failures'] as List;
  test('purpose observation caps raw replies before decoding and rejects expanded status maps', () async {
    const codec = StandardMethodCodec();
    for (final invalid in [
      ByteData(4097),
      codec.encodeSuccessEnvelope({
        'version': 1,
        'id': 'a' * 64,
        'status': 'closed',
        'words': ['public-fixture'],
      }),
      codec.encodeErrorEnvelope(
        code: 'private-provider-code',
        message: 'untrusted provider body',
      ),
    ]) {
      var observed = 0;
      messenger.setMockMessageHandler(channel.name, (packet) async {
        final call = codec.decodeMethodCall(packet!);
        if (call.method == 'launchPhraseView') {
          return codec.encodeSuccessEnvelope(
            terminalCredentialReply(call, null),
          );
        }
        expect(call.method, 'awaitPhraseViewTerminal');
        observed++;
        return invalid;
      });
      await expectLater(
        PlatformPhraseViewClient(
          credentialOperations: const TerminalCredentialRunner(),
        ).launch('a' * 64),
        throwsA(isA<NativeFailure>()),
      );
      expect(observed, 1);
      messenger.setMockMessageHandler(channel.name, null);
    }
  });
  test('cancelled authentication never registers a purpose observer; completed child cannot carry a screen result', () async {
    const codec = StandardMethodCodec();
    for (final cancelled in [true, false]) {
      var calls = 0;
      messenger.setMockMessageHandler(channel.name, (packet) async {
        calls++;
        final call = codec.decodeMethodCall(packet!);
        expect(call.method, 'launchPhraseView');
        final envelope = terminalCredentialReply(
          call,
          cancelled ? null : {'version': 1, 'id': 'a' * 64, 'status': 'closed'},
        ) as Map;
        if (cancelled) (envelope['result'] as Map)['outcome'] = 'cancelled';
        return codec.encodeSuccessEnvelope(envelope);
      });
      final launch = PlatformPhraseViewClient(
        credentialOperations: const TerminalCredentialRunner(),
      ).launch('a' * 64);
      if (cancelled) {
        expect(await launch, PhraseOutcome.cancelled);
      } else {
        await expectLater(launch, throwsA(isA<NativeFailure>()));
      }
      expect(calls, 1);
      messenger.setMockMessageHandler(channel.name, null);
    }
  });
  for (final code in outcomes) {
    test(
      'purpose terminal $code preserves its mandatory guidance through the real operation runner',
      () async {
        final native = CredentialOperationActor();
        final credentials = CredentialRouteController(native);
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          phraseService: PlatformPhraseViewClient(
            credentialOperations: credentials,
          ),
        );
        addTearDown(() async {
          app.dispose();
          signer.dispose();
          credentials.dispose();
          await native.dispose();
          mockCredentialMethods(messenger, channel, null);
        });
        var launches = 0, observations = 0, cancellations = 0;
        mockCredentialMethods(messenger, channel, (call) async {
          if (call.method == 'launchPhraseView') {
            launches++;
            return null;
          }
          if (call.method == 'awaitPhraseViewTerminal') {
            observations++;
            expect((call.arguments as Map).keys.toSet(), {'version', 'id'});
            throw PlatformException(
              code: code as String,
              message: 'untrusted provider message',
            );
          }
          if (call.method == 'cancelPhraseView') {
            cancellations++;
            return {
              'version': 1,
              'id': (call.arguments as Map)['id'],
              'status': 'closed',
            };
          }
          throw StateError('unexpected public command');
        });
        await app.refreshInventory();
        app.selectSection(AppSection.settings);
        app.openPhraseView();
        app.acknowledgePhrase(true);
        await app.launchPhraseView();
        expect(app.phraseMessage, switch (code) {
          'vault_recovery_screenshot_exposure' =>
            AppMessage.phraseScreenshotExposure,
          'vault_phrase_interrupted' => AppMessage.phraseInterrupted,
          'vault_screen_capture_active' =>
            AppMessage.recoveryScreenCaptureActive,
          _ => throw StateError('invalid public fixture'),
        });
        expect(app.storageProblem.primaryPhraseCode, isNotNull);
        if (code == 'vault_recovery_screenshot_exposure') {
          expect(app.recoveryMessage, AppMessage.phraseScreenshotExposure);
        }
        expect(app.phraseBusy, isFalse);
        expect(launches, 1);
        expect(observations, 1);
        expect(cancellations, 0);
        expect(native.comparisons, 0);
        expect(native.readyCalls, isEmpty);
      },
    );
  }
}
