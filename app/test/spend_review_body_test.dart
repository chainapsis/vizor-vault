import 'package:vizor_vault/core/copy/model_copy.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/review/review_format.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/features/signing/review/spend_review_details.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart';
import 'package:vizor_vault/features/signing/review/verified_value_flow.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/design_capture.dart';
import 'support/independent_native_review_fixtures.dart';
import 'support/spend_review_fixtures.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';

import 'package:vizor_vault/core/design/widgets/step_scaffold.dart' show Dock;

Widget frame(
  SpendReview review, {
  GlobalKey? boundary,
  Brightness brightness = Brightness.light,
  AccountDisplayName accountName = AccountDisplayName.defaultAccount0,
}) => MaterialApp(
  theme: buildAppTheme(brightness),
  home: Builder(
    builder: (context) => RepaintBoundary(
      key: boundary,
      child: Scaffold(
        appBar: vaultAppBar(
          context,
          title: Text(
            review.orchardToIronwoodOutput == null
                ? 'Review send'
                : 'Review migration',
          ),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SpendReviewBody(
            review: review,
            retainedZat: syntheticRetainedZat(review),
            accountName: accountName,
            detailsSemanticsIdentifier:
                VaultSemanticIds.reviewTransactionDetails,
          ),
        ),
        bottomNavigationBar: Dock(
          children: [
            SlideToApprove(binding: 'presentation-only', onCompleted: () {}),
          ],
        ),
      ),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final (name, pool, absoluteAmount, sign) in [
    ('positive', SpendPool.orchard, 110000, '+'),
    ('negative', SpendPool.ironwood, 100000, '\u2212'),
    ('zero', SpendPool.orchard, 0, ''),
  ]) {
    testWidgets('pool net label keeps the $name amount and sign', (
      tester,
    ) async {
      final fields = spendReviewFields('mixed-pools');
      if (name == 'zero') {
        // Keep the total outputs and fee unchanged while one active pool nets
        // to zero; an entirely empty pool would correctly have no visible row.
        final outputs = fields['outputs'] as List;
        (outputs[1] as Map)['amount_zat'] = 500000;
        (outputs[2] as Map)['amount_zat'] = 290000;
        final balances = fields['pool_balances'] as List;
        (balances[0] as Map<String, dynamic>).addAll({
          'output_zat': 500000,
          'net_zat': 0,
        });
        (balances[1] as Map<String, dynamic>).addAll({
          'output_zat': 490000,
          'net_zat': 10000,
        });
      }
      final review = SpendReview.fromVerifiedFacts(fields);
      final semantics = tester.ensureSemantics();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: SpendReviewDetails(
                review: review,
                retainedZat: syntheticRetainedZat(review),
                outputs: verifiedSpendOutputs(
                  review,
                  AccountDisplayName.defaultAccount0,
                ),
              ),
            ),
          ),
        ),
      );
      final row = find.byKey(ValueKey('single-send-funding-${pool.name}-net'));
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      final label = find.descendant(of: row, matching: find.text('Net'));
      expect(label, findsOneWidget);
      final amountFinder = find.descendant(
        of: row,
        matching: find.byType(VaultAmountText),
      );
      final amount = tester.widget<VaultAmountText>(amountFinder);
      expect(amount.amount, absoluteAmount);
      expect(amount.sign, sign);
      expect(
        tester.getSemantics(row).label,
        contains('Net\n$sign${formatZat(absoluteAmount)}'),
      );
      expect(review.feeZat, 10000);
      expect(
        review.poolBalances.fold<int>(0, (sum, b) => sum + b.netZat),
        review.feeZat,
      );
      expect(tester.takeException(), isNull);
      semantics.dispose();
    });
  }
  for (final view in [
    (size: const Size(390, 844), scale: 1.0),
    (size: const Size(320, 740), scale: 2.0),
  ]) {
    for (final (hidden, walletName) in [
      (false, null),
      (true, null),
      (true, 'Vault 2'),
    ]) {
      testWidgets(
        'single details separate signing account and network hidden=$hidden wallet=$walletName ${view.size}',
        (t) async {
          t.view.physicalSize = view.size;
          t.platformDispatcher.textScaleFactorTestValue = view.scale;
          addTearDown(t.platformDispatcher.clearTextScaleFactorTestValue);
          t.view.devicePixelRatio = 1;
          addTearDown(t.view.reset);
          final review = spendReviewFixture('ordinary');
          await t.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light),
              home: Scaffold(
                body: SingleChildScrollView(
                  padding: const EdgeInsets.symmetric(horizontal: 36),
                  child: SpendReviewDetails(
                    review: review,
                    retainedZat: syntheticRetainedZat(review),
                    outputs: verifiedSpendOutputs(
                      review,
                      AccountDisplayName.defaultAccount0,
                    ),
                    singleSendAccountLabel: 'My offline account',
                    walletName: walletName,
                    isPassphraseWallet: hidden,
                  ),
                ),
              ),
            ),
          );
          expect(
            find.text(
              walletName ??
                  (hidden ? ModelCopy.account0 : 'My offline account'),
            ),
            findsOneWidget,
          );
          if (hidden) expect(find.text('My offline account'), findsNothing);
          if (walletName != null) {
            expect(find.text(ModelCopy.account0), findsNothing);
          }
          expect(find.text('My offline account · Zcash testnet'), findsNothing);
          expect(find.text(ScreenCopy.networkLabel), findsOneWidget);
          expect(
            find.text(
              review.network == SpendNetwork.mainnet
                  ? ScreenCopy.zcashMainnet
                  : ScreenCopy.zcashTestnet,
            ),
            findsOneWidget,
          );
          expect(
            t.getRect(find.text(ScreenCopy.networkLabel)).top,
            greaterThan(t.getRect(find.text(ScreenCopy.signingWith)).top),
          );
          expect(find.text('Hidden vault'), findsNothing);
          expect(find.text(ScreenCopy.intentTotal), findsOneWidget);
          expect(t.takeException(), isNull);
        },
      );
    }
  }

  test(
    'historical mixed producer fixture retains provenance and is refused',
    () {
      final capture = independentNativeReview('mixed.json');
      NativeSigningRoundReview.fromNative(
        capture.review,
        expectedBinding: capture.binding,
      );
      addTearDown(capture.verifyUnchanged);
      const filename = 'signing_round_one_time_mixed_review.json';
      final file = File('../fixtures/app/$filename');
      final source = file.readAsStringSync();
      final provenance = jsonDecode(
        File(
          '../fixtures/app/signing_round_one_time_mixed_review.provenance.json',
        ).readAsStringSync(),
      ) as Map<String, dynamic>;
      final publication = jsonDecode(
        File('../fixtures/app/wire-compaction-provenance.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      final projection = (publication['files'] as List).cast<Map>().singleWhere(
        (entry) => entry['path'] == 'app/test/fixtures/$filename',
      );
      final checksum = Process.runSync('python3', [
        '-c',
        'import hashlib,pathlib,sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())',
        file.path,
      ]);
      expect(checksum.exitCode, 0);
      const expected =
          '26eb8d3f120e934e53c986c4f95b82eb315092b51ec2e4538cf223aff6faf542';
      expect((checksum.stdout as String).trim(), expected);
      expect(provenance['sha256'], expected);
      expect(provenance['source'], 'wire-compaction-provenance.json');
      expect(provenance['publicFixturesOnly'], isTrue);
      expect(publication['publicFixturesOnly'], isTrue);
      expect(publication['factsEdited'], isFalse);
      expect(projection['sha256'], expected);
      expect(projection['bytes'], file.lengthSync());
      final historical = jsonDecode(source) as Map<String, dynamic>;
      expect(historical['schema_version'], 2);
      expect(
        () => NativeSigningRoundReview.fromNative(
          historical,
          expectedBinding: historical['review_binding'] as String,
        ),
        throwsFormatException,
      );
      expect(file.readAsStringSync(), source);
    },
  );

  testWidgets(
    'actual mixed producer fixture renders every source with exact amounts',
    (tester) async {
      final capture = independentNativeReview('mixed.json');
      addTearDown(capture.verifyUnchanged);
      final review = NativeSigningRoundReview.fromNative(
        capture.review,
        expectedBinding: capture.binding,
      );
      expect(review.operationId, capture.ownerId);
      expect(review.reviewBinding, capture.binding);
      expect(review.requestDigest, capture.review['request_digest']);
      expect(review.network, SpendNetwork.testnet);
      expect(review.members.single.ordinal, 0);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: SigningRoundReviewBody(
                review: review,
                detailsSemanticsIdentifier:
                    VaultSemanticIds.reviewTransactionDetails,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('review-inputs')), findsOneWidget);
      final flow = tester.widget<SpendReviewSummary>(
        find.byType(SpendReviewSummary),
      );
      expect(
        flow.review.inputs.fold<int>(0, (sum, input) => sum + input.valueZat),
        330000,
      );
      expect(flow.review.externalDebitZat, 265000);
      expect(flow.review.feeZat, 15000);
      expect(flow.outputs.map((output) => output.amountZat), [250000, 65000]);
      await _openSupport(tester);
      final labels = [
        'One-time address',
        'One-time address',
        'Shielded address',
      ];
      final amounts = [120000, 100000, 110000];
      for (var index = 0; index < labels.length; index++) {
        final row = find.ancestor(
          of: find.text('Input ${index + 1}'),
          matching: find.byKey(ValueKey('review-input-${index + 1}')),
        );
        expect(row, findsOneWidget);
        expect(
          find.descendant(of: row, matching: find.text(labels[index])),
          findsOneWidget,
        );
        expect(
          tester
              .widget<VaultAmountText>(
                find.descendant(
                  of: row,
                  matching: find.byType(VaultAmountText),
                ),
              )
              .amount,
          amounts[index],
        );
      }
      expect(tester.takeException(), isNull);
    },
  );

  for (final viewport in [captureViewports.first, captureViewports.last]) {
    for (final sources in [
      ['one_time', 'one_time'],
      ['refund', 'refund'],
      ['one_time', 'refund'],
      ['standard', 'one_time'],
    ]) {
      testWidgets(
        'address source ${sources.join('/')} stays exact at ${viewport.name}',
        (tester) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          final fields = spendReviewFields('multiple-inputs');
          final inputs = fields['inputs'] as List;
          inputs[0]['address_source'] = sources[0];
          inputs[1]['address_source'] = sources[1];
          final review = SpendReview.fromVerifiedFacts(fields);
          await tester.pumpWidget(
            frame(review, brightness: viewport.brightness),
          );
          await tester.pumpAndSettle();
          final label = sources.every((s) => s != 'standard')
              ? 'One-time address'
              : 'Mixed addresses';
          expect(find.text(label), findsWidgets);
          final flow = tester.widget<SpendReviewSummary>(
            find.byType(SpendReviewSummary),
          );
          expect(flow.review.inputs.map((input) => input.valueZat), [
            300000,
            700000,
          ]);
          expect(
            flow.review.inputs.fold<int>(
              0,
              (sum, input) => sum + input.valueZat,
            ),
            1000000,
          );
          expect(flow.review.externalDebitZat, review.externalDebitZat);
          await _openSupport(tester);
          final names = {
            'standard': 'Shielded address',
            'one_time': 'One-time address',
            'refund': 'One-time address',
          };
          for (var index = 0; index < 2; index++) {
            final row = find.ancestor(
              of: find.text('Input ${index + 1}'),
              matching: find.byKey(ValueKey('review-input-${index + 1}')),
            );
            expect(row, findsOneWidget);
            expect(
              find.descendant(
                of: row,
                matching: find.text(names[sources[index]]!),
              ),
              findsOneWidget,
            );
            expect(
              tester
                  .widget<VaultAmountText>(
                    find.descendant(
                      of: row,
                      matching: find.byType(VaultAmountText),
                    ),
                  )
                  .amount,
              index == 0 ? 300000 : 700000,
            );
          }
          expect(find.textContaining('Input 3 ·'), findsNothing);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
  testWidgets(
    'address source standard and dummy keep the ordinary surface unchanged',
    (tester) async {
      await tester.pumpWidget(frame(spendReviewFixture('ordinary')));
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<SpendReviewSummary>(find.byType(SpendReviewSummary))
            .review
            .inputs
            .first
            .addressSource,
        SpendInputAddressSource.standard,
      );
      expect(find.text('Standard address'), findsNothing);
      await _openSupport(tester);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('review-inputs')),
          matching: find.text('Shielded address'),
        ),
        findsOneWidget,
      );
      expect(find.text('Input 1'), findsOneWidget);
    },
  );
  testWidgets(
    'address source mixed round keeps each real input distinguishable',
    (tester) async {
      final source = jsonDecode(
        jsonEncode(
          repeatIndependentRoundMembers(
            RecordingSharedSpendService().defaultRoundReview(
              List.filled(64, 'a').join(),
            ),
            count: 2,
          ),
        ),
      ) as Map<String, dynamic>;
      final members = (source['content'] as Map)['members'] as List;
      (members[1]['review']['inputs'] as List).singleWhere(
        (input) => input['authorization'] == 'required',
      )['address_source'] = 'one_time';
      final review = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: SigningRoundReviewBody(
                review: review,
                detailsSemanticsIdentifier:
                    VaultSemanticIds.reviewTransactionDetails,
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('review-inputs')), findsNWidgets(2));
      await _openSupport(tester);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('review-inputs')),
          matching: find.text('Shielded address'),
        ),
        findsOneWidget,
      );
      final oneTimeInput = find.descendant(
        of: find.byKey(const ValueKey('review-inputs')).at(1),
        matching: find.byKey(const ValueKey('review-input-1')),
      );
      final badge = find.descendant(
        of: oneTimeInput,
        matching: find.byType(ReviewInputAddressBadge),
      );
      expect(badge, findsOneWidget);
      expect(
        tester.widget<ReviewInputAddressBadge>(badge).kind,
        ReviewInputAddressKind.oneTime,
      );
      expect(
        find.descendant(of: badge, matching: find.text('One-time address')),
        findsOneWidget,
      );
      expect(find.textContaining('Input 2 ·'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'technical facts stay collapsed while exact values and warning stay visible',
    (tester) async {
      final review = spendReviewFixture('ordinary');
      await tester.pumpWidget(frame(review));
      await _openSupport(tester);
      expect(find.text('Request digest'), findsNothing);
      expect(find.byType(ReviewMemoBytes), findsNothing);
      expect(
        find.text(
          'This offline signer cannot check the current chain height or whether inputs remain unspent.',
        ),
        findsOneWidget,
      );
      expect(find.text('${review.expiryHeight}'), findsOneWidget);
      expect(
        find.descendant(
          of: find.byKey(const ValueKey('review-inputs')),
          matching: find.text('Shielded address'),
        ),
        findsOneWidget,
      );
      expect(find.text('Standard address'), findsNothing);
      expect(find.text('Refund address'), findsNothing);
      final toggle = find.byKey(const ValueKey('review-technical-details'));
      await tester.ensureVisible(toggle);
      await tester.tap(toggle);
      await tester.pumpAndSettle();
      expect(find.text('Request digest'), findsOneWidget);
      expect(find.byType(ReviewMemoBytes), findsWidgets);
      final viewport = tester.getRect(
        find.ancestor(of: toggle, matching: find.byType(Scrollable)).first,
      );
      final opened = tester.getRect(toggle);
      expect(
        opened.bottom <= viewport.bottom + .5 ||
            (opened.top - viewport.top).abs() <= 1,
        isTrue,
        reason: 'The opened facts are on screen without a manual scroll.',
      );
    },
  );

  for (final scenario in [
    'ordinary',
    'self',
    'migration-full-precision',
    'max-no-change',
    'multiple-change',
    'many-recipients',
    'binary-memo',
    'empty-memo',
    'mixed-pools',
    'dependent',
  ]) {
    testWidgets('verified $scenario keeps exact facts and support reachable', (
      tester,
    ) async {
      final review = spendReviewFixture(scenario);
      await tester.pumpWidget(frame(review));
      await tester.pumpAndSettle();
      expect(find.byType(SpendReviewSummary), findsOneWidget);
      expect(find.byType(EditableText), findsNothing);
      if (scenario == 'empty-memo') {
        expect(find.text('Empty memo'), findsOneWidget);
      }
      expect(find.text(ScreenCopy.intentTotal), findsOneWidget);
      expect(
        find.descendant(
          of: find.byType(SpendReviewSummary),
          matching: find.text('Network fee'),
        ),
        findsOneWidget,
      );
      for (final payment in review.payments) {
        expect(
          find.byWidgetPredicate(
            (w) => w is VaultChunkedValue && w.value == payment.address,
          ),
          findsWidgets,
        );
      }
      expect(find.text('Request digest'), findsNothing);
      await _openSupport(tester, technical: true);
      expect(find.text('Request digest'), findsOneWidget);
      expect(find.text('Effect hash'), findsOneWidget);
      expect(find.text('Shielded signature hash'), findsOneWidget);
      for (final output in review.internalOutputs) {
        expect(
          find.byWidgetPredicate(
            (w) => w is VaultChunkedValue && w.value == output.address,
          ),
          findsWidgets,
        );
      }
      for (final output in review.outputs) {
        if (output.memo case final memo?) {
          expect(
            find.byWidgetPredicate(
              (w) => w is ReviewMemoBytes && w.rawHex == memo.hex,
            ),
            findsWidgets,
          );
        }
      }
      if (review.scope is DependentSpendScope) {
        expect(find.text('Scheduled at block'), findsOneWidget);
        expect(find.text('Target block'), findsOneWidget);
        final scope = review.scope as DependentSpendScope;
        for (final parent in scope.parentEffectHashes) {
          final hex = parent
              .map((b) => b.toRadixString(16).padLeft(2, '0'))
              .join();
          expect(
            find.byWidgetPredicate(
              (w) => w is VaultChunkedValue && w.value == hex,
            ),
            findsOneWidget,
          );
        }
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('distinct recipients keep their exact amount address and memo', (
    tester,
  ) async {
    final fields = spendReviewFields('many-recipients');
    final outputs = (fields['outputs'] as List).cast<Map<String, dynamic>>();
    final alternate = spendReviewFields('fidelity-distinct-mixed-recipients');
    final alternateOutput = (alternate['outputs'] as List)[1] as Map;
    final recipients = [
      for (final (index, output) in outputs.take(8).indexed)
        Map<String, dynamic>.of(output)
          ..['amount_zat'] = 10000 + index * 1000
          ..['address'] = index.isEven
              ? output['address']
              : alternateOutput['address']
          ..['receiver'] = index.isEven
              ? output['receiver']
              : alternateOutput['receiver']
          ..['memo'] = [
            ...utf8.encode('Public invoice ${index + 1}'),
            ...List<int>.filled(512 - 'Public invoice ${index + 1}'.length, 0),
          ]
          ..['memo_kind'] = 'text',
    ];
    outputs.setRange(0, recipients.length, recipients);
    final amount = outputs
        .where((o) => o['role'] == 'external_payment')
        .fold<int>(0, (sum, o) => sum + (o['amount_zat'] as int));
    final owned =
        outputs.singleWhere((o) => o['role'] == 'owned_internal')['amount_zat']
            as int;
    final fee = fields['fee_zat'] as int;
    (fields['inputs'] as List).first['value_zat'] = amount + owned + fee;
    fields['external_payment_zat'] = amount;
    fields['external_debit_zat'] = amount + fee;
    final balance = (fields['pool_balances'] as List).singleWhere(
      (p) => p['pool'] == 'ironwood',
    ) as Map;
    balance['input_zat'] = amount + owned + fee;
    balance['output_zat'] = amount + owned;
    final review = SpendReview.fromVerifiedFacts(fields);
    await tester.pumpWidget(frame(review));
    await tester.pumpAndSettle();
    for (final (index, recipient) in recipients.indexed) {
      final card = find.byKey(ValueKey('verified-value-output-$index'));
      final summary = tester.widget<Semantics>(
        find.byKey(ValueKey('verified-value-output-summary-$index')),
      );
      expect(
        summary.properties.label,
        contains(formatZat(recipient['amount_zat'] as int)),
      );
      expect(
        find.descendant(
          of: card,
          matching: find.byWidgetPredicate(
            (w) => w is VaultChunkedValue && w.value == recipient['address'],
          ),
        ),
        findsOneWidget,
      );
      expect(
        find.descendant(
          of: card,
          matching: find.text(review.payments[index].memo!.displayText),
        ),
        findsOneWidget,
      );
      expect(review.payments[index].memo!.bytes, recipient['memo']);
    }
    await _openSupport(tester, technical: true);
    for (final (index, _) in recipients.indexed) {
      final bytes = tester.widget<ReviewMemoBytes>(
        find.byKey(ValueKey('verified-value-output-memo-bytes-$index')),
      );
      expect(bytes.rawHex, review.payments[index].memo!.hex);
    }
    expect(tester.takeException(), isNull);
  });

  testWidgets('no-change payment keeps exact fee and debit without an address', (
    tester,
  ) async {
    // Current verified facts omit zero-valued outputs. Preserve the no-change
    // presentation on that supported shape rather than inventing a zero output.
    final review = spendReviewFixture('max-no-change');
    await tester.pumpWidget(frame(review));
    await tester.pumpAndSettle();
    expect(review.internalOutputs, isEmpty);
    expect(
      find.byKey(const ValueKey('verified-value-no-change')),
      findsNothing,
    );
    expect(review.externalDebitZat, review.externalPaymentZat + review.feeZat);
    await _openSupport(tester);
    expect(
      find.byWidgetPredicate(
        (w) => w is VaultAmountText && w.amount == review.feeZat,
      ),
      findsWidgets,
    );
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is VaultChunkedValue && w.value == review.payments.single.address,
      ),
      findsOneWidget,
    );
    expect(find.text(ScreenCopy.backToYou), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final scenario in [
    'ordinary',
    'self',
    'max-no-change',
    'multiple-inputs',
    'multiple-change',
    'mixed-pools',
    'pool-movement',
    'dependent',
    'tiny-amount',
    'full-precision',
    'large-amount',
    'transparent-output',
  ]) {
    for (final viewport in captureViewports) {
      testWidgets('reflows $scenario at ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final review = spendReviewFixture(scenario);
        await tester.pumpWidget(frame(review, brightness: viewport.brightness));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.text(ScreenCopy.intentTotal), findsOneWidget);
        for (final (index, output) in review.payments.indexed) {
          expect(
            find.descendant(
              of: find.byKey(ValueKey('verified-value-output-$index')),
              matching: find.byWidgetPredicate(
                (widget) =>
                    widget is VaultChunkedValue &&
                    widget.value == output.address,
              ),
            ),
            findsOneWidget,
          );
        }
      });
    }
  }

  for (final viewport in captureViewports) {
    testWidgets('captures ordinary verified flow at ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        frame(
          spendReviewFixture('ordinary'),
          boundary: boundary,
          brightness: viewport.brightness,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text(ScreenCopy.intentTotal), findsOneWidget);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'core-spend-verified-flow',
        viewport: viewport,
        primaryControls: ['Slide to sign', 'Cancel request'],
        evidence: const {
          'presentationOnly': true,
          'recipientAddressesOpen': true,
          'bodyTotalDebit': true,
        },
      );
    });
  }
  for (final scenario in ['self', 'migration-full-precision']) {
    for (final viewport in captureViewports) {
      testWidgets('captures existing $scenario route at ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: true);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          frame(
            spendReviewFixture(scenario),
            boundary: boundary,
            brightness: viewport.brightness,
          ),
        );
        await tester.pumpAndSettle();
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'core-spend-$scenario',
          viewport: viewport,
          primaryControls: ['Slide to sign', 'Cancel request'],
          evidence: const {
            'presentationOnly': true,
            'existingSingleTransactionPath': true,
          },
        );
      });
    }
  }
}

Future<void> _openSupport(WidgetTester tester, {bool technical = false}) async {
  // This unit renders the live details body directly; the intent screen owns navigation.
  expect(find.byType(SpendReviewDetails), findsWidgets);
  if (technical) {
    final toggle = find.byKey(const ValueKey('review-technical-details'));
    await tester.ensureVisible(toggle);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
  }
}
