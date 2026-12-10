import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final close in [false, true]) {
    for (final code in ['vault_inactive', 'vault_storage', 'unexpected']) {
      test(
        'retired hidden ${close ? 'close' : 'open'} does not republish $code',
        () async {
          final signer = VaultController(CustodyObservationNative());
          final retirement = RecordingSessionStates();
          final passphrase = PassphraseFake(sessions: retirement);
          final app = AppController(
            signer,
            vaultService: MemoryVaultService(
              sessions: passphrase.sessions,
              state: VaultState.locked,
              profile: 'android-strongbox',
            ),
            passphraseService: passphrase,
            sessionStates: retirement,
          );
          addTearDown(app.dispose);
          addTearDown(signer.dispose);
          addTearDown(retirement.close);
          await app.refreshInventory();
          if (close) await app.openPassphraseWallet();
          final opening = Completer<PassphraseOutcome>();
          final closing = Completer<void>();
          passphrase.onLaunch = () => opening.future;
          passphrase.onClose = () => closing.future;
          final operation = close
              ? app.closePassphraseWallet()
              : app.openPassphraseWallet();
          await Future<void>.delayed(Duration.zero);
          expect(
            close ? passphrase.closures : passphrase.launches,
            hasLength(1),
          );
          app.onLifecycle(AppLifecycleState.paused);
          retirement.retire(1);
          expect(app.passphraseMessage, isNull);
          final error = code == 'unexpected'
              ? StateError('synthetic failure')
              : NativeFailure(code);
          if (close) {
            closing.completeError(error);
          } else {
            opening.completeError(error);
          }
          await Future<void>.delayed(Duration.zero);
          final pausedMessage = app.passphraseMessage;
          app.onLifecycle(AppLifecycleState.resumed);
          await operation;
          for (var turn = 0; turn < 8; turn++) {
            await Future<void>.delayed(Duration.zero);
          }
          expect(app.busy, isFalse);
          if (code != 'vault_inactive') {
            expect(app.stage, AppStage.storageBlocked);
            expect(app.canManagePassphraseWallet, isFalse);
          }
          expect(pausedMessage, isNull);
          expect(app.passphraseMessage, isNull);
        },
      );
    }
    test(
      'current hidden ${close ? 'close' : 'open'} failure keeps its message',
      () async {
        final signer = VaultController(CustodyObservationNative());
        final passphrase = PassphraseFake();
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            sessions: passphrase.sessions,
            state: VaultState.locked,
            profile: 'android-strongbox',
          ),
          passphraseService: passphrase,
        );
        addTearDown(app.dispose);
        addTearDown(signer.dispose);
        await app.refreshInventory();
        if (close) await app.openPassphraseWallet();
        passphrase.onLaunch = () =>
            Future.error(const NativeFailure('vault_inactive'));
        passphrase.onClose = () =>
            Future.error(const NativeFailure('vault_inactive'));
        await (close
            ? app.closePassphraseWallet()
            : app.openPassphraseWallet());
        expect(app.passphraseMessage, AppMessage.walletChangeFailed);
      },
    );
  }
}
