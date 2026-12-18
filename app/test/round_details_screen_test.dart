import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_currency.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart'
    show BackChevron;
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/review_format.dart';
import 'package:vizor_vault/features/signing/review/review_details_components.dart';
import 'package:vizor_vault/features/signing/review/round_details_screen.dart';

import 'support/shared_spend_fixture_service.dart';
import 'support/independent_adapter_fixtures.dart';
import 'support/signing_round_display_fixtures.dart';

typedef _SyntheticOrdinaryPair =
    ({Map<String, dynamic> source, String binding});

// Display-only repetition; this does not establish native batch admission.
_SyntheticOrdinaryPair _syntheticOrdinaryPair() {
  final capture = independentReviewCapture('ordinary-send-review.json');
  final original = jsonEncode(capture);
  final binding = capture['review_binding'] as String;
  final parent = NativeSigningRoundReview.fromNative(
    capture,
    expectedBinding: binding,
  );
  expect(parent.operationId, capture['operation_id']);
  expect(parent.requestDigest, capture['request_digest']);
  expect(parent.reviewBinding, binding);
  expect(parent.network.name, 'mainnet');
  expect(parent.memberCount, 1);
  expect(parent.members.single.ordinal, 0);
  final displayCopy = jsonDecode(original) as Map<String, dynamic>;
  final synthetic = repeatIndependentRoundMembers(displayCopy, count: 2);
  expect(synthetic['member_count'], 2);
  expect(
    (synthetic['content']['members'] as List).map(
      (member) => member['ordinal'],
    ),
    [0, 1],
  );
  expect(jsonEncode(capture) == original, isTrue);
  addTearDown(() {
    expect(jsonEncode(capture) == original, isTrue);
    expect(
      jsonEncode(independentReviewCapture('ordinary-send-review.json')) ==
          original,
      isTrue,
    );
  });
  return (source: synthetic, binding: binding);
}

void main() {
  test('historical round-details fixture keeps provenance and is refused', () {
    final capture = independentReviewCapture('ordinary-send-review.json');
    final original = jsonEncode(capture);
    NativeSigningRoundReview.fromNative(
      capture,
      expectedBinding: capture['review_binding'] as String,
    );
    addTearDown(() => expect(jsonEncode(capture) == original, isTrue));
    const filename = 'signing_round_schema2_review.json';
    final file = File('../fixtures/app/$filename');
    final source = file.readAsStringSync();
    final provenance =
        jsonDecode(
              File(
                '../fixtures/app/signing_round_schema2_review.provenance.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final publication =
        jsonDecode(
              File(
                '../fixtures/app/wire-compaction-provenance.json',
              ).readAsStringSync(),
            )
            as Map<String, dynamic>;
    final projection = (publication['files'] as List).cast<Map>().singleWhere(
      (entry) => entry['path'] == 'app/test/fixtures/$filename',
    );
    final checksum = Process.runSync('python3', [
      '-c',
      'import hashlib,pathlib,sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())',
      file.path,
    ]);
    const expected =
        '21d2bf8efdc2ecb23bc43312eca1ed764189abda5e3be08409570d490695c55b';
    expect(checksum.exitCode, 0);
    expect((checksum.stdout as String).trim(), expected);
    expect(provenance['sha256'], expected);
    expect(provenance['source'], 'wire-compaction-provenance.json');
    expect(provenance['publicFixturesOnly'], isTrue);
    expect(publication['publicFixturesOnly'], isTrue);
    expect(publication['factsEdited'], isFalse);
    expect(projection['sha256'], expected);
    expect(projection['bytes'], file.lengthSync());
    final old = jsonDecode(source) as Map<String, dynamic>;
    expect(old['schema_version'], 2);
    expect(
      () => NativeSigningRoundReview.fromNative(
        old,
        expectedBinding: old['review_binding'] as String,
      ),
      throwsFormatException,
    );
    expect(file.readAsStringSync(), source);
  });

  for (final voting in [false, true]) {
    testWidgets(
      '${voting ? 'Voting' : 'Batch'} details keep warnings, scroll and Back in one pane',
      (tester) async {
        tester.view
          ..devicePixelRatio = 1
          ..physicalSize = const Size(864, 800);
        addTearDown(tester.view.reset);
        final service = RecordingSharedSpendService(canonicalRound: true);
        addTearDown(service.dispose);
        final source =
            voting
                ? service.votingRoundReview('ab' * 32, memberCount: 2)
                : _syntheticOrdinaryPair().source;
        final round = NativeSigningRoundReview.fromNative(
          source,
          expectedBinding: source['review_binding'] as String,
        );
        var returned = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: RoundDetailsScreen(
              round: round,
              walletName: 'Vault 1',
              fromBatchSummary: !voting,
              onBack: () => returned++,
            ),
          ),
        );
        await tester.pumpAndSettle();
        final back = find.byType(BackChevron);
        final dock = find.text(voting ? 'Back to review' : 'Back to summary');
        final note = find.textContaining(
          voting ? ScreenCopy.snapshotFromWallet : ScreenCopy.crossPoolAmounts,
        );
        final address = find.byType(AddressBlock).last;
        final scroll = find.byType(Scrollable);
        final state = tester.state<ScrollableState>(scroll);
        for (final (hinge, pane) in [
          (
            const Rect.fromLTWH(420, 0, 24, 800),
            const Rect.fromLTWH(0, 0, 420, 800),
          ),
          (
            const Rect.fromLTWH(360, 0, 24, 800),
            const Rect.fromLTWH(384, 0, 480, 800),
          ),
          (
            const Rect.fromLTWH(0, 388, 864, 24),
            const Rect.fromLTWH(0, 0, 864, 388),
          ),
        ]) {
          tester.view.displayFeatures = [
            ui.DisplayFeature(
              bounds: hinge,
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ];
          await tester.pumpAndSettle();
          expect(tester.state<ScrollableState>(scroll), same(state));
          for (final target in [scroll, back, dock]) {
            final rect = tester.getRect(target);
            expect(rect.intersect(pane), rect);
          }
          for (final target in [note, address]) {
            await tester.ensureVisible(target);
            await tester.pumpAndSettle();
            final rect = tester.getRect(target);
            expect(rect.intersect(tester.getRect(scroll)), rect);
          }
          expect(back.hitTestable(), findsOneWidget);
          expect(dock.hitTestable(), findsOneWidget);
          expect(returned, 0);
          expect(tester.takeException(), isNull);
        }
        expect(state.position.pixels, greaterThan(0));
        await tester.tap(voting ? back : dock);
        expect(returned, 1);
      },
    );
  }

  for (final fromBatch in [false, true]) {
    testWidgets(
      'round facts preserve values and return to ${fromBatch ? 'summary' : 'review'}',
      (tester) async {
        final synthetic = _syntheticOrdinaryPair();
        final source = synthetic.source;
        final round = NativeSigningRoundReview.fromNative(
          source,
          expectedBinding: synthetic.binding,
        );
        var returned = 0;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: RoundDetailsScreen(
              round: round,
              walletName: 'Vault 1',
              isPassphraseWallet: true,
              fromBatchSummary: fromBatch,

              onBack: () => returned++,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Hidden vault'), findsNothing);
        expect(find.text('Vault 1'), findsOneWidget);
        expect(find.text('3,428,194'), findsNWidgets(2));
        expect(
          find.textContaining(ScreenCopy.crossPoolAmounts),
          findsOneWidget,
        );
        expect(
          tester
              .widget<DetailRow>(
                find.widgetWithText(DetailRow, 'Total leaving'),
              )
              .value,
          formatZat(round.totalLeavingZat, denomination: 'ZEC'),
        );
        final addresses = tester.widgetList<AddressBlock>(
          find.byType(AddressBlock),
        );
        expect(
          addresses.map((address) => address.address),
          round.members.expand(
            (member) => member.review.review.outputs
                .where((output) => output.amountZat > 0)
                .map((output) => output.address),
          ),
        );
        expect(find.text(ScreenCopy.detailsForSupport), findsNothing);
        await tester.tap(
          find.text(fromBatch ? 'Back to summary' : 'Back to review'),
        );
        expect(returned, 1);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'internal round details retain final owned addresses and amounts',
    (tester) async {
      final service = RecordingSharedSpendService(canonicalRound: true);
      final source = internalMoveRoundMembersForDisplay(
        service.defaultRoundReview('ab' * 32),
        count: 2,
      );
      final round = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: RoundDetailsScreen(
            round: round,
            walletName: 'Vault 1',

            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final outputs =
          round.members
              .expand((member) => member.review.review.internalOutputs)
              .toList();
      expect(
        tester
            .widgetList<AddressBlock>(find.byType(AddressBlock))
            .map((address) => address.address),
        outputs.map((output) => output.address),
      );
      expect(
        tester
            .widgetList<DetailRow>(find.byType(DetailRow))
            .where((row) => row.label == 'To this vault')
            .map((row) => row.value),
        outputs.map((output) => formatZat(output.amountZat)),
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final memberCount in [1, 2]) {
    testWidgets(
      'vote details retain exact power and provenance with $memberCount parts',
      (tester) async {
        final service = RecordingSharedSpendService(canonicalRound: true);
        final source = service.votingRoundReview(
          'ab' * 32,
          memberCount: memberCount,
        );
        final round = NativeSigningRoundReview.fromNative(
          source,
          expectedBinding: source['review_binding'] as String,
        );
        final vote = round.voting!;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: RoundDetailsScreen(
              round: round,
              walletName: 'Vault 1',

              onBack: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.text('Type'), findsNothing);
        expect(find.text('Type'), findsNothing);
        expect(
          tester
              .widget<DetailRow>(
                find.widgetWithText(DetailRow, ScreenCopy.votingPower),
              )
              .value,
          formatZat(vote.delegatedAmountZat),
        );
        expect(
          tester
              .widget<DetailRow>(
                find.widgetWithText(DetailRow, ScreenCopy.amountBeforeRounding),
              )
              .value,
          formatZat(vote.rawAmountZat),
        );
        expect(
          find.text(formatBlockHeight(vote.snapshotHeight)),
          findsOneWidget,
        );
        expect(find.text(vote.roundName), findsOneWidget);
        expect(find.text(ScreenCopy.snapshotFromWallet), findsOneWidget);
        expect(
          tester.widget<AddressBlock>(find.byType(AddressBlock)).address,
          vote.hotkeyAddress,
        );
        expect(find.text('Back to review'), findsOneWidget);
        expect(find.text('Back to summary'), findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final memberCount in [1, 2]) {
    testWidgets(
      memberCount == 1
          ? 'voting details hide the part label when there is one part'
          : 'voting details show every part label and member amount for $memberCount parts',
      (tester) async {
        final service = RecordingSharedSpendService(canonicalRound: true);
        addTearDown(service.dispose);
        final source = service.votingRoundReview(
          'ab' * 32,
          memberCount: memberCount,
        );
        final round = NativeSigningRoundReview.fromNative(
          source,
          expectedBinding: source['review_binding'] as String,
        );
        final vote = round.voting!;
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            home: RoundDetailsScreen(
              round: round,
              walletName: 'Vault 1',
              onBack: () {},
            ),
          ),
        );
        await tester.pumpAndSettle();
        if (memberCount == 1) {
          expect(
            find.byWidgetPredicate(
              (widget) =>
                  widget is DetailRow && widget.label.startsWith('Part '),
            ),
            findsNothing,
          );
          expect(find.text(ScreenCopy.qrPart(1, 1)), findsNothing);
        } else {
          expect(vote.members, hasLength(memberCount));
          for (final (index, member) in vote.members.indexed) {
            final label = ScreenCopy.qrPart(index + 1, memberCount);
            final row = find.widgetWithText(DetailRow, label);
            expect(row, findsOneWidget, reason: label);
            expect(
              tester.widget<DetailRow>(row).value,
              formatZat(member.delegatedAmountZat),
              reason: label,
            );
          }
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets(
    'round details show the linked source transaction, pool and amount',
    (tester) async {
      final fixture =
          jsonDecode(
                File(
                  '../fixtures/review-display/linked-transparent-parent.json',
                ).readAsStringSync(),
              )
              as Map<String, dynamic>;
      final source = fixture['review'] as Map<String, dynamic>;
      final round = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
      expect(round.intermediates, hasLength(1));
      final link = round.intermediates.single;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: RoundDetailsScreen(
            round: round,
            walletName: 'Vault 1',
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Spent from an earlier transaction'), findsOneWidget);
      final label =
          '${ScreenCopy.fromTransaction(link.parentOrdinal + 1)} · Transparent';
      final row = find.widgetWithText(DetailRow, label);
      expect(row, findsOneWidget);
      expect(
        tester.widget<DetailRow>(row).value,
        round.network.amount(link.valueZat),
      );
      expect(
        find.text(ScreenCopy.outputOrdinal(link.actionIndex + 1)),
        findsOneWidget,
      );
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'mixed-round input address sources stay distinguishable in details',
    (tester) async {
      final service = RecordingSharedSpendService(canonicalRound: true);
      addTearDown(service.dispose);
      final source = repeatIndependentRoundMembers(
        service.defaultRoundReview('ab' * 32),
        count: 2,
      );
      final members = (source['content'] as Map)['members'] as List;
      final second = jsonDecode(jsonEncode(members[1])) as Map<String, dynamic>;
      final secondInputs = (second['review'] as Map)['inputs'] as List;
      (secondInputs.singleWhere(
                (input) => (input as Map)['authorization'] == 'required',
              )
              as Map)['address_source'] =
          'one_time';
      members[1] = second;
      final round = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
      expect(
        round.members.first.review.review.inputs.where(
          (input) => input.addressSource.name == 'oneTime',
        ),
        isEmpty,
      );
      expect(
        round.members.last.review.review.inputs.where(
          (input) => input.addressSource.name == 'oneTime',
        ),
        hasLength(1),
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: RoundDetailsScreen(
            round: round,
            walletName: 'Vault 1',
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      Finder section(int index) => find.byWidgetPredicate(
        (widget) =>
            widget is Section &&
            widget.label == ScreenCopy.transactionOf(index, 2),
      );
      expect(
        find.descendant(
          of: section(1),
          matching: find.byType(ReviewInputAddressBadge),
        ),
        findsNothing,
      );
      final badge = find.descendant(
        of: section(2),
        matching: find.byType(ReviewInputAddressBadge),
      );
      expect(badge, findsOneWidget);
      expect(
        tester.widget<ReviewInputAddressBadge>(badge).kind,
        ReviewInputAddressKind.oneTime,
      );
      expect(find.text('One-time address'), findsOneWidget);
      final inputRow = find.widgetWithText(DetailRow, 'Input 2 · Ironwood');
      expect(inputRow, findsOneWidget);
      expect(
        tester.widget<DetailRow>(inputRow).value,
        formatZat(round.members.last.review.review.inputs[1].valueZat),
      );
      expect(find.text('Input 1 · Ironwood'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
