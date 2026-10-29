import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/native_signing_round_review.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/haze_components.dart';
import 'package:vault/ui/signing_intent_review.dart';
import 'package:vault/ui/spend_review_body.dart';

import 'support/design_capture.dart';
import 'support/spend_review_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  testWidgets(
    'voting presents the frozen delegation and its snapshot provenance',
    (tester) async {
      final service = RecordingSharedSpendService(canonicalRound: true);
      final source = service.votingRoundReview('ab' * 32);
      final round = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
      final voting = round.voting!;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: SigningIntentReview(
                amountZat: voting.delegatedAmountZat,
                action: ScreenCopy.youDelegate,
                accountName: AccountDisplayName.defaultAccount0,
                roundReview: round,
                detailsContent: const SizedBox.shrink(),
              ),
            ),
          ),
        ),
      );
      expect(find.text(ScreenCopy.votingPower), findsOneWidget);
      expect(find.text(ScreenCopy.delegationRecipientLabel), findsOneWidget);
      expect(
        tester.widget<HazeChunkedValue>(find.byType(HazeChunkedValue)).value,
        voting.hotkeyAddress,
      );
      expect(find.text(ScreenCopy.noFundsSent), findsOneWidget);
      expect(find.text(voting.roundName), findsOneWidget);
      expect(find.text('${voting.snapshotHeight}'), findsOneWidget);
      expect(find.text(ScreenCopy.snapshotAndRoundProvenance), findsOneWidget);
      expect(find.text('Raw note amount'), findsNothing);
      expect(tester.takeException(), isNull);
      await service.dispose();
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'exact move and full local alias remain available at 320/200 $brightness',
      (tester) async {
        configureCaptureViewport(tester, (
          name: 'precise',
          size: const Size(320, 740),
          textScale: 2.0,
          brightness: brightness,
        ), safeArea: true);
        final review = spendReviewFixture('migration-full-precision');
        final alias = AccountDisplayName.fromLocalInput(
          'Daily spending wallet kept offline for family',
        );
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: Scaffold(
              body: SingleChildScrollView(
                child: SigningIntentReview(
                  amountZat: 14222500001,
                  action: ScreenCopy.youMove,
                  review: review,
                  accountName: alias,
                  detailsContent: SpendReviewBody(
                    review: review,
                    accountName: alias,
                  ),
                ),
              ),
            ),
          ),
        );
        expect(find.text(ScreenCopy.youMove), findsOneWidget);
        expect(
          find.textContaining('142.22500001', findRichText: true),
          findsOneWidget,
        );
        final from = tester.widget<Text>(
          find.byKey(const ValueKey('intent-from-alias')),
        );
        expect(from.maxLines, 2);
        expect(from.textSpan!.toPlainText(), 'From ${alias.customLabel}');
        expect(
          tester
              .widgetList<HazeChunkedValue>(find.byType(HazeChunkedValue))
              .map((value) => value.value),
          contains(review.internalOutputs.single.address),
        );
        await tester.ensureVisible(find.text(ScreenCopy.transactionDetails));
        await tester.tap(find.text(ScreenCopy.transactionDetails));
        await tester.pumpAndSettle();
        expect(find.text(alias.customLabel!), findsOneWidget);
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is Text &&
                (widget.data ?? widget.textSpan?.toPlainText() ?? '')
                        .replaceAll('\u00a0', ' ') ==
                    'Account 0',
          ),
          findsWidgets,
        );
        expect(find.text('Funding'), findsOneWidget);
        expect(tester.takeException(), isNull);
      },
    );
  }
  testWidgets(
    'linked review shows final recipients and the native aggregate debit',
    (tester) async {
      final source = jsonDecode(
        File('test/fixtures/signing_round_owned_transparent_review.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      final round = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: Scaffold(
            body: SingleChildScrollView(
              child: SigningIntentReview(
                amountZat: round.externalOutgoingZat,
                action: ScreenCopy.youSend,
                roundReview: round,
                accountName: AccountDisplayName.defaultAccount0,
                detailsContent: SigningRoundReviewBody(review: round),
              ),
            ),
          ),
        ),
      );
      final visible = tester
          .widgetList<HazeChunkedValue>(find.byType(HazeChunkedValue))
          .map((value) => value.value)
          .toList();
      for (final member in round.members) {
        for (final output in member.review.review.payments) {
          final intermediate = round.intermediates.any(
            (link) =>
                link.parentOrdinal == member.globalOrdinal &&
                link.pool == output.pool &&
                link.actionIndex == output.actionIndex,
          );
          if (!intermediate) expect(visible, contains(output.address));
        }
      }
      expect(
        tester
            .widgetList<HazeAmountText>(find.byType(HazeAmountText))
            .map((amount) => amount.amount),
        contains(round.totalLeavingZat),
      );
      expect(find.text(ScreenCopy.publicRecipientCaution), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );
}
