import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/review_format.dart';
import 'package:vizor_vault/features/signing/review/round_details_screen.dart';
import 'package:vizor_vault/features/wallet/widgets/passphrase_wallet_badge.dart';

import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';

void main() {
  for (final fromBatch in [false, true]) {
    testWidgets(
      'round facts preserve values and return to ${fromBatch ? 'summary' : 'review'}',
      (tester) async {
        final source = repeatIndependentRoundMembers(
          jsonDecode(
            File('../fixtures/app/signing_round_schema2_review.json')
                .readAsStringSync(),
          ) as Map<String, dynamic>,
          count: 2,
        );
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
              isPassphraseWallet: true,
              fromBatchSummary: fromBatch,
              technicalDetails: const Text('Complete native facts'),
              onBack: () => returned++,
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(find.byType(PassphraseWalletBadge), findsOneWidget);
        expect(find.text('Vault 1'), findsOneWidget);
        expect(find.text('3,428,194'), findsNWidgets(2));
        expect(find.text(ScreenCopy.crossPoolPrivacy), findsOneWidget);
        expect(
          tester
              .widget<DetailRow>(
                find.widgetWithText(DetailRow, 'Total leaving'),
              )
              .value,
          formatZat(round.totalLeavingZat),
        );
        final addresses = tester.widgetList<AddressBlock>(
          find.byType(AddressBlock),
        );
        expect(
          addresses.map((address) => address.address),
          round.members.expand(
            (member) => member.review.review.paymentDestinations.map(
              (output) => output.address,
            ),
          ),
        );
        expect(find.text('Complete native facts'), findsNothing);
        await tester.ensureVisible(find.text(ScreenCopy.detailsForSupport));
        await tester.tap(find.text(ScreenCopy.detailsForSupport));
        await tester.pumpAndSettle();
        expect(find.text('Complete native facts'), findsOneWidget);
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
            technicalDetails: const SizedBox.shrink(),
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      final outputs = round.members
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
            .where((row) => row.label == ScreenCopy.verifiedThisAccount)
            .map((row) => row.value),
        outputs.map((output) => formatZat(output.amountZat)),
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'vote details retain exact power, grouped snapshot and provenance',
    (tester) async {
      final service = RecordingSharedSpendService(canonicalRound: true);
      final source = service.votingRoundReview('ab' * 32);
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
            technicalDetails: const SizedBox.shrink(),
            onBack: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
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
      expect(find.text(formatBlockHeight(vote.snapshotHeight)), findsOneWidget);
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
