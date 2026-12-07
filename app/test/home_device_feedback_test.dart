import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/features/home/screens/home_content.dart';
import 'package:vizor_vault/features/home/screens/home_status_content.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

Finder get _artwork => find.byKey(const ValueKey('home-lock-artwork'));

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    if (iosCaptureFontPath.isEmpty) {
      for (final family in ['CupertinoSystemText', 'CupertinoSystemDisplay']) {
        await (FontLoader(
          family,
        )..addFont(rootBundle.load('assets/fonts/Geist-Medium.ttf'))).load();
      }
    }
  });

  for (final brightness in Brightness.values) {
    for (final ignored in [false, true]) {
      testWidgets(
        'status Home keeps connection state after choice $ignored $brightness',
        (tester) async {
          var warnings = 0;
          configureCaptureViewport(tester, (
            name: 'mini-${brightness.name}',
            size: const Size(375, 812),
            textScale: 1.0,
            brightness: brightness,
          ), safeArea: true);
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(brightness),
              home: HomeStatusContent(
                name: 'Patient Guardian',
                avatar: const SizedBox.square(dimension: 40),
                onSettings: () {},
                onScan: () {},
                onConnect: () {},
                onAddress: () {},
                animateEntrance: false,
                warning: () => warnings++,
                admittedWithRisk: ignored,
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(
            vaultControl(VaultSemanticIds.homeConnectionNotice),
            ignored ? findsOneWidget : findsNothing,
          );
          final warning = vaultControl(VaultSemanticIds.homeConnectionWarning);
          if (ignored) {
            const copy = 'Online · Ignored until you lock';
            expect(warning, findsNothing);
            expect(
              find.textContaining(ScreenCopy.connectedUntilVaultLocks),
              findsOneWidget,
            );
            final paragraph = tester.renderObject<RenderParagraph>(
              find.descendant(
                of: find.textContaining(copy),
                matching: find.byType(RichText),
              ),
            );
            // Skip the decorative dot's inline placeholder.
            expect(
              paragraph
                  .getBoxesForSelection(
                    const TextSelection(
                      baseOffset: 1,
                      extentOffset: copy.length + 1,
                    ),
                  )
                  .map((box) => box.top)
                  .toSet(),
              hasLength(1),
            );
          } else {
            expect(warning.hitTestable(), findsOneWidget);
            expect(
              find.textContaining(ScreenCopy.connectedToNetwork),
              findsOneWidget,
            );
            await tester.tap(warning);
            expect(warnings, 1);
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
    for (final ignored in [false, true]) {
      for (final hidden in [false, true]) {
        testWidgets(
          'mini Home fits ignored=$ignored hidden=$hidden $brightness',
          (tester) async {
            final viewport = (
              name: 'iOS-375-100-${brightness.name}',
              size: const Size(375, 812),
              textScale: 1.0,
              brightness: brightness,
            );
            configureCaptureViewport(tester, viewport, safeArea: true);
            final boundary = GlobalKey();
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(brightness, platform: TargetPlatform.iOS),
                home: RepaintBoundary(
                  key: boundary,
                  child: HomeContent(
                    name: hidden ? 'Hidden vault' : 'Patient Guardian',
                    avatar: const SizedBox.square(dimension: 40),
                    onSettings: () {},
                    onScan: () {},
                    onConnect: () {},
                    onAddress: () {},
                    warning: () {},
                    autoShowWarning: false,
                    admittedWithRisk: ignored,
                    isHidden: hidden,
                    passphraseClose: hidden ? () {} : null,
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario:
                  'mini-home-${ignored ? 'ignored' : 'online'}-${hidden ? 'hidden' : 'base'}',
              viewport: viewport,
              primaryControls: const ['Connect Vizor Wallet', 'My address'],
              evidence: const {
                'surface': 'Host layout; native/GPU motion is not established',
              },
            );
            final scroll = tester
                .state<ScrollableState>(
                  find
                      .descendant(
                        of: find.byType(HomeContent),
                        matching: find.byType(Scrollable),
                      )
                      .first,
                )
                .position;
            expect(scroll.maxScrollExtent, closeTo(0, .01));
            expect(scroll.pixels, closeTo(0, .01));
            expect(
              vaultControl(VaultSemanticIds.homeConnectionNotice),
              ignored ? findsOneWidget : findsNothing,
            );
            final slot = ignored
                ? vaultControl(VaultSemanticIds.actionScanRequest)
                : vaultControl(VaultSemanticIds.homeConnectionWarning);
            expect(slot.hitTestable(), findsOneWidget);
            final tile = vaultControl(VaultSemanticIds.homeConnectWallet);
            expect(
              tester.getRect(tile).top - tester.getRect(slot).bottom,
              greaterThanOrEqualTo(24),
            );
            for (final id in [
              VaultSemanticIds.homeConnectWallet,
              VaultSemanticIds.homeShowMyAddress,
            ]) {
              final control = vaultControl(id);
              expect(control.hitTestable(), findsOneWidget);
              expect(tester.getRect(control).bottom, lessThanOrEqualTo(778));
            }
            expect(tester.takeException(), isNull);
          },
        );
      }
    }

    testWidgets(
      'Close now keeps Home stable through native settlement $brightness',
      (tester) async {
        final viewport = (
          name: 'iOS-375-100-${brightness.name}',
          size: const Size(375, 812),
          textScale: 1.0,
          brightness: brightness,
        );
        configureCaptureViewport(tester, viewport, safeArea: true);
        // Exercise normal motion rather than certifying only reduced motion.
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: false);
        final rig = RetirementRig();
        addTearDown(rig.dispose);
        rig.passphrase.selected = WalletContextKind.passphrase;
        await rig.app.refreshInventory();
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness, platform: TargetPlatform.iOS),
            home: ProductShell(controller: rig.app),
          ),
        );
        await tester.pumpAndSettle();
        final state = tester.state(find.byType(HomeContent));
        final artwork = tester.getRect(_artwork);
        final close = Completer<void>();
        addTearDown(() {
          if (!close.isCompleted) {
            rig.passphrase.selected = WalletContextKind.base;
            close.complete();
          }
        });
        rig.passphrase.onClose = () => close.future;
        await tester.tap(find.text('Close now'));
        await tester.pump();
        expect(rig.app.passphraseBusy, isTrue);
        expect(rig.app.hasViewingContext, isFalse);
        for (var frame = 0; frame < 12; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(find.byType(HomeStatusContent), findsNothing);
          expect(tester.state(find.byType(HomeContent)), same(state));
          expect(tester.getRect(_artwork), artwork);
        }
        rig.passphrase.selected = WalletContextKind.base;
        close.complete();
        for (var frame = 0; frame < 40; frame++) {
          await tester.pump(const Duration(milliseconds: 16));
          expect(find.byType(HomeStatusContent), findsNothing);
          expect(tester.getRect(_artwork), artwork);
        }
        expect(rig.app.hasViewingContext, isTrue);
        expect(rig.app.passphraseBusy, isFalse);
        expect(find.text('Close now').hitTestable(), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
