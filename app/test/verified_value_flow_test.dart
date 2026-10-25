import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/haze_components.dart';
import 'package:vault/ui/review_route.dart';
import 'package:vault/ui/verified_value_flow.dart';

void main() {
  const address =
      'utest1recipientaddresswithenoughcharactersforseveralfourcharactergroups';
  VerifiedValueFlowFacts facts({
    String? pool = 'Ironwood',
    String? source = 'Ironwood',
    String action = 'Send',
    bool crossPool = false,
    List<VerifiedValueOutput>? outputs,
  }) => VerifiedValueFlowFacts(
    source: VerifiedValueSource(
      accountLabel: 'Main',
      selectedInputZat: 1000000,
      poolLabel: source,
    ),
    outputs:
        outputs ??
        [
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.recipient,
            amountZat: 200000,
            poolLabel: pool,
            address: address,
            memo: const VerifiedMemoFacts(
              displayText: 'For the field guide',
              rawHex: '00a1',
            ),
          ),
          const VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.retained,
            amountZat: 790000,
            poolLabel: 'Ironwood',
            address: 'utest1change',
          ),
        ],
    networkFeeZat: 10000,
    externalDebitZat: 210000,
    action: action,
    crossPoolAmountsPublic: crossPool,
  );
  test('facts snapshot supplied outputs without mutating authorization', () {
    final outputs = <VerifiedValueOutput>[];
    final snapshot = facts(outputs: outputs);
    outputs.add(
      const VerifiedValueOutput(
        ownership: VerifiedOutputOwnership.recipient,
        amountZat: 1,
        poolLabel: 'Ironwood',
      ),
    );
    expect(snapshot.outputs, isEmpty);
    expect(() => snapshot.outputs.clear(), throwsUnsupportedError);
  });
  testWidgets(
    'exact recipient amount, route, fee, change and debit appear in order',
    (tester) async {
      await pump(tester, facts());
      expect(
        tester
            .getSemantics(find.byKey(const ValueKey('review-action-amount')))
            .label,
        'Send 0.002 ZEC',
      );
      expect(find.text('Private payment'), findsOneWidget);
      expect(find.text('Network fee'), findsOneWidget);
      expect(find.text('Back to you'), findsOneWidget);
      expect(find.text('Total leaving Main'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(ReviewRoute),
          matching: find.bySemanticsLabel('Recipient pool, Ironwood'),
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is HazeChunkedValue && w.value == address,
        ),
        findsOneWidget,
      );
      expect(find.text('For the field guide'), findsOneWidget);
      expect(find.text('Raw memo bytes'), findsNothing);
      await tester.ensureVisible(find.text('Transaction details'));
      await tester.tap(find.text('Transaction details'));
      await tester.pumpAndSettle();
      expect(find.text('Raw memo bytes'), findsOneWidget);
      expect(find.bySemanticsLabel('Recipient 1, 0.002 ZEC'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.bySemanticsLabel('Back to you, 0.0079 ZEC'),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: find.byType(BottomSheet),
          matching: find.bySemanticsLabel('Recipient pool, Ironwood'),
        ),
        findsOneWidget,
      );
      expect(find.bySemanticsLabel('Change pool, Ironwood'), findsOneWidget);
      expect(
        find.byWidgetPredicate(
          (w) => w is HazeChunkedValue && w.value == '00a1',
        ),
        findsOneWidget,
      );
      expect(
        find.byWidgetPredicate(
          (w) => w is HazeChunkedValue && w.value == 'utest1change',
        ),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
    },
  );
  for (final (pool, source, cross, title) in [
    ('Transparent', 'Ironwood', false, 'Public recipient'),
    ('Ironwood', 'Transparent', false, 'Includes public funds'),
    ('Ironwood', 'Orchard', true, 'Shielded recipient'),
    (null, null, false, 'Checked payment'),
  ]) {
    testWidgets('privacy reflects only verified $pool from $source', (
      tester,
    ) async {
      await pump(tester, facts(pool: pool, source: source, crossPool: cross));
      expect(find.text(title), findsOneWidget);
      expect(find.text('Private payment'), findsNothing);
      if (cross) {
        expect(
          find.textContaining('Cross-pool amounts are public.'),
          findsOneWidget,
        );
      }
    });
  }
  testWidgets(
    'missing pool and address remain absent; no fabricated route tag',
    (tester) async {
      await pump(tester, facts(source: null, pool: null));
      final route = tester.widget<ReviewRoute>(find.byType(ReviewRoute));
      expect(route.sourcePool, isNull);
      expect(route.destinations.single.pool, isNull);
      expect(find.text('Unified receiver'), findsNothing);
    },
  );
  testWidgets('zero and multiple retained outputs remain distinct', (
    tester,
  ) async {
    await pump(
      tester,
      facts(
        outputs: const [
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.recipient,
            amountZat: 990000,
            poolLabel: 'Ironwood',
            address: address,
          ),
        ],
      ),
    );
    expect(
      find.byKey(const ValueKey('verified-value-no-change')),
      findsNothing,
    );
    await pump(
      tester,
      facts(
        outputs: const [
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.recipient,
            amountZat: 200000,
            poolLabel: 'Ironwood',
            address: address,
          ),
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.retained,
            amountZat: 390000,
            poolLabel: 'Ironwood',
          ),
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.retained,
            amountZat: 400000,
            poolLabel: 'Orchard',
          ),
        ],
      ),
    );
    expect(find.text('Back to you 1 of 2'), findsOneWidget);
    expect(find.text('Back to you 2 of 2'), findsOneWidget);
  });
  testWidgets('bar is omitted when the supplied amounts do not reconcile', (
    tester,
  ) async {
    await pump(tester, facts(outputs: const []));
    expect(find.byType(TweenAnimationBuilder<double>), findsNothing);
    expect(find.text('Network fee'), findsOneWidget);
  });
  for (final brightness in Brightness.values) {
    testWidgets('320 at 200% keeps complete values in $brightness', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await pump(tester, facts(), brightness: brightness);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(
        find.byWidgetPredicate(
          (w) => w is HazeChunkedValue && w.value == address,
        ),
        findsOneWidget,
      );
    });
  }
}

Future<void> pump(
  WidgetTester tester,
  VerifiedValueFlowFacts facts, {
  Brightness brightness = Brightness.light,
}) => tester.pumpWidget(
  MaterialApp(
    theme: buildAppTheme(brightness),
    home: Scaffold(
      body: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: VerifiedValueFlow(facts: facts),
        ),
      ),
    ),
  ),
);
