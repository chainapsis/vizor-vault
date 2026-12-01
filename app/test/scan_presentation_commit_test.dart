import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/widgets/scan_presentation_commit.dart';

void main() {
  testWidgets(
    'static selected content completes its rendered-frame barrier once',
    (tester) async {
      final binding = Object();
      var receipts = 0;
      var completed = false;
      Widget content() => Directionality(
        textDirection: TextDirection.ltr,
        child: ScanPresentationCommit(
          binding: binding,
          onRendered: () async {
            receipts++;
            await WidgetsBinding.instance.endOfFrame;
            completed = true;
          },
          child: const Text('Verified public request'),
        ),
      );
      await tester.pumpWidget(content());
      expect(receipts, 1);
      expect(completed, isFalse);
      expect(tester.binding.hasScheduledFrame, isTrue);
      await tester.pump();
      expect(completed, isTrue);
      await tester.pumpWidget(content());
      expect(receipts, 1);
    },
  );

  testWidgets('unselected content cannot retire a native presentation', (
    tester,
  ) async {
    var receipts = 0;
    await tester.pumpWidget(
      ScanPresentationCommit(
        binding: null,
        onRendered: () async {
          receipts++;
        },
        child: const SizedBox(),
      ),
    );
    await tester.pump();
    expect(receipts, 0);
  });
}
