import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/recovery/screens/phrase_close_help_screen.dart';

import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final viewport in remainingScreenViewports) {
    testWidgets(
      'delayed phrase closure help stays usable at ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        debugDefaultTargetPlatformOverride = viewport.size.width == 375
            ? TargetPlatform.iOS
            : TargetPlatform.android;
        addTearDown(() => debugDefaultTargetPlatformOverride = null);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: const PhraseCloseHelpScreen(),
            ),
          ),
        );
        await tester.pump(const Duration(milliseconds: 300));
        final help = vaultControl('vault.phrase.close_help.action');
        await tester.ensureVisible(help);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'phrase-close-delayed',
          viewport: viewport,
          primaryControls: const ['vault.phrase.close_help.action'],
          evidence: const {
            'scope': 'Host render of public delayed-closure guidance only; no secret fixture or native cleanup claim',
          },
        );
        await tester.tap(help);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.textContaining('Close and reopen the app'), findsOneWidget);
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'phrase-close-help',
          viewport: viewport,
          primaryControls: const ['vault.phrase.close_help.action'],
        );
        await tester.ensureVisible(help);
        await tester.tap(help);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 300));
        expect(find.textContaining('Close and reopen the app'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }
}
