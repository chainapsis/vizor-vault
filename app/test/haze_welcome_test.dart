import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/welcome_screen.dart';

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
      final omitsDisplayHeading = viewport.textScale > 1.5;
      expect(
        find.bySemanticsLabel('Your own path.'),
        omitsDisplayHeading ? findsNothing : findsOneWidget,
      );
      expect(find.bySemanticsLabel('Vizor Vault'), findsOneWidget);
      expect(find.text('Haze'), findsNothing);
      expect(
        find.text('Your own\npath.'),
        omitsDisplayHeading ? findsNothing : findsOneWidget,
      );
      expect(
        find.text('Offline QR signer. Keys stay on this phone.'),
        findsOneWidget,
      );
      expect(find.byType(Image), findsOneWidget);
      expect(find.text('Get started'), findsNothing);
      final create = find.byKey(const ValueKey('welcome-create'));
      final restore = find.byKey(const ValueKey('welcome-restore'));
      final createRect = tester.getRect(create);
      final restoreRect = tester.getRect(restore);
      expect(createRect.top, greaterThanOrEqualTo(47));
      expect(restoreRect.bottom, lessThanOrEqualTo(viewport.size.height - 34));
      expect(tester.getSize(create).height, greaterThanOrEqualTo(48));
      expect(tester.getSize(restore).height, greaterThanOrEqualTo(48));
      var brandScrolled = false;
      if (viewport.textScale == 1) {
        expect(
          createRect.top,
          greaterThan(viewport.size.height * .7),
        );
      } else {
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'haze-welcome-initial',
          viewport: viewport,
          primaryControls: const ['Create a wallet', 'Restore a wallet'],
          evidence: const {
            'scrollOffset': 0,
            'safeAreaTop': 47,
            'safeAreaBottom': 34,
            'actionsVisibleWithoutScroll': true,
          },
        );
        final scrollable = tester.state<ScrollableState>(
          find.byType(Scrollable).first,
        );
        if (scrollable.position.maxScrollExtent > 0) {
          scrollable.position.jumpTo(scrollable.position.maxScrollExtent);
          await tester.pumpAndSettle();
          brandScrolled = true;
          expect(tester.getRect(create), createRect);
          expect(tester.getRect(restore), restoreRect);
        }
      }
      await tester.tap(create);
      expect(choices, ['create']);
      await tester.tap(restore);
      expect(choices, ['create', 'restore']);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'haze-welcome',
        viewport: viewport,
        primaryControls: const ['Create a wallet', 'Restore a wallet'],
        evidence: {
          'safeAreaTop': 47,
          'safeAreaBottom': 34,
          'bundledFonts': true,
          'capturePosition': brandScrolled
              ? 'brand content scrolled; actions remain pinned'
              : 'initial viewport; actions remain pinned',
        },
      );
    });
  }
}
