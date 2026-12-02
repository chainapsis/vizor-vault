import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/design/widgets/vault_status_title.dart';
import 'package:vizor_vault/core/design/widgets/vault_icon.dart';

import 'support/design_capture.dart' show loadCaptureFonts;

class _NonlinearScaler extends TextScaler {
  const _NonlinearScaler();

  @override
  double scale(double fontSize) => fontSize * 1.2 + 14;

  @override
  double get textScaleFactor => 2;
}

Widget _host({
  required Widget child,
  double width = 288,
  TextScaler scaler = const TextScaler.linear(2),
  TextDirection direction = TextDirection.ltr,
  Locale locale = const Locale('en'),
  bool bold = false,
  double letterSpacing = 0,
}) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  home: Builder(
    builder: (context) => Localizations.override(
      context: context,
      locale: locale,
      child: MediaQuery(
        data: MediaQuery.of(context)
            .copyWith(textScaler: scaler, boldText: bold),
        child: Directionality(
          textDirection: direction,
          child: Scaffold(
            body: Center(
              child: SizedBox(
                width: width,
                child: DefaultTextStyle.merge(
                  style: TextStyle(letterSpacing: letterSpacing),
                  child: child,
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  ),
);

RenderParagraph _paragraph(WidgetTester tester) => tester.renderObject(
  find.descendant(
    of: find.byType(VaultStatusTitle),
    matching: find.byType(RichText),
  ),
);

double _wordWidth(RenderParagraph paragraph, String word, {double? fontSize}) {
  final painter = TextPainter(
    text: TextSpan(
      text: word,
      style: paragraph.text.style!.copyWith(fontSize: fontSize),
    ),
    textDirection: paragraph.textDirection,
    textScaler: paragraph.textScaler,
    locale: paragraph.locale,
  )..layout();
  final width = painter.width;
  painter.dispose();
  return width;
}

void _expectWholeWord(RenderParagraph paragraph, String title, String word) {
  final start = title.indexOf(word);
  expect(start, greaterThanOrEqualTo(0));
  expect(
    paragraph.getBoxesForSelection(
      TextSelection(baseOffset: start, extentOffset: start + word.length),
    ),
    hasLength(1),
    reason: 'The rendered word must occupy one line, not character fragments.',
  );
}

void main() {
  setUpAll(loadCaptureFonts);
  const title = 'Address check unavailable';

  for (final width in [358.0, 288.0, 240.0]) {
    for (final scale in [1.0, 2.0]) {
      testWidgets('whole-word title fits width=$width scale=$scale', (
        tester,
      ) async {
        final semantics = tester.ensureSemantics();
        try {
          await tester.pumpWidget(
            _host(
              width: width,
              scaler: TextScaler.linear(scale),
              child: const VaultStatusTitle(title),
            ),
          );
          final paragraph = _paragraph(tester);
          final fontSize = paragraph.text.style!.fontSize!;
          final natural = _wordWidth(paragraph, 'unavailable', fontSize: 28);
          if (natural <= width) {
            expect(
              fontSize,
              28,
              reason: 'Fitting titles keep the original role.',
            );
          } else {
            expect(fontSize, allOf(greaterThanOrEqualTo(16), lessThan(28)));
          }
          expect(
            _wordWidth(paragraph, 'unavailable'),
            lessThanOrEqualTo(width),
          );
          _expectWholeWord(paragraph, title, 'unavailable');
          expect(paragraph.text.style!.height, VaultType.status.height);
          expect(paragraph.text.style!.fontFamily, VaultType.brandFamily);
          expect(
            paragraph.text.style!.fontFeatures,
            VaultType.status.fontFeatures,
          );
          expect(find.text(title), findsOneWidget);
          expect(find.bySemanticsLabel(title), findsOneWidget);
          expect(tester.takeException(), isNull);
        } finally {
          semantics.dispose();
        }
      });
    }
  }

  testWidgets(
    'actual nonlinear scaler, locale, direction and inherited font spacing',
    (tester) async {
      const scaler = _NonlinearScaler();
      await tester.pumpWidget(
        _host(
          width: 260,
          scaler: scaler,
          direction: TextDirection.rtl,
          locale: const Locale('en', 'GB'),
          letterSpacing: 2,
          child: const VaultStatusTitle(title, textAlign: TextAlign.start),
        ),
      );
      final paragraph = _paragraph(tester);
      expect(paragraph.textScaler.scale(28), scaler.scale(28).clamp(0, 42));
      expect(paragraph.textDirection, TextDirection.rtl);
      expect(paragraph.locale, const Locale('en', 'GB'));
      expect(paragraph.text.style!.letterSpacing, 2);
      expect(paragraph.textAlign, TextAlign.start);
      expect(
        scaler.scale(paragraph.text.style!.fontSize!),
        greaterThanOrEqualTo(scaler.scale(16)),
      );
      expect(_wordWidth(paragraph, 'unavailable'), lessThanOrEqualTo(260));
      _expectWholeWord(paragraph, title, 'unavailable');
    },
  );

  testWidgets('bold text is measured using the same weight it renders', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(width: 260, bold: true, child: const VaultStatusTitle(title)),
    );
    final paragraph = _paragraph(tester);
    expect(paragraph.text.style!.fontWeight, FontWeight.bold);
    expect(_wordWidth(paragraph, 'unavailable'), lessThanOrEqualTo(260));
    _expectWholeWord(paragraph, title, 'unavailable');
  });

  testWidgets(
    'breaks are permitted only when the word cannot fit at body floor',
    (tester) async {
      const word = 'Supercalifragilisticexpialidocious';
      await tester.pumpWidget(
        _host(width: 100, child: const VaultStatusTitle(word)),
      );
      final paragraph = _paragraph(tester);
      expect(paragraph.text.style!.fontSize, 16);
      expect(paragraph.textScaler.scale(16), 24);
      expect(_wordWidth(paragraph, word), greaterThan(100));
      expect(
        paragraph.getBoxesForSelection(
          const TextSelection(baseOffset: 0, extentOffset: word.length),
        ),
        hasLength(greaterThan(1)),
      );
      expect(find.text(word), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('nonbreaking spaces stay within the same measured run', (
    tester,
  ) async {
    const heading = 'View\u00a0in\u00a0private';
    await tester.pumpWidget(
      _host(width: 260, child: const VaultStatusTitle(heading)),
    );
    final paragraph = _paragraph(tester);
    expect(_wordWidth(paragraph, heading), lessThanOrEqualTo(260));
    _expectWholeWord(paragraph, heading, heading);
    expect(find.text(heading), findsOneWidget);
  });

  testWidgets(
    'current status block keeps title cap and full-scaled source detail',
    (tester) async {
      await tester.pumpWidget(
        _host(
          width: 320,
          child: const VaultStatusBlock(
            icon: VaultGlyph.warning,
            title: title,
            body: 'Return home and scan the address again.',
            liveRegion: true,
          ),
        ),
      );
      final heading = find.descendant(
        of: find.byType(VaultStatusBlock),
        matching: find.byWidgetPredicate(
          (w) => w is VaultStatusTitle && w.title == title,
        ),
      );
      expect(heading, findsOneWidget);
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: heading, matching: find.byType(RichText)).first,
      );
      _expectWholeWord(paragraph, title, 'unavailable');
      expect(paragraph.text.style!.fontSize, 28);
      expect(paragraph.textScaler.scale(28), 42);
      final body = tester.widget<Text>(
        find.text('Return home and scan the address again.'),
      );
      expect(body.style!.fontSize, 16);
      expect(body.style!.height, 24 / 16);
      final bodyParagraph = tester.renderObject<RenderParagraph>(
        find.descendant(
          of: find.text('Return home and scan the address again.'),
          matching: find.byType(RichText),
        ),
      );
      expect(bodyParagraph.textScaler.scale(16), 32);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('unbounded width keeps the original status style', (
    tester,
  ) async {
    await tester.pumpWidget(
      _host(
        scaler: TextScaler.noScaling,
        child: Row(children: const [VaultStatusTitle('Ready')]),
      ),
    );
    final paragraph = _paragraph(tester);
    expect(paragraph.text.style!.fontSize, 28);
    expect(paragraph.text.style!.height, 32 / 28);
    expect(tester.takeException(), isNull);
  });
}
