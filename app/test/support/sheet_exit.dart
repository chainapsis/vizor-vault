import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/theme/design_tokens.dart';
import 'package:vizor_vault/core/design/widgets/vault_sheet.dart';

Future<void> expectSheetExit(
  WidgetTester tester,
  Finder content,
  Future<void> Function() dismiss, {
  List<int> frames = const [16, 48, 96, 140],
  Finder? surface,
}) async {
  final card =
      surface ??
      find
          .descendant(
            of: find.byType(VaultFloatingSheet),
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Material &&
                  widget.shape is RoundedSuperellipseBorder,
            ),
          )
          .first;
  final bottom = tester.view.physicalSize.height / tester.view.devicePixelRatio;
  final initial = tester.getRect(card);
  final element = tester.element(content);
  final inside = tester.getRect(content);
  var top = initial.top;
  var elapsed = 0;
  await dismiss();
  await tester.pump();
  for (final time in frames) {
    await tester.pump(Duration(milliseconds: time - elapsed));
    elapsed = time;
    expect(content, findsOneWidget, reason: 'content at ${time}ms');
    expect(tester.element(content), same(element));
    final rect = tester.getRect(card);
    final text = tester.getRect(content);
    expect(rect.top, greaterThan(top));
    expect(rect.top, lessThan(bottom));
    expect(rect.width, closeTo(initial.width, .01));
    expect(rect.height, closeTo(initial.height, .01));
    expect(text.size.isEmpty, isFalse);
    expect(text.top - rect.top, closeTo(inside.top - initial.top, .01));
    expect(text.overlaps(rect), isTrue);
    if (time <= 96) expect(text.top, lessThan(bottom));
    RenderObject? node = tester.renderObject(content);
    while (node != null) {
      if (node is RenderOpacity) expect(node.opacity, 1);
      if (node is RenderAnimatedOpacity) expect(node.opacity.value, 1);
      if (node is RenderOffstage) expect(node.offstage, isFalse);
      node = node.parent;
    }
    top = rect.top;
  }
  await tester.pump(
    VaultSheetTokens.exit -
        Duration(milliseconds: elapsed) +
        const Duration(milliseconds: 1),
  );
  await tester.pump();
  expect(element.mounted, isFalse);
}
