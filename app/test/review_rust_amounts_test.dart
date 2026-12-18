import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_currency.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart'
    show VaultAmountText;
import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/features/signing/review/payment_collection_review.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart'
    show ReviewSheetSummaryRow;
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/features/signing/review/spend_review_details.dart'
    show SpendRetainedSummary;
import 'package:vizor_vault/features/signing/review/tex_payment_route.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/independent_adapter_fixtures.dart';
import 'support/independent_native_review_fixtures.dart';
import 'support/spend_review_fixtures.dart';
import 'support/synthetic_round_amounts.dart';

// Every amount below is read from the unmodified Rust review JSON. The screens
// must present Rust's value; Flutter adds no amount of its own.

Map<String, dynamic> _displayCapture(String path) =>
    (jsonDecode(File('../fixtures/review-display/$path').readAsStringSync())
            as Map<String, dynamic>)['review']
        as Map<String, dynamic>;

NativeSigningRoundReview _decode(Map<String, dynamic> source) =>
    NativeSigningRoundReview.fromNative(
      source,
      expectedBinding: source['review_binding'] as String,
    );

int _presentation(Map<String, dynamic> source, String key) =>
    source['content']['presentation'][key] as int;

int _member(Map<String, dynamic> source, int index, String key) =>
    source['content']['members'][index]['amounts'][key] as int;

Future<void> _pump(WidgetTester tester, Widget child) async {
  tester.view
    ..physicalSize = const Size(390, 4000)
    ..devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      home: VaultIdentityScope(
        name: 'Vault 1',
        shortId: null,
        child: Scaffold(body: SingleChildScrollView(child: child)),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

SigningIntentReview _intent(NativeSigningRoundReview round) =>
    SigningIntentReview(
      roundReview: round,
      amountZat: round.presentation.headlineZat,
      action: ScreenCopy.youSend,
      accountName: AccountDisplayName.defaultAccount0,
      detailsContent: const SizedBox.shrink(),
    );

Finder _amountIn(Finder row, int value) => find.descendant(
  of: row,
  matching: find.byWidgetPredicate(
    (widget) => widget is VaultAmountText && widget.amount == value,
  ),
);

Finder _sheetRow(String label) => find.byWidgetPredicate(
  (widget) => widget is ReviewSheetSummaryRow && widget.label == label,
);

DetailRow _detailRow(WidgetTester tester, String label) => tester.widget(
  find.byWidgetPredicate(
    (widget) => widget is DetailRow && widget.label == label,
  ),
);

Map<String, Map<String, dynamic>> _rustCaptures() => {
  for (final path in independentNativeReviewPaths)
    'independent/$path': independentNativeReview(path).review,
  for (final file in Directory(
    '../fixtures/review-display',
  ).listSync(recursive: true).whereType<File>())
    if ((jsonDecode(file.readAsStringSync()) as Map)['review']
        case final Map review)
      file.path: Map<String, dynamic>.from(review),
  for (final name in [
    'batch_send',
    'batch_shielding',
    'external_ironwood',
    'linked_tex',
    'mixed',
    'mixed_recipients',
    'move_in',
    'move_in_external',
    'move_out',
    'move_out_send',
    'send',
    'send_and_shield',
    'shielding',
  ])
    'coin/$name': coinRoundCapture(name),
  'batch-review.json': independentReviewCapture('batch-review.json'),
};

void main() {
  // Tests that build or edit round JSON fill amounts with these mirrors. Each
  // must reproduce Rust's own values on every unmodified Rust capture.
  for (final MapEntry(key: name, value: source) in _rustCaptures().entries) {
    test('test amount mirrors reproduce Rust: $name', () {
      final copy = jsonDecode(jsonEncode(source)) as Map<String, dynamic>;
      expect(withSyntheticRoundAmounts(copy), source);
      for (final member in _decode(source).members) {
        final mirrored = syntheticMemberAmounts(member.review.review)!;
        expect(
          [
            mirrored.destinationZat,
            mirrored.changeZat,
            mirrored.retainedZat,
            mirrored.unlistedChangeZat,
          ],
          [
            member.amounts.destinationZat,
            member.amounts.changeZat,
            member.amounts.retainedZat,
            member.amounts.unlistedChangeZat,
          ],
        );
      }
    });
  }

  testWidgets('a single send presents Rust member change as back to you', (
    tester,
  ) async {
    final source = independentNativeReview('mixed.json').review;
    final change = _member(source, 0, 'change_zat');
    expect(change, greaterThan(0));
    await _pump(tester, _intent(_decode(source)));
    final row = tester.widget<IntentSummaryRow>(
      find.byWidgetPredicate(
        (widget) =>
            widget is IntentSummaryRow && widget.label == ScreenCopy.backToYou,
      ),
    );
    expect(row.amountZat, change);
  });

  for (final (name, source) in [('move in', coinRoundCapture('move_in'))]) {
    testWidgets('an owned-destination $name presents Rust unlisted change', (
      tester,
    ) async {
      final round = _decode(source);
      final change = _presentation(source, 'unlisted_change_zat');
      expect(change, greaterThan(0));
      await _pump(
        tester,
        SigningIntentReview(
          roundReview: round,
          amountZat: round.presentation.headlineZat,
          action: ScreenCopy.youMove,
          accountName: AccountDisplayName.defaultAccount0,
          detailsContent: const SizedBox.shrink(),
          onOpenDetails: (_) {},
        ),
      );
      expect(
        _detailRow(tester, ScreenCopy.change).value,
        round.network.amount(change),
      );
    });
  }

  testWidgets('round details present Rust external outgoing value', (
    tester,
  ) async {
    final source = _displayCapture('linked-transparent-parent.json');
    final outgoing = _presentation(source, 'external_outgoing_zat');
    expect(outgoing, greaterThan(0));
    await _pump(tester, SigningRoundReviewBody(review: _decode(source)));
    expect(
      _amountIn(_sheetRow(ScreenCopy.toRecipients), outgoing),
      findsOneWidget,
    );
  });

  testWidgets('a Sapling move presents Rust retained value', (tester) async {
    final source = independentNativeReview('sapling-self.json').review;
    final retained = _member(source, 0, 'retained_zat');
    expect(retained, greaterThan(0));
    await _pump(tester, SigningRoundReviewBody(review: _decode(source)));
    final summary = tester.widget<SpendRetainedSummary>(
      find.byType(SpendRetainedSummary),
    );
    expect(summary.retainedZat, retained);
    expect(_amountIn(_sheetRow(ScreenCopy.backToYou), retained), findsWidgets);
  });

  for (final (name, source) in [
    ('batch', independentReviewCapture('batch-review.json')),
    ('batch with a move member', coinRoundCapture('move_out_send')),
  ]) {
    testWidgets('a $name presents Rust member destinations per row', (
      tester,
    ) async {
      final round = _decode(source);
      expect(
        CollectionReviewKind.fromRound(round),
        CollectionReviewKind.transactions,
      );
      await _pump(
        tester,
        ReviewCurrency(
          network: round.network,
          child: PaymentCollectionReview(
            round: round,
            kind: CollectionReviewKind.transactions,
            openPage: (_) {},
            openDetails: () {},
          ),
        ),
      );
      final rows = tester
          .widgetList<NavRow>(find.byType(NavRow))
          .toList(growable: false);
      expect(rows, hasLength(round.members.length));
      for (final (index, row) in rows.indexed) {
        final destination = _member(source, index, 'destination_zat');
        expect(destination, greaterThan(0));
        expect(row.trailing, round.network.amount(destination));
      }
    });
  }

  testWidgets('a TEX route presents Rust vault funds', (tester) async {
    final source = coinRoundCapture('linked_tex');
    final round = _decode(source);
    final funds = _presentation(source, 'vault_funds_zat');
    await _pump(tester, TexPaymentRoute.forRound(round)!);
    expect(find.text(round.network.amount(funds)), findsOneWidget);
    for (final edit in [
      (Map<String, dynamic> shown) => shown.remove('vault_funds_zat'),
      (Map<String, dynamic> shown) => shown['action'] = 'send',
    ]) {
      final changed = jsonDecode(jsonEncode(source)) as Map<String, dynamic>;
      edit(changed['content']['presentation'] as Map<String, dynamic>);
      expect(() => _decode(changed), throwsFormatException);
    }
  });

  testWidgets('a payment collection presents Rust member change', (
    tester,
  ) async {
    final source = coinRoundCapture('send');
    final round = _decode(source);
    expect(
      CollectionReviewKind.fromRound(round),
      CollectionReviewKind.payments,
    );
    await _pump(
      tester,
      PaymentCollectionReview(
        round: round,
        kind: CollectionReviewKind.payments,
        openPage: (_) {},
        openDetails: () {},
      ),
    );
    expect(
      _detailRow(tester, ScreenCopy.change).value,
      round.network.amount(_member(source, 0, 'change_zat')),
    );
  });

  // Decoding checks shape only, so a value the outputs cannot produce shows
  // that each screen reads the field. Native refuses such a review earlier.
  const sentinel = 1234567;
  PaymentCollectionReview collection(
    NativeSigningRoundReview round,
    CollectionReviewKind kind,
  ) => PaymentCollectionReview(
    round: round,
    kind: kind,
    openPage: (_) {},
    openDetails: () {},
  );
  Map<String, dynamic> member(Map<String, dynamic> content) =>
      content['members'][0]['amounts'] as Map<String, dynamic>;
  Map<String, dynamic> shown(Map<String, dynamic> content) =>
      content['presentation'] as Map<String, dynamic>;
  for (final (name, key, owner, source, build) in [
    (
      'member destination',
      'destination_zat',
      member,
      independentReviewCapture('batch-review.json'),
      (NativeSigningRoundReview round) =>
          collection(round, CollectionReviewKind.transactions),
    ),
    (
      'collection change',
      'change_zat',
      member,
      coinRoundCapture('send'),
      (NativeSigningRoundReview round) =>
          collection(round, CollectionReviewKind.payments),
    ),
    (
      'single-send change',
      'change_zat',
      member,
      independentNativeReview('mixed.json').review,
      (NativeSigningRoundReview round) => _intent(round),
    ),
    (
      'retained value',
      'retained_zat',
      member,
      independentNativeReview('sapling-self.json').review,
      (NativeSigningRoundReview round) => SigningRoundReviewBody(review: round),
    ),
    (
      'external outgoing value',
      'external_outgoing_zat',
      shown,
      _displayCapture('linked-transparent-parent.json'),
      (NativeSigningRoundReview round) => SigningRoundReviewBody(review: round),
    ),
    (
      'round unlisted change',
      'unlisted_change_zat',
      shown,
      coinRoundCapture('move_in'),
      (NativeSigningRoundReview round) => SigningIntentReview(
        roundReview: round,
        amountZat: round.presentation.headlineZat,
        action: ScreenCopy.youMove,
        accountName: AccountDisplayName.defaultAccount0,
        detailsContent: const SizedBox.shrink(),
        onOpenDetails: (_) {},
      ),
    ),
    (
      'member unlisted change',
      'unlisted_change_zat',
      member,
      coinRoundCapture('move_in'),
      (NativeSigningRoundReview round) => SigningIntentReview(
        review: round.members.single.review.review,
        memberAmounts: round.members.single.amounts,
        amountZat: round.presentation.headlineZat,
        action: ScreenCopy.youMove,
        accountName: AccountDisplayName.defaultAccount0,
        detailsContent: const SizedBox.shrink(),
        onOpenDetails: (_) {},
      ),
    ),
    (
      'TEX vault funds',
      'vault_funds_zat',
      shown,
      coinRoundCapture('linked_tex'),
      (NativeSigningRoundReview round) => TexPaymentRoute.forRound(round)!,
    ),
  ]) {
    testWidgets('a screen reads $name', (tester) async {
      final changed = jsonDecode(jsonEncode(source)) as Map<String, dynamic>;
      owner(changed['content'] as Map<String, dynamic>)[key] = sentinel;
      final round = _decode(changed);
      await _pump(tester, build(round));
      expect(
        find.byWidgetPredicate(
          (widget) =>
              (widget is VaultAmountText && widget.amount == sentinel) ||
              (widget is Text && widget.data == round.network.amount(sentinel)),
        ),
        findsWidgets,
      );
    });
  }
}
