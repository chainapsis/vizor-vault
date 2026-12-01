import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/disclosure_row.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/verified_value_flow.dart';

import 'support/design_capture.dart';
import 'support/spend_review_fixtures.dart';

Widget host(Widget child, {double scale = 1}) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  home: MediaQuery(
    data: MediaQueryData(textScaler: TextScaler.linear(scale)),
    child: Scaffold(
      body: SingleChildScrollView(child: SizedBox(width: 288, child: child)),
    ),
  ),
);

void main() {
  setUpAll(loadCaptureFonts);
  for (final scale in [1.0, 2.0]) {
    for (final card in [false, true]) {
      testWidgets(
        'long memo full semantics and in-place disclosure $scale card=$card',
        (tester) async {
          final semantics = tester.ensureSemantics();
          try {
            final memo = List.filled(8, 'שלום 123 456 · public memo').join(' ');
            await tester.pumpWidget(
              host(
                card
                    ? VerifiedRecipient(
                        output: VerifiedValueOutput(
                          ownership: VerifiedOutputOwnership.recipient,
                          amountZat: 1,
                          poolLabel: ScreenCopy.ironwood,
                          memo: VerifiedMemoFacts(
                            displayText: memo,
                            rawHex: '00' * 512,
                          ),
                        ),
                        index: 0,
                        count: 1,
                        asCard: true,
                        compact: false,
                      )
                    : IntentSummaryRow(label: ScreenCopy.memo, value: memo),
                scale: scale,
              ),
            );
            await tester.pumpAndSettle();
            final row = find.ancestor(
              of: find.text(ScreenCopy.memo),
              matching: find.byType(VaultDisclosureRow),
            );
            final toggle = find.descendant(
              of: row,
              matching: find.byWidgetPredicate(
                (w) => w is Semantics && w.properties.expanded != null,
              ),
            );
            expect(row, findsOneWidget);
            final preview = find.byWidgetPredicate(
              (w) => w is Text && w.semanticsLabel == memo,
            );
            expect(preview, findsOneWidget);
            expect(tester.widget<Text>(preview).maxLines, 2);
            expect(
              tester.widget<Text>(preview).data,
              memoDirectionalText(memo),
            );
            expect(
              tester
                  .getSemantics(toggle)
                  .getSemanticsData()
                  .flagsCollection
                  .isExpanded
                  .toBoolOrNull(),
              false,
            );
            expect(
              tester.getSemantics(toggle).getSemanticsData().label,
              contains(memo),
            );
            await tester.tap(find.text(ScreenCopy.memo));
            await tester.pumpAndSettle();
            expect(
              tester
                  .getSemantics(toggle)
                  .getSemanticsData()
                  .flagsCollection
                  .isExpanded
                  .toBoolOrNull(),
              true,
            );
            expect(tester.widget<Text>(preview).maxLines, isNull);
            expect(
              tester.widget<Text>(preview).data,
              memoDirectionalText(memo),
            );
            await tester.tap(find.text(ScreenCopy.memo));
            await tester.pumpAndSettle();
            expect(tester.widget<Text>(preview).maxLines, 2);
            expect(tester.takeException(), isNull);
          } finally {
            semantics.dispose();
          }
        },
      );
    }
    testWidgets('short empty and data memo rows have no disclosure $scale', (
      tester,
    ) async {
      for (final memo in [
        'Short memo',
        'Line one\nLine two',
        ScreenCopy.intentNone,
        ScreenCopy.memoDataDetails,
      ]) {
        await tester.pumpWidget(
          host(
            IntentSummaryRow(label: ScreenCopy.memo, value: memo),
            scale: scale,
          ),
        );
        expect(find.byType(VaultDisclosureRow), findsNothing, reason: memo);
      }
    });
  }
  for (final unusual in [false, true]) {
    for (final expiry in [0, 10000050]) {
      testWidgets(
        'main warnings from frozen facts change=$unusual expiry=$expiry',
        (tester) async {
          final fields = spendReviewFields('empty-memo')
            ..['change_index_unusual'] = unusual
            ..['expiry_height'] = expiry;
          final review = SpendReview.fromVerifiedFacts(fields);
          await tester.pumpWidget(
            host(
              SigningIntentReview(
                amountZat: review.externalPaymentZat,
                action: ScreenCopy.youSend,
                accountName: AccountDisplayName.defaultAccount0,
                review: review,
                detailsContent: const SizedBox.shrink(),
              ),
            ),
          );
          expect(
            find.text(ScreenCopy.changeIndexUnusualWarning),
            unusual ? findsOneWidget : findsNothing,
          );
          expect(
            find.text(ScreenCopy.noExpiry),
            expiry == 0 ? findsOneWidget : findsNothing,
          );
          if (expiry == 0) {
            expect(
              tester.getTopLeft(find.text(ScreenCopy.networkFee)).dy,
              lessThan(tester.getTopLeft(find.text(ScreenCopy.expiry)).dy),
            );
            expect(
              tester.getTopLeft(find.text(ScreenCopy.expiry)).dy,
              lessThan(tester.getTopLeft(find.text(ScreenCopy.intentTotal)).dy),
            );
          }
        },
      );
    }
  }
  for (final terminal in [false, true]) {
    testWidgets(
      'round uses terminal change flag instead of intermediate flag $terminal',
      (tester) async {
        final raw = jsonDecode(
          File('../fixtures/app/signing_round_schema2_review.json')
              .readAsStringSync(),
        ) as Map<String, dynamic>;
        final content = raw['content'] as Map<String, dynamic>;
        content['change_index_unusual'] = terminal;
        final members = content['members'] as List;
        for (final member in members) {
          member['change_index_unusual'] = terminal;
          member['review']['change_index_unusual'] = true;
        }
        final round = NativeSigningRoundReview.fromNative(
          raw,
          expectedBinding: raw['review_binding'] as String,
        );
        await tester.pumpWidget(
          host(
            SigningIntentReview(
              amountZat: round.paymentOutputZat,
              action: ScreenCopy.youSend,
              accountName: AccountDisplayName.defaultAccount0,
              roundReview: round,
              detailsContent: const SizedBox.shrink(),
            ),
          ),
        );
        expect(
          find.text(ScreenCopy.changeIndexUnusualWarning),
          terminal ? findsOneWidget : findsNothing,
        );
      },
    );
  }
}
