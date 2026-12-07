import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/core/native/word_display_contract.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';
import 'package:vizor_vault/features/recovery/state/word_display_controller.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/credential_route_controller.dart';

import 'account_service_test.dart' show fixture;
import 'support/credential_operation_actor.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/phrase_fakes.dart';
import 'support/word_display_actor.dart';

Future<void> flush() => Future<void>.delayed(Duration.zero);

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  for (final kind in ['account', 'address', 'phrase']) {
    for (final end in ['ready', 'cancel', 'inactive']) {
      test('$kind keeps cleared authorization until $end adoption', () async {
        binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        final native = CredentialOperationActor()
          ..terminal = const CredentialResult(
            CredentialOutcome.completed,
            '0100000000000000',
            false,
            null,
          );
        final account = RecordingAccountService();
        final phrase = RecordingPhraseService();
        final words = WordDisplayActor()
          ..heldConsume = Completer<WordDisplayReply>();
        final accountReply = Completer<AccountDisplay>();
        final isAccount = kind != 'phrase';
        AccountDisplay publicDisplay() => kind == 'address'
            ? AccountDisplay.fromReceiveAddress({
                'ok': true,
                'kind': 'receiveAddress',
                'network': kSignerNetwork,
                'address':
                    '${kSignerNetwork == "mainnet" ? "u1" : "utest1"}${"a" * 76}',
                'frame': {'size': 21, 'modules': '1' * 441},
              }, lifetime: const UntimedQrLifetime())
            : AccountDisplay.fromNative(
                fixture(),
                lifetime: const UntimedQrLifetime(),
              );
        final operation = 'a' * 64;
        late AppController app;
        final credentials = CredentialRouteController(
          native,
          contextFor: (flow) => app.credentialContext(flow),
        );
        final signer = VaultController(CustodyObservationNative());
        app = AppController(
          signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          passphraseService: PassphraseFake(),
          accountService: account,
          phraseService: phrase,
          credentialOperations: credentials,
        );
        WordDisplayController? display;
        Future<void> authorize(CredentialFlow flow) async {
          await credentials.run(
            operation,
            flow,
            () async =>
                native.need(operation, purpose: CredentialPurpose.authorize),
          );
        }

        account.onReveal = () async {
          await authorize(CredentialFlow.account);
          return accountReply.future;
        };
        account.onReceiveAddressReveal = account.onReveal;
        phrase.onLaunch = () async {
          await authorize(CredentialFlow.phrase);
          return PhraseOutcome.readAuthorized;
        };
        phrase.onCancel = words.cancel;
        addTearDown(() async {
          display?.dispose();
          credentials.dispose();
          app.dispose();
          signer.dispose();
          if (kind == "account" && !accountReply.isCompleted) {
            accountReply.completeError(const NativeFailure('vault_cancelled'));
          }
          if (!words.heldConsume!.isCompleted && words.delivered != null) {
            words.heldConsume!.complete(words.delivered!);
          }
          words.delivered?.dispose();
          await flush();
          await words.dispose();
          await native.dispose();
          await account.privacy.close();
        });
        await app.refreshInventory();
        Future<void> running;
        if (kind == 'address') {
          app.openReceiveAddress();
          running = Future<void>.value();
        } else if (isAccount) {
          app.openAccountReveal();
          app.acknowledgeAccount(true);
          running = app.revealAccount();
        } else {
          app.openPhraseView();
          app.acknowledgePhrase(true);
          running = app.launchPhraseView(
            viewAuthorized: (id, cancel, current) async {
              display = WordDisplayController(
                words,
                WordDisplayRequest.phrase(id),
                cancelNative: cancel,
                isCurrent: current,
                onPublished: () => app.phraseWordsPublished(id),
              );
              await display!.run();
              return PhraseOutcome.closed;
            },
          );
        }
        await flush();
        final frame = credentials.frame!;
        await credentials.submit(
          SecretPayload.pin(Uint8List.fromList([49, 50, 51, 52, 53, 54])),
        );
        await flush();
        expect(credentials.phase, CredentialRoutePhase.checking);
        expect(credentials.frame, same(frame));
        expect(credentials.inputEnabled, isFalse);
        expect(native.comparisons, 1);
        expect(app.accountDisplay, isNull);
        expect(display?.words, isNull);
        if (kind == 'phrase') {
          app.phraseWordsPublished('b' * 64);
          await flush();
          expect(credentials.phase, CredentialRoutePhase.checking);
        }
        if (end == 'cancel') {
          if (isAccount) {
            await app.closeAccountReveal();
            accountReply.complete(publicDisplay());
          } else {
            await app.closePhraseView();
            words.heldConsume!.complete(words.delivered!);
          }
        } else {
          if (end == 'inactive') {
            // This path has already finished native comparison; inactivity
            // must hide the retained public paint without re-admitting input.
            app.onLifecycle(AppLifecycleState.inactive);
            credentials.setForeground(false);
            expect(credentials.showsCheckingCover, isTrue);
            app.onLifecycle(AppLifecycleState.resumed);
            credentials.setForeground(true);
            expect(credentials.showsCheckingCover, isTrue);
          }
          if (isAccount) {
            accountReply.complete(publicDisplay());
            await running;
            await flush();
            expect(app.accountDisplay, isNotNull);
          } else {
            words.heldConsume!.complete(words.delivered!);
            await flush();
            expect(display!.hasPublished, isTrue);
            expect(display!.words, isNotNull);
          }
        }
        await flush();
        expect(credentials.phase, CredentialRoutePhase.absent);
        expect(credentials.frame, isNull);
        expect(credentials.showsCheckingCover, isFalse);
        expect(native.readyCalls, isEmpty);
        expect(native.comparisons, 1);
        if (kind == 'phrase' && end != 'cancel') {
          // Ready is first valid word-owner adoption, not the view's closure.
          expect(app.phraseBusy, isTrue);
          await app.closePhraseView();
        }
        await running;
        if (isAccount && end != 'cancel') await app.closeAccountReveal();
      });
    }
  }
}
