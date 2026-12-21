import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';

/// Checks the painted address and its reading order, not just its presence.
void expectAddressLayout(WidgetTester tester, Finder finder) {
  final address = tester.widget<AddressBlock>(finder).address;
  final spoken = ScreenCopy.fullAddress(address);
  expect(spoken, 'Full address, $address');
  final addresses = <SemanticsNode>[];
  void collect(SemanticsNode candidate) {
    if (candidate.label.contains(address)) addresses.add(candidate);
    candidate.visitChildren((child) {
      collect(child);
      return true;
    });
  }

  collect(tester.getSemantics(finder));
  expect(
    addresses,
    hasLength(1),
    reason:
        'A merged fact row must still expose its full address exactly once.',
  );
  final text = tester.widget<Text>(
    find.descendant(of: finder, matching: find.byType(Text)),
  );
  expect(text.semanticsLabel, spoken);

  final paragraph = tester.renderObject<RenderParagraph>(
    find.descendant(of: finder, matching: find.byType(RichText)),
  );
  expect(
    paragraph.text.toPlainText(includeSemanticsLabels: false),
    address,
    reason: 'One unbroken string: no spaces, groups or shortening.',
  );
  expect(paragraph.textDirection, TextDirection.ltr);
  expect(paragraph.didExceedMaxLines, isFalse);
  final colors = <Color?>{};
  paragraph.text.visitChildren((span) {
    if (span is TextSpan && span.text != null) colors.add(span.style?.color);
    return true;
  });
  expect(colors, hasLength(1), reason: 'An address has one shade.');
  final lines = paragraph.getBoxesForSelection(
    TextSelection(baseOffset: 0, extentOffset: address.length),
  );
  expect(lines.length, greaterThan(1));
  for (final line in lines) {
    // A line may end with its 0.2-point tracking past the edge.
    expect(line.left, closeTo(lines.first.left, .01));
    expect(line.right, lessThanOrEqualTo(paragraph.size.width + .2));
  }
}
