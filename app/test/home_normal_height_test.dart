import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/passphrase_wallet_badge.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final size in const [
    Size(360, 800),
    Size(360, 780),
    Size(360, 760),
    Size(375, 788),
    Size(360, 747),
    Size(360, 746),
  ]) {
    for (final safeTop in [24.0, 47.0]) {
      for (final brightness in Brightness.values) {
        for (final badge in [false, true]) {
          testWidgets(
            'clean Home normal boundary $size/$safeTop/$brightness/badge$badge',
            (t) async {
              t.view.physicalSize = size;
              t.view.devicePixelRatio = 1;
              addTearDown(t.view.reset);
              final rig = RetirementRig();
              addTearDown(rig.dispose);
              rig.passphrase.selected = badge
                  ? WalletContextKind.passphrase
                  : WalletContextKind.base;
              await rig.app.refreshInventory();
              await t.pumpWidget(
                MaterialApp(
                  theme: buildAppTheme(brightness),
                  home: MediaQuery(
                    data: MediaQueryData(
                      size: size,
                      padding: EdgeInsets.only(top: safeTop, bottom: 34),
                    ),
                    child: Scaffold(body: ProductShell(controller: rig.app)),
                  ),
                ),
              );
              await t.pumpAndSettle();
              expect(
                find.byType(PassphraseWalletBadge),
                badge ? findsOneWidget : findsNothing,
              );
              final request = find.byKey(
                const ValueKey(VaultSemanticIds.actionScanRequest),
              );
              expect(t.getSize(request).width, greaterThanOrEqualTo(185));
              expect(t.getSize(request).height, greaterThanOrEqualTo(50));
              for (final text in ['Connect wallet', 'Check address']) {
                await t.ensureVisible(find.text(text));
                await t.pumpAndSettle();
                expect(find.text(text).hitTestable(), findsOneWidget);
              }
              expect(find.byType(BottomSheet), findsNothing);
              expect(t.takeException(), isNull);
            },
          );
        }
      }
    }
  }
  for (final config in [
    (width: 359.0, scale: 1.0, compact: true),
    (width: 360.0, scale: 1.05, compact: false),
    (width: 360.0, scale: 1.051, compact: true),
  ]) {
    testWidgets('width and text-scale compact guards stay unchanged $config', (
      t,
    ) async {
      final size = Size(config.width, 900);
      t.view.physicalSize = size;
      t.view.devicePixelRatio = 1;
      addTearDown(t.view.reset);
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      await rig.app.refreshInventory();
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: MediaQuery(
            data: MediaQueryData(
              size: size,
              textScaler: TextScaler.linear(config.scale),
            ),
            child: ProductShell(controller: rig.app),
          ),
        ),
      );
      await t.pumpAndSettle();
      final hero = t.getRect(find.byKey(const ValueKey('home-vault-card')));
      expect(hero.width, closeTo(size.width - 32, .01));
      expect(hero.height, config.compact ? 350 : greaterThan(350));
      expect(
        find
            .byKey(const ValueKey(VaultSemanticIds.actionScanRequest))
            .hitTestable(),
        findsOneWidget,
      );
    });
  }
}
