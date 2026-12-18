import 'package:vizor_vault/core/design/widgets/vault_identity.dart';

import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/rendering.dart';
import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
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
import 'support/independent_adapter_fixtures.dart';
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

Map<String, dynamic> _ordinaryCapture() {
  final capture = independentReviewCapture('ordinary-send-review.json');
  final original = jsonEncode(capture);
  addTearDown(() {
    expect(jsonEncode(capture) == original, isTrue);
    expect(
      jsonEncode(independentReviewCapture('ordinary-send-review.json')) ==
          original,
      isTrue,
    );
  });
  return capture;
}

void main() {
  setUpAll(loadCaptureFonts);
  test(
    'historical warning payment fixture keeps provenance and is refused',
    () {
      final capture = _ordinaryCapture();
      NativeSigningRoundReview.fromNative(
        capture,
        expectedBinding: capture['review_binding'] as String,
      );
      const filename = 'signing_round_schema2_review.json';
      final file = File('../fixtures/app/$filename');
      final source = file.readAsStringSync();
      final provenance = jsonDecode(
        File('../fixtures/app/signing_round_schema2_review.provenance.json')
            .readAsStringSync(),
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

  testWidgets('indexed batch memo keeps the full disclosure at narrow width', (
    tester,
  ) async {
    const label = 'Memo · Transaction 12 · Output 10';
    final memo = 'Synthetic payment record. ' * 12;
    await tester.pumpWidget(
      host(
        Section(
          children: [ReviewMessageRow(label: label, value: memo)],
        ),
      ),
    );
    expect(find.byType(VaultDisclosureRow), findsOneWidget);
    expect(tester.takeException(), isNull);
    await tester.tap(find.text(label));
    await tester.pumpAndSettle();
    final full = find.byWidgetPredicate(
      (w) => w is Text && w.semanticsLabel == memo && w.maxLines == null,
    );
    expect(full, findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('two-line card memo keeps its existing disclosure boundary', (
    tester,
  ) async {
    tester.view
      ..physicalSize = const Size(390, 844)
      ..devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const memo = 'Public memo: please confirm this transfer reference 01.';
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: const Scaffold(
          body: Padding(
            padding: EdgeInsets.symmetric(horizontal: 24),
            child: Section(children: [ReviewMessageRow(value: memo)]),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(VaultDisclosureRow), findsNothing);
    final paragraph = tester.renderObject<RenderParagraph>(
      find.descendant(
        of: find.text(memoDirectionalText(memo)),
        matching: find.byType(RichText),
      ),
    );
    final lines = paragraph
        .getBoxesForSelection(
          TextSelection(
            baseOffset: 0,
            extentOffset: paragraph.text.toPlainText().length,
          ),
        )
        .map((box) => box.top)
        .toSet();
    expect(lines, hasLength(2));
  });
  for (final width in [320.0, 390.0]) {
    for (final scale in [1.0, 2.0]) {
      for (final brightness in Brightness.values) {
        for (final long in [false, true]) {
          testWidgets('card memo inset $width/$scale/$brightness long=$long', (
            tester,
          ) async {
            tester.view
              ..physicalSize = Size(width, 844)
              ..devicePixelRatio = 1;
            addTearDown(tester.view.reset);
            final memo = long ? 'X' * 512 : 'Thanks';
            await tester.pumpWidget(
              MaterialApp(
                theme: buildAppTheme(brightness),
                home: MediaQuery(
                  data: MediaQueryData(
                    size: Size(width, 844),
                    textScaler: TextScaler.linear(scale),
                  ),
                  child: Scaffold(
                    body: SingleChildScrollView(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Section(
                          children: [
                            ReviewMessageRow(value: memo),
                            const DetailRow(
                              label: 'Tx fee',
                              value: '0.0001 TAZ',
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            );
            await tester.pumpAndSettle();
            final card = find.byType(GroupCard);
            final label = find.text('Memo');
            final fee = find.text('Tx fee');
            void expectInset() {
              expect(
                tester.getTopLeft(label).dx - tester.getTopLeft(card).dx,
                16,
              );
              expect(tester.getTopLeft(label).dx, tester.getTopLeft(fee).dx);
            }

            expectInset();
            expect(
              find.byType(VaultDisclosureRow),
              long ? findsOneWidget : findsNothing,
            );
            if (long) {
              final arrow = find.byKey(
                const ValueKey('vault-disclosure-chevron'),
              );
              expect(
                tester.getTopRight(card).dx - tester.getTopRight(arrow).dx,
                greaterThanOrEqualTo(16),
              );
              await tester.tap(label);
              await tester.pumpAndSettle();
              expectInset();
              final full = find.byWidgetPredicate(
                (w) =>
                    w is Text && w.semanticsLabel == memo && w.maxLines == null,
              );
              expect(full, findsOneWidget);
              final paragraph = tester.renderObject<RenderParagraph>(
                find.descendant(of: full, matching: find.byType(RichText)),
              );
              expect(paragraph.didExceedMaxLines, isFalse);
              expect(
                tester.getTopLeft(full).dx - tester.getTopLeft(card).dx,
                16,
              );
              expect(
                tester.getTopRight(full).dx,
                lessThanOrEqualTo(tester.getTopRight(card).dx - 16),
              );
              await tester.scrollUntilVisible(fee, 250);
              expect(fee.hitTestable(), findsOneWidget);
              await tester.ensureVisible(label);
              await tester.tap(label);
              await tester.pumpAndSettle();
              expectInset();
            }
            expect(tester.takeException(), isNull);
          });
        }
      }
    }
  }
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
              VaultIdentityScope(
                name: 'Vault 1',
                shortId: null,
                child: SigningIntentReview(
                  amountZat: review.externalPaymentZat,
                  action: ScreenCopy.youSend,
                  accountName: AccountDisplayName.defaultAccount0,
                  review: review,
                  memberAmounts: syntheticMemberAmounts(review),
                  detailsContent: const SizedBox.shrink(),
                ),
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
      'synthetic round uses terminal change flag instead of intermediate flag $terminal',
      (tester) async {
        final capture = _ordinaryCapture();
        final binding = capture['review_binding'] as String;
        final parent = NativeSigningRoundReview.fromNative(
          capture,
          expectedBinding: binding,
        );
        expect(parent.operationId, capture['operation_id']);
        expect(parent.requestDigest, capture['request_digest']);
        expect(parent.reviewBinding, binding);
        expect(parent.network, SpendNetwork.mainnet);
        expect(parent.members.single.ordinal, 0);
        // Synthetic warning flags; the original producer capture stays intact.
        final raw = jsonDecode(jsonEncode(capture)) as Map<String, dynamic>;
        final content = raw['content'] as Map<String, dynamic>;
        content['change_index_unusual'] = terminal;
        final members = content['members'] as List;
        for (final member in members) {
          member['change_index_unusual'] = terminal;
          member['review']['change_index_unusual'] = true;
        }
        final round = NativeSigningRoundReview.fromNative(
          raw,
          expectedBinding: binding,
        );
        await tester.pumpWidget(
          host(
            VaultIdentityScope(
              name: 'Vault 1',
              shortId: null,
              child: SigningIntentReview(
                amountZat: round.presentation.headlineZat,
                action: ScreenCopy.youSend,
                accountName: AccountDisplayName.defaultAccount0,
                roundReview: round,
                detailsContent: const SizedBox.shrink(),
              ),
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
