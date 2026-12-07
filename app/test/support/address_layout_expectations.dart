import 'package:flutter/rendering.dart' show RenderParagraph;
import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';

/// Checks painted group boundaries and reading order, not just address visibility.
void expectAddressLayout(
  WidgetTester tester,
  Finder finder, {
  required List<String> groups,
  bool aligned = true,
}) {
  final value = tester.widget<VaultChunkedValue>(finder);
  expect(value.alignedColumns, aligned);
  expect((value.groupBuilder ?? VaultChunkedValue.groups)(value.value), groups);
  final spoken = ScreenCopy.fullAddress(value.value);
  final addresses = <SemanticsNode>[];
  void collect(SemanticsNode candidate) {
    if (candidate.label.contains(spoken) ||
        candidate.label.contains(value.value)) {
      addresses.add(candidate);
    }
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
  final node = addresses.single;
  var children = 0;
  node.visitChildren((_) {
    children++;
    return true;
  });
  expect(
    children,
    0,
    reason: 'The complete address has one reading order without duplicate group nodes.',
  );
  if (aligned) {
    final wrapper = tester.widget<Semantics>(
      find.descendant(of: finder, matching: find.byType(Semantics)).first,
    );
    expect(wrapper.excludeSemantics, isTrue);
    expect(wrapper.properties.label, spoken);
    final texts = find.descendant(of: finder, matching: find.byType(Text));
    expect(tester.widgetList<Text>(texts).map((text) => text.data), groups);
    final rows = <List<Rect>>[];
    for (var index = 0; index < groups.length; index++) {
      final text = texts.at(index);
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: text, matching: find.byType(RichText)),
      );
      expect(
        paragraph.getBoxesForSelection(
          TextSelection(baseOffset: 0, extentOffset: groups[index].length),
        ),
        hasLength(1),
        reason: 'A fitting group must not split across lines.',
      );
      final rect = tester.getRect(text);
      if (rows.isEmpty || (rows.last.first.top - rect.top).abs() > .01) {
        rows.add([]);
      }
      rows.last.add(rect);
    }
    expect(rows.length, greaterThan(1));
    for (final row in rows) {
      for (var column = 0; column < row.length; column++) {
        expect(row[column].left, closeTo(rows.first[column].left, .01));
        expect(row[column].width, closeTo(rows.first[column].width, .01));
        if (column > 0) {
          expect(row[column].left, greaterThan(row[column - 1].right));
        }
      }
    }
  } else {
    final text = tester.widget<Text>(
      find.descendant(of: finder, matching: find.byType(Text)),
    );
    expect(text.semanticsLabel, spoken);
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(of: finder, matching: find.byType(RichText)),
    );
    expect(paragraph.text.toPlainText(), groups.join(' '));
    var offset = 0;
    for (final group in groups) {
      expect(
        paragraph.getBoxesForSelection(
          TextSelection(
            baseOffset: offset,
            extentOffset: offset + group.length,
          ),
        ),
        hasLength(1),
        reason: 'Ordinary wrapping must keep each fitting group whole.',
      );
      offset += group.length + 1;
    }
  }
}
