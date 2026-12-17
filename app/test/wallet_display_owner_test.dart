import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/wallet_context.dart';
import 'package:vizor_vault/core/wallet/wallet_display_identity.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/account_avatar_fakes.dart';
import 'support/account_name_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/wallet_display_lookup_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late AppController app;
  late VaultController signer;
  late PassphraseFake passphrase;
  late WalletDisplayLookupFake lookup;
  late EditorStore names;
  var appDisposed = false;
  var nameReads = 0;
  void create({String alias = 'Main'}) {
    appDisposed = false;
    passphrase = PassphraseFake();
    signer = VaultController(CustodyObservationNative());
    lookup = WalletDisplayLookupFake(
      reply: const DisplayProjectionFixture.namedBase(),
    );
    nameReads = 0;
    names = EditorStore()..stored = AccountDisplayName.fromLocalInput(alias);
    names.onLoad = () async {
      nameReads++;
      return names.stored;
    };
    app = AppController(
      signer,
      vaultService: MemoryVaultService(
        sessions: passphrase.sessions,
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      passphraseService: passphrase,
      accountDisplayNameStore: names,
      accountAvatarStore: MemoryAvatarStore(),
      displayLookupClient: lookup,
    );
  }

  tearDown(() {
    if (!appDisposed) app.dispose();
    signer.dispose();
  });

  testWidgets('disposed display owner cannot publish pending profile paint', (
    t,
  ) async {
    create(alias: '');
    final pending = Completer<WalletDisplayIdentity>();
    lookup.onRead = (_) => pending.future;
    final opening = app.refreshInventory();
    await t.pump();
    expect(lookup.reads, hasLength(1));
    expect(app.displayOwner.profilePending, isTrue);
    app.dispose();
    appDisposed = true;
    pending.complete(const DisplayProjectionFixture.namedBase().identity);
    await opening;
    await t.pump();
    expect(app.isActive, isFalse);
    expect(app.displayOwner.profilePending, isFalse);
  });

  testWidgets('explicit default projection preserves the confirmed alias', (
    t,
  ) async {
    create();
    await app.refreshInventory();
    await t.pump();
    expect(lookup.reads, hasLength(1));
    expect(lookup.reads.single.viewingGeneration, isNot('0'));
    expect(app.walletDisplayIdentity!.shortId, '3BBB E910');
    expect(app.homeWalletName, 'Main');
    expect(app.hasAccountContextName, isTrue);
  });

  testWidgets('explicit hidden projection never reads the base name store', (
    t,
  ) async {
    create();
    await app.refreshInventory();
    await t.pump();
    final before = nameReads;
    final generation = lookup.reads.last.viewingGeneration;
    lookup.reply = const DisplayProjectionFixture.hidden();
    await app.openPassphraseWallet();
    await t.pump();
    expect(nameReads, before);
    expect(lookup.reads.last.viewingGeneration, isNot(generation));
    expect(app.homeWalletName, 'Valiant Pioneer');
    expect(app.walletDisplayIdentity!.shortId, 'ABCD EF01');
    expect(names.saves, 0);
  });

  testWidgets('background Home retains a saved base alias', (t) async {
    create();
    await app.refreshInventory();
    await t.pump();
    expect(app.homeWalletName, 'Main');
    app.onLifecycle(AppLifecycleState.paused);
    await t.pump();
    expect(app.walletDisplayIdentity, isNull);
    expect(app.displayOwner.hasHomePresentation, isTrue);
    expect(app.homeWalletName, 'Main');
    expect(
      app.displayOwner.homeAccountLabel,
      AccountDisplayName.fromLocalInput('Main').homeLabel,
    );
  });

  testWidgets('background Home never retains a derived hidden persona', (
    t,
  ) async {
    create();
    await app.refreshInventory();
    await t.pump();
    lookup.reply = const DisplayProjectionFixture.hidden();
    await app.openPassphraseWallet();
    await t.pump();
    expect(app.homeWalletName, 'Valiant Pioneer');
    app.onLifecycle(AppLifecycleState.paused);
    await t.pump();
    // Only the retained presentation can paint Home once the live identity
    // is discarded; it keeps the hidden badge but not the derived name.
    expect(app.walletDisplayIdentity, isNull);
    expect(app.displayOwner.hasHomePresentation, isTrue);
    expect(app.displayOwner.homeShowsPassphraseBadge, isTrue);
    expect(app.homeWalletName, isNot(contains('Valiant Pioneer')));
    expect(
      app.displayOwner.homeAccountLabel,
      AccountDisplayName.defaultAccount0.homeLabel,
    );
  });

  testWidgets(
    'timeout retries once and a late first reply cannot replace the second',
    (t) async {
      create();
      final held = HeldDisplayReplies();
      lookup.onRead = held.read;
      await app.refreshInventory();
      await t.pump();
      expect(held.attempts, hasLength(1));
      expect(app.homeWalletName, 'Main');
      await t.pump(const Duration(seconds: 5));
      await t.pump();
      expect(held.attempts, hasLength(2));
      expect(lookup.reads[0], lookup.reads[1]);
      held.attempts[1].complete(
        const DisplayProjectionFixture.hidden().identity,
      );
      await t.pump();
      expect(app.walletDisplayIdentity!.shortId, 'ABCD EF01');
      held.attempts[0].complete(const DisplayProjectionFixture.late().identity);
      await t.pump();
      expect(app.walletDisplayIdentity!.shortId, 'ABCD EF01');
      expect(app.homeWalletName, 'Main');
    },
  );

  testWidgets('two timeouts stop with the confirmed alias still usable', (
    t,
  ) async {
    create();
    final held = HeldDisplayReplies();
    lookup.onRead = held.read;
    await app.refreshInventory();
    await t.pump(const Duration(seconds: 5));
    await t.pump();
    await t.pump(const Duration(seconds: 5));
    await t.pump(const Duration(seconds: 20));
    expect(held.attempts, hasLength(2));
    expect(app.walletDisplayIdentity, isNull);
    expect(app.homeWalletName, 'Main');
    expect(app.hasAccountContextName, isTrue);
    for (final attempt in held.attempts) {
      attempt.complete(const DisplayProjectionFixture.late().identity);
    }
    await t.pump();
    expect(app.walletDisplayIdentity, isNull);
  });

  for (final retirement in ['background', 'session', 'context']) {
    testWidgets(
      'a pending projection cannot retry across $retirement retirement',
      (t) async {
        create();
        final pending = Completer<WalletDisplayIdentity>();
        lookup.onRead = (_) => pending.future;
        await app.refreshInventory();
        await t.pump();
        expect(lookup.captures, 1);
        if (retirement == 'background') {
          app.onLifecycle(AppLifecycleState.paused);
        } else if (retirement == 'session') {
          lookup.selection = '0200000000000000';
        } else {
          passphrase.selected = WalletContextKind.unavailable;
        }
        pending.completeError(const NativeFailure('vault_inactive'));
        await t.pump();
        await t.pump(const Duration(seconds: 5));
        expect(lookup.captures, 1);
        expect(lookup.reads, hasLength(1));
        expect(app.walletDisplayIdentity, isNull);
      },
    );
  }
}
