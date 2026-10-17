import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/haze_components.dart';
import 'package:seal/ui/verified_value_flow.dart';

void main() {
  const recipientAddress =
      'utest1recipientaddresswithenoughcharactersforseveralfourcharactergroups';
  const ownedExternalAddress =
      'tmOwnerControlledAddressThatMustRemainARecipientOutput123456789';
  const retainedAddress =
      'utest1verifiedchangeaddresswithenoughcharactersforseveralgroups';
  final rawMemo = '00a1${List.filled(254, 'ef').join()}';

  VerifiedValueFlowFacts facts({bool retainedAddressKnown = true}) =>
      VerifiedValueFlowFacts(
        source: const VerifiedValueSource(
          accountLabel: 'Account 7',
          selectedInputZat: 345678901,
          poolLabel: 'Orchard',
        ),
        outputs: [
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.recipient,
            amountZat: 100000000,
            poolLabel: 'Orchard',
            address: recipientAddress,
            memo: VerifiedMemoFacts(
              displayText: 'For the field guide',
              rawHex: rawMemo,
            ),
          ),
          const VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.recipient,
            amountZat: 200000000,
            poolLabel: 'Transparent',
            address: ownedExternalAddress,
          ),
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.retained,
            amountZat: 45668901,
            poolLabel: 'Ironwood',
            address: retainedAddressKnown ? retainedAddress : null,
          ),
        ],
        networkFeeZat: 10000,
      );

  test('copies the supplied output list into immutable presentation facts', () {
    final outputs = <VerifiedValueOutput>[];
    final value = VerifiedValueFlowFacts(
      source: const VerifiedValueSource(
        accountLabel: 'Main',
        selectedInputZat: 1,
        poolLabel: 'Orchard',
      ),
      outputs: outputs,
      networkFeeZat: 0,
    );
    outputs.add(
      const VerifiedValueOutput(
        ownership: VerifiedOutputOwnership.recipient,
        amountZat: 1,
        poolLabel: 'Orchard',
      ),
    );

    expect(value.outputs, isEmpty);
    expect(
      () => value.outputs.add(
        const VerifiedValueOutput(
          ownership: VerifiedOutputOwnership.retained,
          amountZat: 1,
          poolLabel: 'Orchard',
        ),
      ),
      throwsUnsupportedError,
    );
  });

  testWidgets(
    'shows supplied sources, recipients, retained outputs and one fee',
    (tester) async {
      await _pump(tester, facts());

      expect(find.text('From Account 7'), findsOneWidget);
      expect(find.text('Selected input'), findsOneWidget);
      expect(find.text('Input pool · Orchard'), findsOneWidget);
      expect(find.text('Recipient 1 of 2'), findsOneWidget);
      expect(find.text('Recipient 2 of 2'), findsOneWidget);
      expect(find.text('Change retained'), findsOneWidget);
      expect(find.text('Recipient output · Orchard'), findsOneWidget);
      expect(find.text('Recipient output · Transparent'), findsOneWidget);
      expect(find.text('Change output · Ironwood'), findsOneWidget);
      expect(find.text('Network fee'), findsOneWidget);
      expect(find.text('Total debit'), findsNothing);

      expect(find.text(_chunked(recipientAddress)), findsOneWidget);
      expect(find.text(_chunked(ownedExternalAddress)), findsOneWidget);
      expect(find.text(_chunked(retainedAddress)), findsOneWidget);
      expect(find.text('For the field guide'), findsOneWidget);
      expect(find.text(rawMemo), findsNothing);
      await tester.tap(
        find.byKey(const ValueKey('verified-value-output-memo-bytes-0')),
      );
      await tester.pumpAndSettle();
      expect(find.text(_chunked(rawMemo)), findsOneWidget);

      expect(
        _semantics(tester, const ValueKey('verified-value-source')),
        'From Account 7, selected input 3.45678901 ZEC, input pool Orchard',
      );
      expect(
        _semantics(tester, const ValueKey('verified-value-output-summary-1')),
        'Recipient 2 of 2, 2 ZEC',
      );
      expect(
        _semantics(tester, const ValueKey('verified-value-output-pool-1')),
        'Recipient output, Transparent',
      );
      expect(
        _semantics(tester, const ValueKey('verified-value-output-address-1')),
        'Full address, $ownedExternalAddress',
      );
      expect(
        _semantics(tester, const ValueKey('verified-value-network-fee')),
        'Network fee, 0.0001 ZEC',
      );
    },
  );

  testWidgets('does not invent an address missing from a verified projection', (
    tester,
  ) async {
    await _pump(tester, facts(retainedAddressKnown: false));

    expect(
      find.byKey(const ValueKey('verified-value-output-address-2')),
      findsNothing,
    );
    expect(find.text('Change output · Ironwood'), findsOneWidget);
    expect(find.text(_chunked(retainedAddress)), findsNothing);
  });

  testWidgets('supports zero or multiple retained outputs without inference', (
    tester,
  ) async {
    final source = const VerifiedValueSource(
      accountLabel: 'Main',
      selectedInputZat: 300010000,
      poolLabel: 'Orchard',
    );
    const recipient = VerifiedValueOutput(
      ownership: VerifiedOutputOwnership.recipient,
      amountZat: 300000000,
      poolLabel: 'Transparent',
      address: recipientAddress,
    );

    await _pump(
      tester,
      VerifiedValueFlowFacts(
        source: source,
        outputs: const [recipient],
        networkFeeZat: 10000,
      ),
    );
    expect(find.text('Change retained'), findsNothing);
    expect(find.text('No change returned'), findsOneWidget);

    await _pump(
      tester,
      VerifiedValueFlowFacts(
        source: source,
        outputs: const [
          recipient,
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.retained,
            amountZat: 8000,
            poolLabel: 'Orchard',
          ),
          VerifiedValueOutput(
            ownership: VerifiedOutputOwnership.retained,
            amountZat: 2000,
            poolLabel: 'Ironwood',
          ),
        ],
        networkFeeZat: 0,
      ),
    );
    expect(find.text('Change retained 1 of 2'), findsOneWidget);
    expect(find.text('Change retained 2 of 2'), findsOneWidget);
  });

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets('reflows every fact at 320 pixels and 200% in $brightness', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

      await _pump(tester, facts(), brightness: brightness);

      expect(tester.takeException(), isNull);
      final flow = tester.getRect(
        find.byKey(const ValueKey('verified-value-flow')),
      );
      expect(flow.left, greaterThanOrEqualTo(0));
      expect(flow.right, lessThanOrEqualTo(320));
      for (var index = 0; index < 3; index++) {
        expect(
          find.byKey(ValueKey('verified-value-output-summary-$index')),
          findsOneWidget,
        );
        expect(
          find.byKey(ValueKey('verified-value-output-pool-$index')),
          findsOneWidget,
        );
      }
      expect(find.text(_chunked(recipientAddress)), findsOneWidget);
      expect(find.text(_chunked(ownedExternalAddress)), findsOneWidget);
      expect(find.text(_chunked(retainedAddress)), findsOneWidget);
    });
  }
}

Future<void> _pump(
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

String _semantics(WidgetTester tester, ValueKey<String> key) =>
    tester.getSemantics(find.byKey(key)).label;

String _chunked(String value) => HazeChunkedValue.groups(value).join(' ');
