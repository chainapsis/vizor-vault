import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/secret_text_field.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        '${platform.name} masked 64-character caret remains visible at $scale',
        (tester) async {
          debugDefaultTargetPlatformOverride = platform;
          tester.view
            ..physicalSize = const Size(375, 812)
            ..devicePixelRatio = 1;
          tester.platformDispatcher.textScaleFactorTestValue = scale;
          final input = VaultPasswordController();
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            input.dispose();
            tester.view.reset();
            tester.platformDispatcher.clearTextScaleFactorTestValue();
            debugDefaultTargetPlatformOverride = null;
          });
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: Scaffold(
                body: Center(
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 24),
                    child: VaultSecretTextField(
                      label: 'Password',
                      controller: input,
                      enabled: true,
                    ),
                  ),
                ),
              ),
            ),
          );
          final field = find.byType(VaultSecretTextField);
          await tester.tap(field);
          await tester.pump();
          // Public synthetic marker only, never a stored vault credential.
          final fixture = 'Public9!' * 8;
          tester.testTextInput.enterText(fixture);
          await tester.pump();
          await tester.pump();
          final mask = find.text('•' * 64);
          expect(mask, findsOneWidget);
          final scroll = tester.state<ScrollableState>(
            find.descendant(of: field, matching: find.byType(Scrollable)),
          );
          final viewport = tester.getRect(
            find.descendant(of: field, matching: find.byType(ClipRect)).first,
          );
          final caret = tester.getRect(
            find.descendant(
              of: field,
              matching: find.byWidgetPredicate(
                (widget) => widget is SizedBox && widget.width == 2,
              ),
            ),
          );
          expect(scroll.position.pixels, greaterThan(0));
          expect(caret.left, greaterThanOrEqualTo(viewport.left));
          expect(caret.right, lessThanOrEqualTo(viewport.right + .01));
          final lineHeight = tester.getSize(mask).height;
          expect(lineHeight, closeTo(24 * scale, .1));
          tester.testTextInput.updateEditingValue(
            TextEditingValue(
              text: fixture,
              selection: const TextSelection.collapsed(offset: 0),
            ),
          );
          await tester.pump();
          await tester.pump();
          expect(scroll.position.pixels, closeTo(0, .01));
          final body = tester.element(field).type.body;
          if (platform == TargetPlatform.android) {
            expect(tester.widget<Text>(mask).style!.fontSize, body.fontSize);
          } else {
            expect(
              tester.widget<Text>(mask).style!.fontSize,
              greaterThan(body.fontSize!),
            );
          }
          await tester.tap(find.bySemanticsLabel('Show password'));
          await tester.pump();
          final revealed = tester.widget<Text>(find.text(fixture));
          expect(revealed.style!.fontSize, body.fontSize);
          expect(revealed.style!.letterSpacing, body.letterSpacing);
          expect(
            tester.getSize(find.text(fixture)).height,
            closeTo(lineHeight, .1),
          );
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
