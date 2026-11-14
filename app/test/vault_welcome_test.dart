import 'dart:ui' show SemanticsAction;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/app_copy.dart';
import 'package:vault/ui/copy/app_messages.dart';
import 'package:vault/ui/copy/model_copy.dart';
import 'package:vault/ui/welcome_screen.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/design_capture.dart';
import 'support/vault_icon_finders.dart';

void main() {
  setUpAll(loadCaptureFonts);
  for (final viewport in captureViewports) {
    testWidgets(
      'welcome notice and growing actions do not overlap at ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport);
        tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
        addTearDown(tester.view.resetPadding);
        final notice = AppCopy.message(AppMessage.walletRemoved);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(viewport.brightness),
            home: WelcomeScreen(
              onCreate: () {},
              onRestore: () {},
              notice: notice,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final noticeRect = tester.getRect(find.text(notice));
        final create = find.byKey(const ValueKey('welcome-create'));
        final restore = find.byKey(const ValueKey('welcome-restore'));
        final horizontalCenter = viewport.size.width / 2;
        for (final surface in [
          find.text('Vizor Vault'),
          find.text('Your Zcash, under seal.'),
          create,
          restore,
        ]) {
          expect(
            tester.getRect(surface).center.dx,
            closeTo(horizontalCenter, 1),
          );
        }
        expect(noticeRect.bottom, lessThan(tester.getRect(create).top));
        for (final (button, label) in [
          (create, 'Create wallet'),
          (restore, 'Restore wallet'),
        ]) {
          final text = find.descendant(of: button, matching: find.text(label));
          final rect = tester.getRect(button);
          final textRect = tester.getRect(text);
          expect(rect.height, greaterThanOrEqualTo(56));
          expect(textRect.top, greaterThanOrEqualTo(rect.top));
          expect(textRect.bottom, lessThanOrEqualTo(rect.bottom));
          expect(textRect.center.dx, closeTo(rect.center.dx, .01));
          expect(tester.widget<Text>(text).textAlign, TextAlign.center);
          expect(
            MediaQuery.textScalerOf(tester.element(text)).scale(19),
            19 * viewport.textScale,
          );
        }
        await tester.ensureVisible(restore);
        await tester.pumpAndSettle();
        expect(restore.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('welcome testnet label shares the centered title axis', (
    tester,
  ) async {
    var network = 2;
    var epoch = 1000;
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      const MethodChannel('com.chainapsis.seal/native'),
      (call) async {
        expect(call.method, 'networkState');
        return {'version': 1, 'network': network, 'epoch': epoch};
      },
    );
    addTearDown(() async {
      network = 1;
      epoch++;
      await verifyNativeSignerNetwork();
      messenger.setMockMethodCallHandler(
        const MethodChannel('com.chainapsis.seal/native'),
        null,
      );
    });
    await verifyNativeSignerNetwork();

    const viewport = (
      name: '390-testnet-light',
      size: Size(390, 844),
      textScale: 1.0,
      brightness: Brightness.light,
    );
    configureCaptureViewport(tester, viewport);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: WelcomeScreen(onCreate: () {}, onRestore: () {}),
      ),
    );
    await tester.pumpAndSettle();

    final horizontalCenter = viewport.size.width / 2;
    for (final surface in [
      find.text('Vizor Vault'),
      find.text('Your Zcash, under seal.'),
      find.text(signerNetworkState.signerNetworkLabel),
      find.byKey(const ValueKey('welcome-create')),
      find.byKey(const ValueKey('welcome-restore')),
    ]) {
      expect(tester.getRect(surface).center.dx, closeTo(horizontalCenter, 1));
    }
    expect(tester.takeException(), isNull);
  });

  for (final viewport in [
    ...captureViewports,
    (
      name: '320-568-200-light',
      size: const Size(320, 568),
      textScale: 2.0,
      brightness: Brightness.light,
    ),
  ]) {
    testWidgets('welcome actions and artwork at ${viewport.name}', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      try {
        configureCaptureViewport(tester, viewport);
        tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
        addTearDown(tester.view.resetPadding);
        final boundary = GlobalKey();
        final choices = <String>[];
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: WelcomeScreen(
                onCreate: () => choices.add('create'),
                onRestore: () => choices.add('restore'),
              ),
            ),
          ),
        );
        await tester.runAsync(
          () => precacheImage(
            const AssetImage('assets/artwork/welcome-seal.webp'),
            tester.element(find.byType(WelcomeScreen)),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.bySemanticsLabel('Vizor Vault'), findsOneWidget);
        expect(find.text('Your Zcash, under seal.'), findsOneWidget);
        final scrim = tester.getRect(
          find.byKey(const ValueKey('welcome-title-scrim')),
        );
        final caption = tester.getRect(find.text('Your Zcash, under seal.'));
        expect(scrim.width, viewport.size.width);
        expect(scrim.bottom, greaterThanOrEqualTo(caption.bottom + 47));
        expect(scrim.height, greaterThan(caption.bottom - scrim.top));

        expect(find.text('Haze'), findsNothing);
        expect(find.text('Vizor Vault'), findsOneWidget);
        expect(find.byType(Image), findsOneWidget);
        expect(find.text('Get started'), findsNothing);
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.screenWelcome),
          findsOneWidget,
        );
        expect(
          find.bySemanticsIdentifier(VaultSemanticIds.settingsEntry),
          findsNothing,
        );
        expect(findVaultIcon(VaultGlyph.settings), findsNothing);
        final create = find.bySemanticsIdentifier(VaultSemanticIds.setupCreate);
        final restore = find.bySemanticsIdentifier(
          VaultSemanticIds.setupRestore,
        );
        final createAction = find.descendant(
          of: create,
          matching: find.bySemanticsLabel('Create wallet'),
        );
        final restoreAction = find.descendant(
          of: restore,
          matching: find.bySemanticsLabel('Restore wallet'),
        );
        final createSemantics = tester.getSemantics(createAction);
        expect(createSemantics.label, 'Create wallet');
        expect(
          createSemantics.getSemanticsData().hasAction(SemanticsAction.tap),
          isTrue,
        );
        if (viewport.textScale == 1) {
          expect(
            tester.getRect(create).top,
            greaterThan(viewport.size.height * .7),
          );
          expect(
            tester.getRect(restore).bottom,
            lessThanOrEqualTo(viewport.size.height - 34),
          );
        } else {
          expect(
            find.byKey(const ValueKey('scroll-bottom-fade')),
            findsNothing,
          );
          if (const bool.fromEnvironment('UIUX_ROUND2_CAPTURE')) {
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'vault-welcome-initial',
              viewport: viewport,
              primaryControls: const ['Create wallet', 'Restore wallet'],
              evidence: const {
                'scrollOffset': 0,
                'safeAreaTop': 47,
                'safeAreaBottom': 34,
                'settingsEntry': false,
              },
            );
          }
          await tester.ensureVisible(create);
          await tester.pumpAndSettle();
        }
        expect(tester.getSize(create).height, greaterThanOrEqualTo(56));
        await tester.tap(createAction);
        expect(choices, ['create']);
        await tester.ensureVisible(restoreAction);
        await tester.pumpAndSettle();
        await tester.tap(restoreAction);
        expect(choices, ['create', 'restore']);
        if (const bool.fromEnvironment('UIUX_ROUND2_CAPTURE')) {
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'vault-welcome',
            viewport: viewport,
            primaryControls: const ['Create wallet', 'Restore wallet'],
            evidence: const {
              'safeAreaTop': 47,
              'safeAreaBottom': 34,
              'bundledFonts': true,
              'settingsEntry': false,
            },
          );
        }
      } finally {
        semantics.dispose();
      }
    });
  }
}
