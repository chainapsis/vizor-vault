import 'dart:ui' show BoxHeightStyle;

import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_icon.dart';
import 'package:vizor_vault/features/signing/review/review_inline_warnings.dart';

import 'support/design_capture.dart';

void main() {
  setUpAll(loadCaptureFonts);

  for (final viewport in captureViewports) {
    for (final bold in [false, true]) {
      for (final fee in [true, false]) {
        final name = fee ? 'fee' : 'change-index';
        testWidgets(
          '$name warning mark follows the first line ${viewport.name} bold=$bold',
          (tester) async {
            configureCaptureViewport(tester, viewport);
            final boundary = GlobalKey();
            final copy = fee
                ? ScreenCopy.feeAboveStandardWarning
                : ScreenCopy.changeIndexUnusualWarning;
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: buildAppTheme(viewport.brightness),
                  builder: (context, child) => MediaQuery(
                    data: MediaQuery.of(context).copyWith(boldText: bold),
                    child: child!,
                  ),
                  home: Scaffold(
                    body: Padding(
                      padding: const EdgeInsets.fromLTRB(24, 80, 24, 24),
                      child: fee
                          ? const NetworkFeeWarning()
                          : const ChangeIndexUnusualWarning(),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final warningContext = tester.element(find.text(copy));
            expect(
              tester.widget<Text>(find.text(copy)).style?.color,
              warningContext.colors.inkSecondary,
            );
            expect(
              tester.widget<VaultIcon>(find.byType(VaultIcon)).color,
              warningContext.colors.warnInk,
            );
            final paragraph = tester.renderObject<RenderParagraph>(
              find.descendant(
                of: find.text(copy),
                matching: find.byType(RichText),
              ),
            );
            final boxes = paragraph.getBoxesForSelection(
              TextSelection(baseOffset: 0, extentOffset: copy.length),
              boxHeightStyle: BoxHeightStyle.strut,
            );
            expect(boxes, isNotEmpty);
            final first = boxes.first;
            final firstLineCenter = paragraph.localToGlobal(
              Offset(first.left, (first.top + first.bottom) / 2),
            );
            final mark = tester.getRect(find.byType(VaultIcon));
            expect(mark.center.dy, closeTo(firstLineCenter.dy, 1));
            expect(mark.right, lessThan(firstLineCenter.dx));
            if (!fee || viewport.textScale == 2) {
              expect(boxes.last.bottom, greaterThan(first.bottom));
            }
            expect(paragraph.didExceedMaxLines, isFalse);
            expect(tester.takeException(), isNull);
            if (!bold) {
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario: 'inline-warning-$name',
                viewport: viewport,
                primaryControls: const [],
                evidence: {
                  'markCenterY': mark.center.dy,
                  'firstLineCenterY': firstLineCenter.dy,
                  'wrapped': boxes.last.bottom > first.bottom,
                },
              );
            }
          },
        );
      }
    }
  }
}
