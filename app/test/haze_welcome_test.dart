import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/welcome_screen.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);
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
          AssetImage(
            viewport.brightness == Brightness.dark
                ? 'assets/artwork/welcome-night.webp'
                : 'assets/artwork/welcome-paper.webp',
          ),
          tester.element(find.byType(WelcomeScreen)),
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.bySemanticsLabel('Privacy by default'), findsOneWidget);
      expect(find.bySemanticsLabel('Vizor Vault'), findsOneWidget);
      expect(find.text('Haze'), findsNothing);
      expect(find.text('Privacy\nby default'), findsOneWidget);
      expect(find.byType(Image), findsOneWidget);
      expect(find.text('Get started'), findsNothing);
      final create = find.byKey(const ValueKey('welcome-create'));
      final restore = find.byKey(const ValueKey('welcome-restore'));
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
          findsOneWidget,
        );
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'haze-welcome-initial',
          viewport: viewport,
          primaryControls: const ['Create wallet', 'Restore wallet'],
          evidence: const {
            'scrollOffset': 0,
            'safeAreaTop': 47,
            'safeAreaBottom': 34,
          },
        );
        await tester.ensureVisible(create);
        await tester.pumpAndSettle();
      }
      expect(tester.getSize(create).height, greaterThanOrEqualTo(56));
      await tester.tap(create);
      expect(choices, ['create']);
      await tester.ensureVisible(restore);
      await tester.pumpAndSettle();
      await tester.tap(restore);
      expect(choices, ['create', 'restore']);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'haze-welcome',
        viewport: viewport,
        primaryControls: const ['Create wallet', 'Restore wallet'],
        evidence: const {
          'safeAreaTop': 47,
          'safeAreaBottom': 34,
          'bundledFonts': true,
        },
      );
    });
  }
}
