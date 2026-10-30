import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/home_art.dart';
import 'package:vault/data/home_art_store.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/home_art_controller.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';

import 'account_name_editor_test.dart' show EditorStore;
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';

class _HomeStore implements HomeArtStore {
  HomeArt value = HomeArt.ronin;
  int reads = 0;
  Future<HomeArt> Function()? onRead;
  @override
  Future<HomeArt> read() async {
    reads++;
    return onRead == null ? value : await onRead!();
  }

  @override
  Future<void> write(HomeArt value) async => this.value = value;
}

class _AppearanceStore implements AppAppearanceStore {
  @override
  Future<AppAppearance> read() async => AppAppearance.system;
  @override
  Future<void> write(AppAppearance value) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _HomeStore store;
  late PassphraseFake passphrase;
  late VaultController signer;
  late AppController app;
  setUp(() {
    store = _HomeStore();
    passphrase = PassphraseFake();
    signer = VaultController(CustodyObservationNative());
    app = AppController(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: RecoveryProfile.androidStrongBox.wireId,
      ),
      networkService: RemovalNetworkService(),
      passphraseService: passphrase,
      accountDisplayNameStore: EditorStore(),
      homeArtStore: store,
    );
  });
  tearDown(() {
    app.dispose();
    signer.dispose();
  });

  test('verified presentation loads the choice and refresh observes a new native generation default', () async {
    await app.refreshInventory();
    await Future<void>.delayed(Duration.zero);
    expect(app.homeArt.value, HomeArt.ronin);
    expect(app.homeArt.allowed, isTrue);
    store.value = HomeArt.letter;
    await app.refreshInventory();
    await Future<void>.delayed(Duration.zero);
    expect(app.homeArt.value, HomeArt.letter);
    expect(app.custodyFault, isNull);
  });

  test(
    'hidden and unavailable contexts do not access the base home image store',
    () async {
      passphrase.selected = WalletContextKind.passphrase;
      await app.refreshInventory();
      await Future<void>.delayed(Duration.zero);
      expect(store.reads, 0);
      expect(app.homeArt.value, HomeArt.letter);
      expect(app.homeArt.allowed, isFalse);
      expect(await app.homeArt.select(HomeArt.dragon), isFalse);
      passphrase.selected = WalletContextKind.unavailable;
      await app.refreshInventory();
      expect(store.reads, 0);
    },
  );

  test('background invalidates a late presentation read', () async {
    final pending = Completer<HomeArt>();
    store.onRead = () => pending.future;
    await app.refreshInventory();
    app.onLifecycle(AppLifecycleState.paused);
    pending.complete(HomeArt.camp);
    await Future<void>.delayed(Duration.zero);
    expect(app.homeArt.value, HomeArt.letter);
    expect(app.homeArt.loaded, isFalse);
    expect(app.homeArt.allowed, isFalse);
  });

  test('home image I/O failure does not change wallet admission', () async {
    store.onRead = () async =>
        throw StateError('Synthetic presentation I/O failure');
    await app.refreshInventory();
    await Future<void>.delayed(Duration.zero);
    expect(app.hasLockedVault, isTrue);
    expect(app.hasViewingContext, isTrue);
    expect(app.stage, AppStage.shell);
    expect(app.custodyFault, isNull);
    expect(app.busy, isFalse);
    expect(app.homeArt.loaded, isFalse);
    expect(await app.homeArt.select(HomeArt.seer), isTrue);
  });

  testWidgets(
    'VaultApp exposes its real generation-scoped controller to Home and Settings',
    (t) async {
      final appearance = AppAppearanceController(_AppearanceStore());
      await appearance.load();
      addTearDown(appearance.dispose);
      await t.pumpWidget(
        VaultApp(
          controller: signer,
          appearance: appearance,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
          networkService: RemovalNetworkService(),
          passphraseService: passphrase,
          accountDisplayNameStore: EditorStore(),
          homeArtStore: store,
          connectionStateService: ConnectionFake(),
        ),
      );
      await t.pump();
      final shell = t.widget<ProductShell>(find.byType(ProductShell));
      await t.runAsync(shell.controller.refreshInventory);
      await t.pumpAndSettle();
      // The app-wide scope also exists while cold-entry authentication keeps
      // Home hidden. Public inventory transitions above cover base loading.
      final shellContext = t.element(find.byType(ProductShell));
      expect(
        HomeArtScope.maybeOf(shellContext),
        same(shell.controller.homeArt),
      );
      await t.pumpWidget(const SizedBox.shrink());
    },
  );
}
