import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/signer_network.dart';
import 'package:seal/ui/haze_components.dart';
import 'package:seal/data/review.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/transaction_value_flow.dart';

import 'support/design_capture.dart';
import 'support/independent_batch_fakes.dart';
import 'support/multiple_recipient_fakes.dart';
import 'support/request_fakes.dart';

void main() {
  setUpAll(loadCaptureFonts);

  testWidgets('shows the complete validated ordinary value equation', (
    tester,
  ) async {
    final review = TransactionReview.fromNative(requestReviewFixture('a' * 64));
    final inputs = (review.fields['inputs'] as List)
        .cast<Map<String, dynamic>>();
    final inputTotal = inputs.fold<int>(
      0,
      (sum, input) => sum + (input['value_zat'] as int),
    );
    final recipient = review.external['amount_zat'] as int;
    final change = review.change['amount_zat'] as int;
    expect(inputTotal, recipient + review.feeZat + change);

    await _pumpFlow(tester, TransactionValueFlow.transaction(review: review));

    expect(find.text('From Account\u00A00'), findsOneWidget);
    expect(find.text('Selected input'), findsOneWidget);
    expect(find.text(formatZat(inputTotal)), findsOneWidget);
    expect(find.text(_zatNumber(recipient)), findsOneWidget);
    final recipientAmount = tester.widget<Text>(
      find.byKey(const ValueKey('value-flow-recipient-number-0')),
    );
    expect(recipientAmount.style?.fontFamily, 'Geist');
    expect(recipientAmount.style?.fontSize, 24);
    expect(
      recipientAmount.style?.fontFeatures,
      contains(const FontFeature.tabularFigures()),
    );
    expect(find.text(formatZat(review.feeZat)), findsOneWidget);
    expect(find.text(formatZat(change)), findsOneWidget);
    expect(find.text('Input pool · Ironwood'), findsOneWidget);
    expect(find.text('Recipient output · Ironwood'), findsOneWidget);
    expect(find.text('Change output · Ironwood'), findsOneWidget);
    expect(_chunked(review.external['address'] as String), findsOneWidget);
    expect(_chunked(review.change['address'] as String), findsOneWidget);
    expect(find.text('Memo'), findsOneWidget);
    expect(find.text('Memo contents'), findsNothing);
    expect(find.textContaining('balance', findRichText: true), findsNothing);
  });

  testWidgets('keeps every recipient visible in one transaction', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final review = TransactionReview.fromNative(
      multipleRecipientReview(count: 3),
    );

    await _pumpFlow(tester, TransactionValueFlow.transaction(review: review));

    for (var index = 0; index < review.recipients.length; index++) {
      final recipient = review.recipients[index];
      expect(
        find.byKey(ValueKey('value-flow-recipient-role-$index')),
        findsOneWidget,
      );
      _expectSingleLineRole(tester, index);
      expect(
        find.text(_zatNumber(recipient['amount_zat'] as int)),
        findsOneWidget,
      );
      if (index > 0) {
        final disclosure = find.byKey(
          ValueKey('value-flow-recipient-disclosure-$index'),
        );
        await tester.ensureVisible(disclosure);
        await tester.tap(disclosure);
        await tester.pumpAndSettle();
      }
      expect(_chunked(recipient['address'] as String), findsOneWidget);
      expect(
        _semanticsLabel(
          tester,
          ValueKey('value-flow-recipient-address-$index'),
        ),
        contains(recipient['address'] as String),
      );
    }
    expect(find.text('Recipient output · Ironwood'), findsNWidgets(3));
    expect(find.text('Memo'), findsNWidgets(3));
    expect(find.text('Memo contents'), findsNothing);
    final secondMemoDisclosure = find.byKey(
      const ValueKey('value-flow-recipient-memo-1'),
    );
    await tester.ensureVisible(secondMemoDisclosure);
    await tester.tap(secondMemoDisclosure);
    await tester.pumpAndSettle();
    expect(find.text('Memo contents'), findsOneWidget);
    expect(find.text(review.recipientMemoText(1)), findsOneWidget);
    final secondMemoBytes = find.byKey(
      const ValueKey('value-flow-recipient-memo-bytes-1'),
    );
    await tester.ensureVisible(secondMemoBytes);
    await tester.tap(secondMemoBytes);
    await tester.pumpAndSettle();
    expect(find.text('All 512 bytes'), findsOneWidget);
    expect(find.text(review.recipientMemoHex(1)), findsOneWidget);
  });

  testWidgets('scopes an independent batch item to its own transaction', (
    tester,
  ) async {
    final batch = IndependentBatchReview.fromNative(
      independentBatchReview(count: 3),
    );
    final item = batch.items[1];

    expect(
      item.inputs.single['value_zat'],
      item.recipientZat + item.feeZat + (item.change['amount_zat'] as int),
    );
    await _pumpFlow(tester, TransactionValueFlow.batchItem(item: item));

    expect(_chunked(item.external['address'] as String), findsOneWidget);
    expect(find.text(_zatNumber(item.recipientZat)), findsOneWidget);
    expect(find.text(formatZat(item.feeZat)), findsOneWidget);
    for (final other in [batch.items.first, batch.items.last]) {
      expect(_chunked(other.external['address'] as String), findsNothing);
    }
  });

  testWidgets('preserves every canonical multiple-recipient memo byte', (
    tester,
  ) async {
    final review = _canonicalMultipleRecipientReview();

    await _pumpFlow(tester, TransactionValueFlow.transaction(review: review));

    for (var index = 0; index < review.recipients.length; index++) {
      if (index > 0) {
        await _expand(
          tester,
          ValueKey('value-flow-recipient-disclosure-$index'),
        );
      }
      expect(
        _chunked(review.recipients[index]['address'] as String),
        findsOneWidget,
      );
      await _expand(tester, ValueKey('value-flow-recipient-memo-$index'));
      expect(find.text(review.recipientMemoText(index)), findsWidgets);
      await _expand(tester, ValueKey('value-flow-recipient-memo-bytes-$index'));
      expect(find.text(review.recipientMemoHex(index)), findsOneWidget);
    }
  });

  testWidgets('keeps every canonical batch memo scoped to its item', (
    tester,
  ) async {
    final batch = _canonicalIndependentBatchReview();

    for (final item in batch.items) {
      await _pumpFlow(tester, TransactionValueFlow.batchItem(item: item));

      expect(_chunked(item.external['address'] as String), findsOneWidget);
      for (final other in batch.items.where(
        (candidate) => candidate.index != item.index,
      )) {
        expect(_chunked(other.external['address'] as String), findsNothing);
      }
      await _expand(tester, const ValueKey('value-flow-recipient-memo-0'));
      expect(find.text(item.memoText), findsOneWidget);
      await _expand(
        tester,
        const ValueKey('value-flow-recipient-memo-bytes-0'),
      );
      expect(find.text(item.memoHex), findsOneWidget);
    }
  });

  testWidgets('shows trimmed zeros in the secondary colour', (tester) async {
    final review = TransactionReview.fromNative(requestReviewFixture('c' * 64));
    await _pumpFlow(tester, TransactionValueFlow.transaction(review: review));

    final finder = find.byKey(const ValueKey('value-flow-recipient-number-0'));
    final context = tester.element(finder);
    final number = tester.widget<Text>(finder);
    final inherited = number.style!.color;
    expect(inherited, Theme.of(context).colorScheme.onSurface);
    expect(_colouredRuns(number.textSpan!, inherited), [
      ('0.002', inherited),
      ('00000', context.secondaryText),
    ]);
    expect(
      _semanticsLabel(tester, const ValueKey('value-flow-recipient-summary-0')),
      'To recipient, 0.00200000 ZEC',
    );

    final fee = find.descendant(
      of: find.byKey(const ValueKey('value-flow-fee')),
      matching: find.byType(Text),
    );
    final feeText = tester.widget<Text>(fee.at(fee.evaluate().length - 1));
    expect(feeText.semanticsLabel, '0.00010000 ZEC');
    expect(feeText.textSpan!.toPlainText(), '0.00010000 ZEC');
    final feeColour = feeText.textSpan!.style?.color;
    expect(feeColour, isNotNull);
    expect(_colouredRuns(feeText.textSpan!, null), [
      ('0.0001', feeColour),
      ('0000', context.secondaryText),
      (' ZEC', feeColour),
    ]);
    expect(
      _semanticsLabel(tester, const ValueKey('value-flow-fee')),
      'Network fee, 0.00010000 ZEC',
    );
  });

  testWidgets('keeps retained change neutral rather than verified green', (
    tester,
  ) async {
    for (final brightness in Brightness.values) {
      final review = TransactionReview.fromNative(
        requestReviewFixture('c' * 64),
      );
      await _pumpFlow(
        tester,
        TransactionValueFlow.transaction(review: review),
        brightness: brightness,
      );
      final changeAmount = find.descendant(
        of: find.byKey(const ValueKey('value-flow-change')),
        matching: find.byType(HazeAmountText),
      );
      final context = tester.element(changeAmount);
      final color = tester.widget<HazeAmountText>(changeAmount).style?.color;
      expect(color, Theme.of(context).colorScheme.onSurface);
      expect(color, isNot(context.positiveMark));
      expect(find.text('Returns to Account 0'), findsOneWidget);
      expect(
        _semanticsLabel(tester, const ValueKey('value-flow-change')),
        startsWith('Change retained, 0.00790000 ZEC, Returns to Account 0,'),
      );
    }
  });

  testWidgets('groups full addresses and breaks only between groups', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    final review = TransactionReview.fromNative(requestReviewFixture('c' * 64));
    await _pumpFlow(tester, TransactionValueFlow.transaction(review: review));

    final recipient = review.external['address'] as String;
    final change = review.change['address'] as String;
    for (final address in [recipient, change]) {
      final chunked = _chunked(address);
      expect(chunked, findsOneWidget);
      final text = tester.widget<Text>(
        find.descendant(of: chunked, matching: find.byType(Text)),
      );
      expect(text.semanticsLabel, address);
      final plain = text.textSpan!.toPlainText();
      expect(plain.replaceAll(' ', ''), address);
      expect(plain.split(' ').first, 'utest1');
      expect(
        plain.split(' ').skip(1).every((group) => group.length <= 4),
        isTrue,
      );
      final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: chunked, matching: find.byType(RichText)),
      );
      var lines = 1;
      var top = paragraph
          .getOffsetForCaret(const TextPosition(offset: 0), Rect.zero)
          .dy;
      for (var offset = 1; offset < plain.length; offset++) {
        final next = paragraph
            .getOffsetForCaret(TextPosition(offset: offset), Rect.zero)
            .dy;
        if (next > top) {
          lines++;
          top = next;
          expect(plain[offset - 1], ' ', reason: 'line break at $offset');
        }
      }
      expect(lines, greaterThan(1));
    }
    expect(
      _semanticsLabel(tester, const ValueKey('value-flow-recipient-address-0')),
      'Recipient address, $recipient',
    );
    expect(
      _semanticsLabel(tester, const ValueKey('value-flow-change')),
      endsWith('address $change'),
    );
  });

  testWidgets('keeps a validated zero change output explicit', (tester) async {
    final response = jsonDecode(
      jsonEncode(requestReviewFixture('b' * 64)),
    ) as Map<String, dynamic>;
    final fields = response['review'] as Map<String, dynamic>;
    final recipient =
        (fields['external'] as Map<String, dynamic>)['amount_zat'] as int;
    final fee = fields['fee_zat'] as int;
    ((fields['inputs'] as List).single as Map<String, dynamic>)['value_zat'] =
        recipient + fee;
    (fields['change'] as Map<String, dynamic>)['amount_zat'] = 0;
    final review = TransactionReview.fromNative(response);

    await _pumpFlow(tester, TransactionValueFlow.transaction(review: review));

    expect(find.text('0.00000000 ZEC'), findsOneWidget);
    expect(find.text('No value returned'), findsOneWidget);
    expect(_chunked(review.change['address'] as String), findsOneWidget);
    expect(
      _semanticsLabel(tester, const ValueKey('value-flow-change')),
      contains('No value returned to Account 0'),
    );
  });

  testWidgets('reflows the maximum supported amount only at the decimal', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 740);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final response = jsonDecode(
      jsonEncode(requestReviewFixture('f' * 64)),
    ) as Map<String, dynamic>;
    final fields = response['review'] as Map<String, dynamic>;
    (fields['external'] as Map<String, dynamic>)['amount_zat'] =
        TransactionReview.maximumMoney;
    fields['fee_zat'] = 0;
    ((fields['inputs'] as List).single as Map<String, dynamic>)['value_zat'] =
        TransactionReview.maximumMoney;
    (fields['change'] as Map<String, dynamic>)['amount_zat'] = 0;
    final review = TransactionReview.fromNative(response);

    await _pumpFlow(tester, TransactionValueFlow.transaction(review: review));

    expect(tester.takeException(), isNull);
    expect(
      find.byKey(const ValueKey('value-flow-recipient-number-0')),
      findsNothing,
    );
    final integer = find.byKey(
      const ValueKey('value-flow-recipient-integer-0'),
    );
    final fraction = find.byKey(
      const ValueKey('value-flow-recipient-fraction-0'),
    );
    expect(find.text('21000000.'), findsOneWidget);
    expect(find.text('00000000'), findsOneWidget);
    _expectSingleLineText(tester, integer);
    _expectSingleLineText(tester, fraction);
    expect(
      tester.getTopLeft(fraction).dy,
      greaterThan(tester.getTopLeft(integer).dy),
    );
    expect(tester.getRect(integer).right, lessThanOrEqualTo(320));
    expect(tester.getRect(fraction).right, lessThanOrEqualTo(320));
    expect(
      _semanticsLabel(tester, const ValueKey('value-flow-recipient-summary-0')),
      'To recipient, 21000000.00000000 ZEC',
    );
  });

  testWidgets('keeps an empty recipient memo explicit inside its disclosure', (
    tester,
  ) async {
    final response = jsonDecode(
      jsonEncode(requestReviewFixture('d' * 64)),
    ) as Map<String, dynamic>;
    final fields = response['review'] as Map<String, dynamic>;
    final external = fields['external'] as Map<String, dynamic>;
    external['memo'] = [0xf6, ...List<int>.filled(511, 0)];
    external['memo_kind'] = 'empty';
    final review = TransactionReview.fromNative(response);

    await _pumpFlow(tester, TransactionValueFlow.transaction(review: review));
    expect(find.text('Empty memo'), findsNothing);
    final memo = find.byKey(const ValueKey('value-flow-recipient-memo-0'));
    await tester.ensureVisible(memo);
    await tester.tap(memo);
    await tester.pumpAndSettle();

    expect(find.text('Memo contents'), findsOneWidget);
    expect(find.text('Empty memo'), findsOneWidget);
  });

  testWidgets('exposes a read-only source-to-output semantic order', (
    tester,
  ) async {
    final review = TransactionReview.fromNative(requestReviewFixture('c' * 64));
    await _pumpFlow(tester, TransactionValueFlow.transaction(review: review));

    expect(find.byType(EditableText), findsNothing);
    expect(find.byType(TextField), findsNothing);
    expect(find.byType(SelectableText), findsNothing);
    expect(
      _semanticsLabel(tester, const ValueKey('value-flow-source')),
      'From Account 0, selected input 0.01000000 ZEC, input pool Ironwood',
    );
    expect(
      _semanticsLabel(tester, const ValueKey('value-flow-recipient-summary-0')),
      'To recipient, 0.00200000 ZEC',
    );
    expect(
      _semanticsLabel(tester, const ValueKey('value-flow-fee')),
      'Network fee, 0.00010000 ZEC',
    );
    expect(
      _semanticsLabel(tester, const ValueKey('value-flow-change')),
      startsWith('Change retained, 0.00790000 ZEC'),
    );

    final orderedKeys = [
      const ValueKey('value-flow-source'),
      const ValueKey('value-flow-recipient-0'),
      const ValueKey('value-flow-fee'),
      const ValueKey('value-flow-change'),
    ];
    final tops = orderedKeys
        .map((key) => tester.getTopLeft(find.byKey(key)).dy)
        .toList();
    expect(tops, orderedEquals([...tops]..sort()));
  });

  testWidgets('puts value amounts at the trailing edge and stacks them at 2x', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final review = TransactionReview.fromNative(requestReviewFixture('c' * 64));
    final rows = [
      (const ValueKey('value-flow-source'), 'Selected input'),
      (const ValueKey('value-flow-fee'), 'Network fee'),
      (const ValueKey('value-flow-change'), 'Change retained'),
    ];
    Finder amountOf(ValueKey<String> key) => find.descendant(
      of: find.byKey(key),
      matching: find.byType(HazeAmountText),
    );

    await _pumpFlow(tester, TransactionValueFlow.transaction(review: review));
    final contentRight = tester
        .getRect(find.byKey(const ValueKey('transaction-value-flow')))
        .right;
    for (final (key, label) in rows) {
      final amount = tester.getRect(amountOf(key));
      final labelRect = tester.getRect(find.text(label));
      expect(amount.right, closeTo(contentRight, 1), reason: label);
      expect(amount.top, closeTo(labelRect.top, 4), reason: label);
      expect(amount.left, greaterThan(labelRect.right), reason: label);
    }
    expect(find.byIcon(Icons.toll_outlined), findsOneWidget);
    expect(find.byIcon(Icons.keyboard_return), findsOneWidget);

    tester.platformDispatcher.textScaleFactorTestValue = 2;
    await _pumpFlow(tester, TransactionValueFlow.transaction(review: review));
    expect(tester.takeException(), isNull);
    for (final (key, label) in rows) {
      final amount = tester.getRect(amountOf(key));
      final labelRect = tester.getRect(find.text(label));
      expect(amount.top, greaterThanOrEqualTo(labelRect.bottom), reason: label);
      final rowLeft = key == const ValueKey('value-flow-source')
          ? labelRect.left
          : tester
                .getRect(
                  find.descendant(
                    of: find.byKey(key),
                    matching: find.byType(Icon),
                  ),
                )
                .left;
      expect(amount.left, closeTo(rowLeft, 1), reason: label);
    }
    expect(
      _semanticsLabel(tester, const ValueKey('value-flow-fee')),
      'Network fee, 0.00010000 ZEC',
    );
    expect(
      _semanticsLabel(tester, const ValueKey('value-flow-source')),
      'From Account 0, selected input 0.01000000 ZEC, input pool Ironwood',
    );
  });

  for (final brightness in [Brightness.light, Brightness.dark]) {
    testWidgets('reflows at 320 logical pixels and 200% in $brightness', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(320, 740);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final review = TransactionReview.fromNative(
        multipleRecipientReview(count: 4),
      );

      await _pumpFlow(
        tester,
        TransactionValueFlow.transaction(review: review),
        brightness: brightness,
      );

      expect(tester.takeException(), isNull);
      final flowRect = tester.getRect(
        find.byKey(const ValueKey('transaction-value-flow')),
      );
      expect(flowRect.left, greaterThanOrEqualTo(0));
      expect(flowRect.right, lessThanOrEqualTo(320));
      for (var index = 0; index < review.recipients.length; index++) {
        final recipient = review.recipients[index];
        _expectSingleLineRole(tester, index);
        _expectSingleLineRecipientNumber(tester, index);
        expect(
          find.text(_zatNumber(recipient['amount_zat'] as int)),
          findsOneWidget,
        );
        if (index > 0) {
          final disclosure = find.byKey(
            ValueKey('value-flow-recipient-disclosure-$index'),
          );
          await tester.ensureVisible(disclosure);
          await tester.tap(disclosure);
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
        }
        expect(_chunked(recipient['address'] as String), findsOneWidget);
      }
      final firstRecipientAmount = tester.widget<Text>(
        find.byKey(const ValueKey('value-flow-recipient-number-0')),
      );
      expect(firstRecipientAmount.style?.fontFamily, 'Geist');
      expect(firstRecipientAmount.style?.fontSize, 16);
      expect(firstRecipientAmount.maxLines, 1);
      expect(firstRecipientAmount.softWrap, isFalse);
      expect(find.text('Network fee'), findsOneWidget);
    });
  }
}

Future<void> _pumpFlow(
  WidgetTester tester,
  Widget flow, {
  Brightness brightness = Brightness.light,
}) => tester.pumpWidget(
  MaterialApp(
    theme: buildAppTheme(brightness),
    home: Scaffold(
      body: SingleChildScrollView(
        child: Padding(padding: const EdgeInsets.all(20), child: flow),
      ),
    ),
  ),
);

String _semanticsLabel(WidgetTester tester, ValueKey<String> key) =>
    tester.getSemantics(find.byKey(key)).label;

String _zatNumber(int amountZat) =>
    formatZat(amountZat).replaceFirst(' ZEC', '');

void _expectSingleLineRole(WidgetTester tester, int index) {
  final finder = find.byKey(ValueKey('value-flow-recipient-role-$index'));
  final text = tester.widget<Text>(finder);
  expect(text.maxLines, 1);
  expect(text.softWrap, isFalse);
  final scaler = MediaQuery.textScalerOf(tester.element(finder));
  final lineHeight = scaler.scale(text.style!.fontSize!) * text.style!.height!;
  expect(tester.getSize(finder).height, lessThanOrEqualTo(lineHeight + 1.01));
}

void _expectSingleLineRecipientNumber(WidgetTester tester, int index) {
  final finder = find.byKey(ValueKey('value-flow-recipient-number-$index'));
  _expectSingleLineText(tester, finder);
}

void _expectSingleLineText(WidgetTester tester, Finder finder) {
  final text = tester.widget<Text>(finder);
  expect(text.maxLines, 1);
  expect(text.softWrap, isFalse);
  final scaler = MediaQuery.textScalerOf(tester.element(finder));
  final lineHeight = scaler.scale(text.style!.fontSize!) * text.style!.height!;
  expect(tester.getSize(finder).height, lessThanOrEqualTo(lineHeight + 1.01));
}

Future<void> _expand(WidgetTester tester, ValueKey<String> key) async {
  final finder = find.byKey(key);
  await tester.ensureVisible(finder);
  await tester.tap(finder);
  await tester.pumpAndSettle();
}

Map<String, dynamic> _readFixture(String path) =>
    jsonDecode(File(path).readAsStringSync()) as Map<String, dynamic>;

TransactionReview _canonicalMultipleRecipientReview() {
  final review = _readFixture(
    '../crates/seal-mobile/test-fixtures/'
    'multiple-recipient-native-vault/review.json',
  );
  review['network'] = kSignerNetwork;
  final manifest = _readFixture(
    '../crates/seal-mobile/test-fixtures/'
    'multiple-recipient-native-vault/manifest.json',
  );
  final bindings = manifest['bindings'] as Map<String, dynamic>;
  return TransactionReview.fromNative({
    'ok': true,
    'profile': 'multiple_recipient_v1',
    'handle': 'e' * 64,
    'review': review,
    'reviewHash': bindings['review_hash'],
    'requestDigest': bindings['request_digest'],
    'effectHash': bindings['effect_hash'],
  });
}

IndependentBatchReview _canonicalIndependentBatchReview() {
  final review = _readFixture(
    '../crates/seal-mobile/test-fixtures/'
    'independent-batch-native-vault/review.json',
  );
  review['network'] = kSignerNetwork;
  for (final item in (review['items'] as List).cast<Map<String, dynamic>>()) {
    (item['review'] as Map<String, dynamic>)['network'] = kSignerNetwork;
  }
  final manifest = _readFixture(
    '../crates/seal-mobile/test-fixtures/'
    'independent-batch-native-vault/manifest.json',
  );
  return IndependentBatchReview.fromNative({
    'ok': true,
    'profile': IndependentBatchReview.profileName,
    'handle': 'f' * 64,
    'batchDigest': manifest['batch_digest'],
    'reviewHash': manifest['review_hash'],
    'review': review,
  });
}

Finder _chunked(String value) => find.byWidgetPredicate(
  (widget) => widget is HazeChunkedValue && widget.value == value,
);

/// Each run of text with the colour it paints in, inheriting from parents.
List<(String, Color?)> _colouredRuns(InlineSpan root, Color? inherited) {
  final runs = <(String, Color?)>[];
  void visit(InlineSpan span, Color? colour) {
    if (span is! TextSpan) return;
    final own = span.style?.color ?? colour;
    if (span.text case final text? when text.isNotEmpty) runs.add((text, own));
    for (final child in span.children ?? const <InlineSpan>[]) {
      visit(child, own);
    }
  }

  visit(root, inherited);
  return runs;
}
