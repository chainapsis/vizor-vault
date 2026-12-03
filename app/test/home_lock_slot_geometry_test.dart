import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/home/widgets/lock_slot_geometry.dart';

void main() {
  testWidgets('ignores inactive keyed boxes during Home replacement', (
    tester,
  ) async {
    final slotKey = GlobalKey();
    final viewportKey = GlobalKey();
    final oldBranchKey = UniqueKey();
    Widget home() => SizedBox(
      key: viewportKey,
      width: 402,
      height: 874,
      child: Align(
        alignment: Alignment.topCenter,
        child: SizedBox(key: slotKey, width: 186, height: 286),
      ),
    );

    await tester.pumpWidget(KeyedSubtree(key: oldBranchKey, child: home()));
    expect(
      renderedLockSlot(slotKey: slotKey, viewportKey: viewportKey),
      isNotNull,
    );

    var sampledInactiveKeys = false;
    await tester.pumpWidget(
      Builder(
        builder: (_) {
          // The outgoing branch has been deactivated but not yet unmounted.
          expect(slotKey.currentContext?.mounted, isTrue);
          expect(viewportKey.currentContext?.mounted, isTrue);
          sampledInactiveKeys = true;
          expect(
            renderedLockSlot(slotKey: slotKey, viewportKey: viewportKey),
            isNull,
          );
          return const SizedBox();
        },
      ),
    );
    expect(sampledInactiveKeys, isTrue);
    expect(tester.takeException(), isNull);

    // The same keys can be laid out and measured again on the next Home.
    await tester.pumpWidget(home());
    expect(
      renderedLockSlot(slotKey: slotKey, viewportKey: viewportKey),
      isNotNull,
    );
    expect(tester.takeException(), isNull);
  });

  testWidgets('reads scroll paint movement without another layout', (
    tester,
  ) async {
    final slotKey = GlobalKey();
    final viewportKey = GlobalKey();
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: SizedBox(
          key: viewportKey,
          child: SingleChildScrollView(
            controller: scroll,
            child: Column(
              children: [
                const SizedBox(height: 200),
                SizedBox(key: slotKey, width: 186, height: 286),
                const SizedBox(height: 1000),
              ],
            ),
          ),
        ),
      ),
    );
    final before = renderedLockSlot(
      slotKey: slotKey,
      viewportKey: viewportKey,
    )!;
    scroll.jumpTo(139);
    // The scene camera samples this before the next layout/paint pass.
    final after = renderedLockSlot(slotKey: slotKey, viewportKey: viewportKey)!;
    expect(after.top, before.top - 139);
    expect(after.size, before.size);
  });
}
