import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/home_art.dart';
import 'package:vault/data/home_art_store.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/main.dart';
import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/home_art_controller.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';

import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';

class _Store implements HomeArtStore {
  HomeArt value = HomeArt.stamp;
  int reads = 0, writes = 0;
  @override
  Future<HomeArt> read() async {
    reads++;
    return value;
  }

  @override
  Future<void> write(HomeArt next) async {
    writes++;
    value = next;
  }
}

class _AppearanceStore implements AppAppearanceStore {
  @override
  Future<AppAppearance> read() async => AppAppearance.system;
  @override
  Future<void> write(AppAppearance value) async {}
}

void main() {
  testWidgets(
    'app preference survives wallet presentation lifecycle without extra reads or reset writes',
    (t) async {
      final store = _Store();
      final art = HomeArtController(store);
      final appearance = AppAppearanceController(_AppearanceStore());
      final signer = VaultController(CustodyObservationNative());
      await art.load();
      await appearance.load();
      addTearDown(art.dispose);
      addTearDown(appearance.dispose);
      addTearDown(signer.dispose);
      await t.pumpWidget(
        VaultApp(
          controller: signer,
          homeArt: art,
          appearance: appearance,
          vaultService: MemoryVaultService(state: VaultState.empty),
          connectionStateService: ConnectionFake(),
        ),
      );
      await t.pump();
      final shell = t.widget<ProductShell>(find.byType(ProductShell));
      expect(
        HomeArtScope.maybeOf(t.element(find.byType(ProductShell))),
        same(art),
      );
      expect(art.value, HomeArt.stamp);
      shell.controller.onLifecycle(AppLifecycleState.paused);
      shell.controller.onLifecycle(AppLifecycleState.resumed);
      await t.pump();
      expect(art.value, HomeArt.stamp);
      expect(store.reads, 1);
      expect(store.writes, 0);
      await t.pumpWidget(const SizedBox.shrink());
      // As with Theme, an injected app controller remains caller-owned.
      expect(await art.select(HomeArt.seer), isTrue);
      final restarted = HomeArtController(store);
      addTearDown(restarted.dispose);
      await restarted.load();
      expect(restarted.value, HomeArt.seer);
    },
  );
}
