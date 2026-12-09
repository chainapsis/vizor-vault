import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/core/wallet/setup_metadata_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/current_account_display_fixture.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';

class _Metadata implements SetupMetadataClient {
  _Metadata(this.read);
  final Future<VaultSetupMetadata?> Function() read;
  int reads = 0;
  @override
  Future<VaultSetupMetadata?> load() {
    reads++;
    return read();
  }
}

const _base = VaultSetupMetadata(
  origin: VaultSetupOrigin.restored,
  month: '2026-11',
  network: PresentationNetwork.testnet,
  session: '0100000000000000',
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late PassphraseFake context;
  late VaultController signer;
  late AppController app;
  late _Metadata metadata;
  late RecordingAccountService account;
  setUp(() {
    account = RecordingAccountService();
    context = PassphraseFake();
    signer = VaultController(CustodyObservationNative());
  });
  void create(Future<VaultSetupMetadata?> Function() read) {
    metadata = _Metadata(read);
    app = AppController(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      accountService: account,
      passphraseService: context,
      setupMetadataService: metadata,
    );
  }

  tearDown(() {
    app.dispose();
    signer.dispose();
  });

  test('closing a hidden wallet rereads the base setup metadata', () async {
    create(
      () async => context.selected == WalletContextKind.base ? _base : null,
    );
    await app.refreshInventory();
    expect(app.setupMetadata, same(_base));
    final readsBeforeOpen = metadata.reads;
    await app.openPassphraseWallet();
    expect(metadata.reads, readsBeforeOpen);
    expect(app.hasPassphraseWallet, isTrue);
    expect(app.setupMetadataKnown, isFalse);
    expect(app.setupMetadata, isNull);
    final readsBeforeClose = metadata.reads;
    await app.closePassphraseWallet();
    expect(app.hasPassphraseWallet, isFalse);
    expect(metadata.reads, readsBeforeClose + 1);
    expect(app.setupMetadata, same(_base));
  });

  test('a failed metadata read retries on the next Connect opening', () async {
    var fail = true;
    create(() async {
      if (fail) throw const NativeFailure('vault_storage');
      return _base;
    });
    await app.refreshInventory();
    expect(app.setupMetadataKnown, isFalse);
    fail = false;
    app.openAccountReveal();
    await Future<void>.delayed(Duration.zero);
    expect(metadata.reads, 2);
    expect(app.setupMetadataKnown, isTrue);
    expect(app.setupMetadata, same(_base));
  });

  test(
    'a slow Connect retry cannot overwrite a newer hidden context',
    () async {
      final delayed = Completer<VaultSetupMetadata?>();
      create(() async {
        if (metadata.reads == 1) throw const NativeFailure('vault_storage');
        if (metadata.reads == 2) return delayed.future;
        return context.selected == WalletContextKind.base ? _base : null;
      });
      await app.refreshInventory();
      app.openAccountReveal();
      await Future<void>.delayed(Duration.zero);
      expect(metadata.reads, 2);
      await app.closeAccountReveal();
      await app.openPassphraseWallet();
      expect(app.hasPassphraseWallet, isTrue);
      delayed.complete(_base);
      await Future<void>.delayed(Duration.zero);
      expect(app.setupMetadataKnown, isFalse);
      expect(app.setupMetadata, isNull);
      await app.closePassphraseWallet();
      expect(app.setupMetadata, same(_base));
    },
  );

  // Last: the newer selection stays the latest for the rest of the process.
  test(
    'a vault selected during the reveal drops the old setup metadata',
    () async {
      AccountDisplay display() => AccountDisplay.fromNative(
        currentAccountDisplayFixture(),
        lifetime: const UntimedQrLifetime(),
      );
      Future<void> reveal() async {
        app.openAccountReveal();
        app.acknowledgeAccount(true);
        await app.revealAccount();
        expect(app.accountDisplay, isNotNull);
      }

      WalletSelectionController.observe(_base.session);
      create(() async => _base);
      await app.refreshInventory();
      account.onReveal = () async => display();
      await reveal();
      expect(app.accountSetupMetadata, same(_base));
      await app.closeAccountReveal();
      expect(app.accountSetupMetadata, isNull);

      account.onReveal = () async {
        WalletSelectionController.observe('0200000000000000');
        return display();
      };
      await reveal();
      expect(app.accountSetupMetadata, isNull);
    },
  );
}
