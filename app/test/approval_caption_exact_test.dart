import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';

import 'support/design_capture.dart' show loadCaptureFonts;

const out = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY');
const revision = String.fromEnvironment(
  'VAULT_CAPTURE_SOURCE_REVISION',
  defaultValue: 'working-tree',
);

String paintedText(InlineSpan span) {
  if (span is TextSpan) {
    return (span.text ?? '') + (span.children ?? []).map(paintedText).join();
  }
  final box = (span as WidgetSpan).child as SizedBox;
  return (box.child! as Text).data!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final dense in [false, true]) {
    for (final dark in [false, true]) {
      testWidgets(
        'exact approval glyphs ${dense ? '320-200' : '375-100'} ${dark ? 'dark' : 'light'}',
        (tester) async {
          final size = dense ? const Size(320, 568) : const Size(375, 812);
          tester.view
            ..physicalSize = size * 3
            ..devicePixelRatio = 3
            ..padding = const FakeViewPadding(top: 141, bottom: 144)
            ..viewPadding = const FakeViewPadding(top: 141, bottom: 144);
          tester.platformDispatcher.textScaleFactorTestValue = dense ? 2 : 1;
          addTearDown(tester.view.reset);
          addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
          final semantics = tester.ensureSemantics();
          for (final amount in [
            '0.00000001',
            '0.00075',
            '0.002',
            '1.23456789',
            '20999999.99999999',
            '21000000',
          ]) {
            final label = 'Slide to send $amount ZEC';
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
                        children: const [Text('Exact approval caption')],
                      ),
                    ),
                    bottomNavigationBar: ReviewApprovalDock(
                      binding: amount,
                      label: label,
                      compactLabel: 'Send',
                      onCompleted: () {},
                      onCancel: () {},
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final labelFinder = find.byKey(
              const ValueKey('slide-to-approve-label'),
            );
            final text = tester.widget<Text>(labelFinder);
            final visible =
                text.data ??
                paintedText(text.textSpan!).replaceAll('\u200b', '');
            expect(visible, label);
            expect(
              tester.getSemantics(find.byType(SlideToApprove)).label,
              label,
            );
            final track = tester.getRect(
              find.byKey(const ValueKey('slide-to-approve-control')),
            );
            final clip = tester.widget<ClipRRect>(
              find
                  .ancestor(of: labelFinder, matching: find.byType(ClipRRect))
                  .first,
            );
            final shape = clip.borderRadius
                .resolve(TextDirection.ltr)
                .toRRect(track);
            final paragraphs = find.descendant(
              of: labelFinder,
              matching: find.byType(RichText),
            );
            final glyphs = <Map<String, Object?>>[];
            final numberAtoms = <String>[];
            for (final element in paragraphs.evaluate()) {
              final p = element.renderObject! as RenderParagraph;
              final raw = p.text.toPlainText();
              final transform = p.getTransformTo(null);
              for (var i = 0; i < raw.length; i++) {
                if (RegExp(r'\s').hasMatch(raw[i]) ||
                    raw.codeUnitAt(i) == 0xfffc ||
                    raw.codeUnitAt(i) == 0x200b) {
                  continue;
                }
                final glyph = p
                    .getBoxesForSelection(
                      TextSelection(baseOffset: i, extentOffset: i + 1),
                    )
                    .single;
                final rect = MatrixUtils.transformRect(
                  transform,
                  glyph.toRect(),
                );
                for (final point in [
                  rect.topLeft,
                  rect.topRight,
                  rect.bottomLeft,
                  rect.bottomRight,
                ]) {
                  expect(
                    shape.inflate(.1).contains(point),
                    isTrue,
                    reason: '$label glyph ${raw[i]} $rect outside $shape',
                  );
                }
                glyphs.add({
                  'text': raw[i],
                  'bounds': [rect.left, rect.top, rect.right, rect.bottom],
                });
              }
              if (RegExp(r'^[\d.]+$').hasMatch(raw)) {
                numberAtoms.add(raw);
                final rows = <double>{};
                for (var i = 0; i < raw.length; i++) {
                  rows.add(
                    p
                        .getBoxesForSelection(
                          TextSelection(baseOffset: i, extentOffset: i + 1),
                        )
                        .single
                        .top,
                  );
                }
                expect(
                  rows,
                  hasLength(1),
                  reason: 'Numeric atom must never split',
                );
                final style = p.text.style!;
                expect(
                  p.textScaler.scale(style.fontSize!) *
                      transform.getMaxScaleOnAxis(),
                  closeTo(dense ? 32 : 16, .01),
                );
              }
            }
            expect(glyphs, isNotEmpty);
            expect(numberAtoms.join(), amount);
            expect(numberAtoms.length, inInclusiveRange(1, 2));
            if (numberAtoms.length == 2) {
              expect(numberAtoms.first, '${amount.split('.').first}.');
              expect(numberAtoms.last, amount.split('.').last);
            }
            expect(track.bottom, lessThanOrEqualTo(size.height - 48));
            expect(tester.takeException(), isNull);
            if (out.isNotEmpty) {
              final stem =
                  '$amount-${dense ? '320-200' : '375-100'}-${dark ? 'dark' : 'light'}';
              await tester.runAsync(() async {
                final dir = Directory(out)..createSync(recursive: true);
                final boundary =
                    key.currentContext!.findRenderObject()!
                        as RenderRepaintBoundary;
                final image = await boundary.toImage(pixelRatio: 3);
                final png = await image.toByteData(
                  format: ui.ImageByteFormat.png,
                );
                image.dispose();
                File('${dir.path}/$stem.png')
                    .writeAsBytesSync(png!.buffer.asUint8List());
                File('${dir.path}/$stem.json').writeAsStringSync(
                  jsonEncode({
                    'revision': revision,
                    'label': label,
                    'visible': visible,
                    'semantic': label,
                    'glyphs': glyphs,
                    'numberAtoms': numberAtoms,
                    'selectedTextScale': dense ? 2 : 1,
                    'logicalViewport': [size.width, size.height],
                    'safeArea': {'top': 47, 'bottom': 48},
                    'clipRadius': shape.trRadiusX,
                    'track': [track.left, track.top, track.right, track.bottom],
                    'dpr': 3,
                    'hostOnly': true,
                  }),
                );
              });
            }
            if (amount == '20999999.99999999') {
              final before = tester.getRect(find.byType(ReviewApprovalDock));
              await tester.pumpWidget(
                MaterialApp(
                  theme: buildAppTheme(
                    dark ? Brightness.dark : Brightness.light,
                  ),
                  home: Scaffold(
                    bottomNavigationBar: ReviewApprovalDock(
                      binding: amount,
                      label: label,
                      compactLabel: 'Send',
                      enabled: false,
                      progressLabel: 'Approve payment',
                      onCompleted: () {},
                      onCancel: () {},
                    ),
                  ),
                ),
              );
              await tester.pump();
              final pending = tester.getRect(find.byType(ReviewApprovalDock));
              expect(pending.left, before.left);
              expect(pending.right, before.right);
              expect(pending.bottom, before.bottom);
              expect(pending.height, greaterThanOrEqualTo(56));
              expect(
                find.text('Approve payment').hitTestable(),
                findsOneWidget,
              );
              expect(tester.takeException(), isNull);
            }
          }
          semantics.dispose();
        },
      );
    }
  }
}
