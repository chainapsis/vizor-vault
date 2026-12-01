import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/widgets/action_dock.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/review/review_format.dart' show formatZat;
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart' show loadCaptureFonts;
import 'support/approval_caption_visibility.dart';

const output = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY');
const source = String.fromEnvironment(
  'VAULT_CAPTURE_SOURCE_REVISION',
  defaultValue: 'working-tree',
);
const useCompactCaptions = bool.fromEnvironment(
  'VAULT_POLISH3_COMPACT_CAPTIONS',
);
const captions = {
  'payment-small': 'Send',
  'payment': 'Send',
  'payment-long': 'Send',
  'keep': 'Keep in wallet',
  'migration': 'Move funds',
  'delegate': 'Delegate',
};
const amounts = {
  'payment-small': 75000,
  'payment': 200000,
  'payment-long': 7999999912345678,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final dense in [false, true]) {
    testWidgets(
      'short compact approval preserves the pending control footprint $dense',
      (tester) async {
        final size = dense ? const Size(320, 568) : const Size(375, 812);
        tester.view
          ..devicePixelRatio = 3
          ..physicalSize = size * 3;
        tester.platformDispatcher.textScaleFactorTestValue = dense ? 2 : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        Widget subject(String? progress) => MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            bottomNavigationBar: ReviewApprovalDock(
              binding: 'delegate',
              showCancel: false,
              label: 'Slide to delegate',
              compactLabel: 'Delegate',
              progressLabel: progress,
              onCompleted: () {},
              onCancel: () {},
            ),
          ),
        );
        await tester.pumpWidget(subject(null));
        final dock = tester.getRect(find.byType(ReviewApprovalDock));
        final readyPill = tester.getRect(find.byType(SlideToApprove));
        await tester.pumpWidget(subject(ScreenCopy.enterWalletPasscode));
        await tester.pump();
        final pendingDock = tester.getRect(find.byType(ReviewApprovalDock));
        expect(pendingDock.left, dock.left);
        expect(pendingDock.right, dock.right);
        expect(pendingDock.bottom, dock.bottom);
        final caption = find.text(ScreenCopy.enterWalletPasscode);
        final captionRect = tester.getRect(caption);
        final pill = tester.getRect(
          find.byKey(const ValueKey('review-approval-progress')),
        );
        final paragraph = tester.renderObject<RenderParagraph>(
          find.descendant(of: caption, matching: find.byType(RichText)),
        );
        if (dense) {
          expect(
            pill.height,
            moreOrLessEquals(
              math.max(56, math.max(20, captionRect.height) + 28),
            ),
          );
          expect(
            pendingDock.height - dock.height,
            moreOrLessEquals(pill.height - readyPill.height),
          );
        } else {
          expect(pendingDock, dock);
        }
        expect(paragraph.text.style!.fontSize, 16);
        expect(paragraph.textScaler.scale(16), dense ? 32 : 16);
        expect(paragraph.didExceedMaxLines, isFalse);
        expect(pill.contains(captionRect.topLeft), isTrue);
        expect(pill.contains(captionRect.bottomRight), isTrue);
        expect(pendingDock.top, greaterThanOrEqualTo(0));
        expect(pendingDock.bottom, lessThanOrEqualTo(size.height));
        expect(caption.hitTestable(), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
    testWidgets(
      'compact caption keeps complete intent through pointer and assistive approval $dense',
      (tester) async {
        final semantics = tester.ensureSemantics();
        final size = dense ? const Size(320, 568) : const Size(375, 812);
        tester.view
          ..devicePixelRatio = 3
          ..physicalSize = size * 3;
        tester.platformDispatcher.textScaleFactorTestValue = dense ? 2 : 1;
        addTearDown(tester.view.reset);
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        var completions = 0;
        var cancellations = 0;
        const full = 'Slide to send 0.00075 ZEC';
        Widget subject(String binding) => MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            bottomNavigationBar: ReviewApprovalDock(
              binding: binding,
              label: full,
              compactLabel: 'Send',
              onCompleted: () => completions++,
              onCancel: () => cancellations++,
              approvalSemanticsIdentifier: VaultSemanticIds.reviewApprove,
              cancelSemanticsIdentifier: VaultSemanticIds.requestCancel,
            ),
          ),
        );
        await tester.pumpWidget(subject('first'));
        final control = find.byKey(const ValueKey('slide-to-approve-control'));
        final knob = find.byKey(const ValueKey('slide-to-approve-knob'));
        final text = find.byKey(const ValueKey('slide-to-approve-label'));
        void checkIntent() {
          expect(visibleApprovalCaption(tester.widget<Text>(text)), full);
          expect(tester.getSemantics(find.byType(SlideToApprove)).label, full);
        }

        checkIntent();
        var gesture = await tester.startGesture(tester.getCenter(knob));
        await gesture.moveTo(tester.getCenter(control));
        await tester.pump();
        checkIntent();
        expect(completions, 0);
        await gesture.cancel();
        await tester.pumpAndSettle();
        checkIntent();
        final track = tester.getRect(control);
        final end = Offset(
          track.right - tester.getSize(knob).width / 2 - 4,
          track.center.dy,
        );
        gesture = await tester.startGesture(tester.getCenter(knob));
        await gesture.moveTo(end);
        await tester.pump();
        expect(completions, 0);
        checkIntent();
        await gesture.up();
        await tester.pumpAndSettle();
        expect(completions, 1);
        await tester.pumpWidget(subject('assistive'));
        await tester.pump();
        checkIntent();
        tester.semantics.tap(
          vaultSemanticsControl(VaultSemanticIds.reviewApprove),
        );
        await tester.pumpAndSettle();
        expect(completions, 2);
        await tester.tap(find.byKey(const ValueKey('review-cancel-request')));
        expect(cancellations, 1);
        expect(tester.takeException(), isNull);
        semantics.dispose();
      },
    );
  }
  testWidgets(
    'shared amount digits stay exact and caller typography survives',
    (tester) async {
      for (final amount in [1, 100000, 123456789, 2100000000000000]) {
        for (final family in [null, 'Geist Mono']) {
          await tester.pumpWidget(
            MaterialApp(
              home: Scaffold(
                body: VaultAmountText(
                  amount,
                  style: family == null ? null : TextStyle(fontFamily: family),
                ),
              ),
            ),
          );
          final text = tester.widget<Text>(find.byType(Text).first);
          expect(
            text.textSpan!.toPlainText(),
            '${splitZat(amount).significant}\u00a0TAZ',
          );
          expect(text.semanticsLabel, formatZat(amount));
          expect(
            text.textSpan!.style!.fontFeatures,
            contains(const ui.FontFeature.tabularFigures()),
          );
          expect(text.textSpan!.style!.fontFamily, family);
        }
      }
    },
  );
  for (final dense in [false, true]) {
    for (final dark in [false, true]) {
      for (final bottom in [34.0, 48.0]) {
        testWidgets(
          'common approval ${dense ? 'dense' : 'normal'} ${dark ? 'dark' : 'light'} bottom$bottom',
          (tester) async {
            final size = dense ? const Size(320, 568) : const Size(375, 812);
            tester.view
              ..devicePixelRatio = 3
              ..physicalSize = size * 3
              ..padding = FakeViewPadding(top: 141, bottom: bottom * 3)
              ..viewPadding = FakeViewPadding(top: 141, bottom: bottom * 3);
            tester.platformDispatcher.textScaleFactorTestValue = dense ? 2 : 1;
            addTearDown(tester.view.reset);
            addTearDown(
              tester.platformDispatcher.clearTextScaleFactorTestValue,
            );
            final metrics = <Map<String, Object?>>[];
            final semantics = tester.ensureSemantics();
            for (final entry in const {
              'payment-small': 'Slide to send 0.00075 ZEC',
              'payment': 'Slide to send 0.002 ZEC',
              'payment-long': 'Slide to send 79999999.12345678 ZEC',
              'keep': 'Slide to keep in wallet',
              'migration': 'Slide to move funds',
              'delegate': 'Slide to delegate',
            }.entries) {
              final key = GlobalKey();
              await tester.pumpWidget(
                RepaintBoundary(
                  key: key,
                  child: MaterialApp(
                    debugShowCheckedModeBanner: false,
                    theme: buildAppTheme(
                      dark ? Brightness.dark : Brightness.light,
                    ),
                    home: Scaffold(
                      body: SafeArea(
                        child: ListView(
                          padding: EdgeInsets.all(
                            VaultSpacing.pageInset(size.width),
                          ),
                          children: [
                            const Text('Review payment'),
                            if (amounts[entry.key] case final amount?) ...[
                              const Text('Recipient receives'),
                              VaultAmountText(amount, style: VaultType.value),
                            ],
                          ],
                        ),
                      ),
                      bottomNavigationBar: ReviewApprovalDock(
                        binding: entry.key,
                        label: entry.value,
                        compactLabel: useCompactCaptions
                            ? captions[entry.key]
                            : null,
                        onCompleted: () {},
                        onCancel: () {},
                      ),
                    ),
                  ),
                ),
              );
              await tester.pumpAndSettle();
              final dock = tester.getRect(find.byType(VaultActionDock));
              final slider = tester.getRect(
                find.byKey(const ValueKey('slide-to-approve-control')),
              );
              final cancel = tester.getRect(
                find.byKey(const ValueKey('review-cancel-request')),
              );
              final label = find.byKey(
                const ValueKey('slide-to-approve-label'),
              );
              final paragraph = tester.renderObject<RenderParagraph>(
                find
                    .descendant(of: label, matching: find.byType(RichText))
                    .first,
              );
              final boxes = paragraph.getBoxesForSelection(
                TextSelection(
                  baseOffset: 0,
                  extentOffset: paragraph.text.toPlainText().length,
                ),
              );
              final data = <String, Object?>{
                'flow': 'Common approval',
                'screen_id': entry.key,
                'sourceRevision': source,
                'hostOnly': true,
                'devicePixelRatio': 3,
                'viewport': [size.width, size.height],
                'textScale': dense ? 2 : 1,
                'theme': dark ? 'dark' : 'light',
                'safeTop': 47,
                'safeBottom': bottom,
                'label': entry.value,
                'bodyAmountZat': amounts[entry.key],
                'bodyCanonicalAmount': amounts[entry.key] == null
                    ? null
                    : formatZat(amounts[entry.key]!),
                'compactCaptionProvided': useCompactCaptions,
                'visibleCaption': visibleApprovalCaption(
                  tester.widget<Text>(label),
                ),
                'dockHeight': dock.height,
                'dockFraction': dock.height / size.height,
                'sliderHeight': slider.height,
                'sliderWidth': slider.width,
                'cancelSize': [cancel.width, cancel.height],
                'sameRow': (slider.center.dy - cancel.center.dy).abs() < 1,
                'labelLines': boxes.map((box) => box.top).toSet().length,
                'labelFontSize': paragraph.text.style!.fontSize,
                'labelScale': paragraph.textScaler.scale(16) / 16,
              };
              metrics.add(data);
              expect(tester.takeException(), isNull);
              expect(cancel.width, greaterThanOrEqualTo(48));
              expect(cancel.height, greaterThanOrEqualTo(48));
              expect(slider.height, greaterThanOrEqualTo(48));
              expect(cancel.bottom, lessThanOrEqualTo(size.height - bottom));
              expect(slider.bottom, lessThanOrEqualTo(size.height - bottom));
              expect(paragraph.didExceedMaxLines, isFalse);
              expect(slider.contains(tester.getRect(label).topLeft), isTrue);
              expect(
                slider.contains(tester.getRect(label).bottomRight),
                isTrue,
              );
              expect(
                tester.getSemantics(find.byType(SlideToApprove)).label,
                entry.value,
              );
              if (amounts[entry.key] case final amount?) {
                final body = find.descendant(
                  of: find.byType(VaultAmountText),
                  matching: find.byType(Text),
                );
                expect(
                  tester.widget<Text>(body).semanticsLabel,
                  formatZat(amount),
                );
                final valueParagraph = tester.renderObject<RenderParagraph>(
                  find.descendant(
                    of: find.byType(VaultAmountText),
                    matching: find.byType(RichText),
                  ),
                );
                final value = valueParagraph.text.toPlainText();
                expect(value, '${splitZat(amount).significant}\u00a0TAZ');
                final numberBoxes = valueParagraph.getBoxesForSelection(
                  TextSelection(
                    baseOffset: 0,
                    extentOffset: value.indexOf('\u00a0TAZ'),
                  ),
                );
                expect(
                  numberBoxes.map((box) => box.top).toSet(),
                  hasLength(1),
                  reason: 'Body number remains whole',
                );
              }
              if (output.isNotEmpty) {
                final name =
                    '${entry.key}-${dense ? 'dense' : 'normal'}-${dark ? 'dark' : 'light'}-${bottom.toInt()}';
                await tester.runAsync(() async {
                  final dir = Directory(output)..createSync(recursive: true);
                  final boundary =
                      key.currentContext!.findRenderObject()!
                          as RenderRepaintBoundary;
                  final image = await boundary.toImage(pixelRatio: 3);
                  final bytes = await image.toByteData(
                    format: ui.ImageByteFormat.png,
                  );
                  image.dispose();
                  File('${dir.path}/$name.png')
                      .writeAsBytesSync(bytes!.buffer.asUint8List());
                  File('${dir.path}/$name.json')
                      .writeAsStringSync('${jsonEncode(data)}\n');
                });
              }
            }
            if (output.isNotEmpty) {
              File(
                '$output/metrics-${dense ? 'dense' : 'normal'}-${dark ? 'dark' : 'light'}-${bottom.toInt()}.json',
              ).writeAsStringSync('${jsonEncode(metrics)}\n');
            }
            semantics.dispose();
          },
        );
      }
    }
  }
}
