import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts();
  });
  testWidgets('Home keeps its lock and actions together across hinge changes', (
    tester,
  ) async {
    tester.view
      ..devicePixelRatio = 1
      ..physicalSize = const Size(390, 844);
    addTearDown(tester.view.reset);
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: ProductShell(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    final home = find.byType(HomeContent);
    final state = tester.state(home);
    final actions = [
      vaultControl(VaultSemanticIds.settingsEntry),
      vaultControl(VaultSemanticIds.actionScanRequest),
      vaultControl(VaultSemanticIds.homeConnectWallet),
      vaultControl(VaultSemanticIds.homeShowMyAddress),
    ];
    for (final (hinge, left, right) in [
      (420.0, 0.0, 420.0),
      (320.0, 344.0, 864.0),
    ]) {
      tester.view
        ..physicalSize = const Size(864, 800)
        ..displayFeatures = [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(hinge, 0, 24, 800),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
      await tester.pumpAndSettle();
      expect(tester.state(home), same(state));
      for (final target in [
        vaultControl(VaultSemanticIds.homeWalletName),
        find.byKey(const ValueKey('home-lock-artwork')),
        ...actions,
      ]) {
        final rect = tester.getRect(target);
        expect(rect.left, greaterThanOrEqualTo(left));
        expect(rect.right, lessThanOrEqualTo(right));
      }
      for (final action in actions) {
        expect(action.hitTestable(), findsOneWidget);
      }
    }
  });

  for (final brightness in Brightness.values) {
    testWidgets('Home fits both tiles with an ignored connection $brightness', (
      tester,
    ) async {
      const size = Size(393, 852);
      const padding = EdgeInsets.only(top: 47, bottom: 34);
      final viewport = (
        name: '393-${brightness.name}',
        size: size,
        textScale: 1.0,
        brightness: brightness,
      );
      configureCaptureViewport(
        tester,
        viewport,
        safeArea: true,
        devicePixelRatio: 3,
      );
      final boundary = GlobalKey();
      var connections = 0;
      var addresses = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(brightness),
          home: RepaintBoundary(
            key: boundary,
            child: Scaffold(
              body: HomeContent(
                name: 'Vault 1',
                avatar: const SizedBox.shrink(),
                onSettings: () {},
                onScan: () {},
                onConnect: () => connections++,
                onAddress: () => addresses++,
                warning: () {},
                admittedWithRisk: true,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Testnet'), findsNothing);
      expect(
        vaultControl(VaultSemanticIds.homeConnectionNotice),
        findsOneWidget,
      );
      for (final id in [
        VaultSemanticIds.homeConnectWallet,
        VaultSemanticIds.homeShowMyAddress,
      ]) {
        final tile = vaultControl(id);
        expect(
          tester.getRect(tile).bottom,
          lessThanOrEqualTo(size.height - padding.bottom),
        );
        expect(tile.hitTestable(), findsOneWidget);
        await tester.tap(tile);
      }
      expect(connections, 1);
      expect(addresses, 1);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'home-ignored-connection',
        viewport: viewport,
        primaryControls: const [
          'Scan request',
          'Connect Vizor Wallet',
          'My address',
        ],
        devicePixelRatio: 3,
      );
    });
  }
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
              expect(find.text('Hidden vault').hitTestable(), findsNothing);
              final request = vaultControl(VaultSemanticIds.actionScanRequest);
              expect(t.getSize(request).width, greaterThanOrEqualTo(185));
              expect(t.getSize(request).height, greaterThanOrEqualTo(50));
              for (final text in ['Connect Vizor Wallet', 'My address']) {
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
    (width: 359.0, scale: 1.0),
    (width: 360.0, scale: 1.05),
    (width: 360.0, scale: 1.051),
  ]) {
    testWidgets(
      'Home artwork and scan target fit at the former compact boundaries $config',
      (t) async {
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
        final hero = t.getRect(
          find
              .byWidgetPredicate(
                (widget) =>
                    widget is SizedBox &&
                    widget.width == 186 &&
                    widget.height == 286,
              )
              .first,
        );
        final scan = vaultControl(VaultSemanticIds.actionScanRequest);
        expect(hero.size, const Size(186, 286));
        expect(hero.center.dx, closeTo(size.width / 2, .01));
        expect(hero.left, greaterThanOrEqualTo(24));
        expect(hero.right, lessThanOrEqualTo(size.width - 24));
        expect(hero.bottom, lessThan(t.getRect(scan).top));
        expect(scan.hitTestable(), findsOneWidget);
        expect(t.takeException(), isNull);
      },
    );
  }
}
