import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/home_presentation.dart';
import 'package:vault/ui/passphrase_wallet_badge.dart';
import 'package:vault/ui/product_shell.dart';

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
              final home = t.widget<HomePresentation>(
                find.byType(HomePresentation),
              );
              final dial = t.getRect(find.byType(HomeDialButton));
              final compact = size.height < 747;
              expect(
                dial.width,
                closeTo(compact ? 190 : 254 * (size.width - 33) / 360, .01),
              );
              if (!compact) {
                expect(
                  dial.top - t.getRect(find.byWidget(home.header)).bottom,
                  greaterThanOrEqualTo(12),
                );
              }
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
      expect(
        t.getSize(find.byType(HomeDialButton)).width,
        closeTo(config.compact ? 190 : 254 * (size.width - 33) / 360, .01),
      );
    });
  }
}
