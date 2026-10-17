import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:seal/data/account_display_name.dart';
import 'package:seal/data/spend_review.dart';
import 'package:seal/ui/action_dock.dart';
import 'package:seal/ui/app_theme.dart';
import 'package:seal/ui/haze_components.dart';
import 'package:seal/ui/review_presentation.dart';
import 'package:seal/ui/slide_to_approve.dart';
import 'package:seal/ui/spend_review_body.dart';

import 'support/design_capture.dart';
import 'support/spend_review_fixtures.dart';

Widget frame(
  SpendReview review, {
  GlobalKey? boundary,
  AccountDisplayName accountName = AccountDisplayName.defaultAccount0,
}) => MaterialApp(
  theme: buildAppTheme(Brightness.light),
  darkTheme: buildAppTheme(Brightness.dark),
  home: Builder(
    builder: (context) => RepaintBoundary(
      key: boundary,
      child: Scaffold(
        appBar: hazeAppBar(
          context,
          title: Text(
            review.orchardToIronwoodOutput == null
                ? 'Review send'
                : 'Review migration',
          ),
        ),
        body: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: SpendReviewBody(review: review, accountName: accountName),
        ),
        bottomNavigationBar: ReviewApprovalDock(
          binding: 'presentation-only',
          onCompleted: () {},
          onCancel: () {},
        ),
      ),
    ),
  ),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);

  for (final (scenario, width, scale) in [
    ('ordinary', 390.0, 1.0),
    ('ordinary', 320.0, 2.0),
    ('mixed-pools', 390.0, 1.0),
    ('pool-movement', 390.0, 1.0),
    ('many-recipients', 390.0, 1.0),
  ]) {
    testWidgets(
      'indexed review semantics: $scenario, width=$width, scale=$scale',
      (tester) async {
        // This canvas checks the complete source-level semantics graph. Actual
        // phone layout has separate captures; native AX and scrolling need E2E.
        configureCaptureViewport(tester, (
          name: 'semantics-canvas',
          size: Size(width, 12000),
          textScale: scale,
          brightness: Brightness.light,
        ));
        final handle = tester.ensureSemantics();
        final review = spendReviewFixture(scenario);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light)
                .copyWith(platform: TargetPlatform.iOS),
            home: Scaffold(
              body: ListView(
                padding: const EdgeInsets.all(24),
                children: [
                  const Text('Review closes in 4:25'),
                  const SizedBox(height: 16),
                  KeyedSubtree(
                    key: const ValueKey('shared-bound-review'),
                    child: SpendReviewBody(review: review),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        SemanticsNode fact(Finder finder, String label) {
          final node = tester.getSemantics(finder);
          final exported = <SemanticsNode>[];
          void visit(SemanticsNode candidate) {
            final text = candidate.getSemanticsData().label;
            expect(
              text.contains('Amount\n') && text.contains('Change\n'),
              isFalse,
              reason:
                  'A review must not be one aggregate payment/change label.',
            );
            if (candidate.id == node.id) exported.add(candidate);
            candidate.visitChildren((child) {
              visit(child);
              return true;
            });
          }

          visit(
            tester
                .binding
                .renderViews
                .single
                .owner!
                .semanticsOwner!
                .rootSemanticsNode!,
          );
          expect(
            exported,
            hasLength(1),
            reason: '$label must reach the exported tree.',
          );
          expect(node.getSemanticsData().label, label);
          expect(node.isMergedIntoParent, isFalse);
          expect(node.rect.isEmpty, isFalse);
          expect(node.getSemanticsData().flagsCollection.isHidden, isFalse);
          return node;
        }

        void amountFact(Finder label, String title, int zats) {
          fact(label, title);
          final row = find
              .ancestor(of: label, matching: find.byType(Column))
              .first;
          final value = '${formatReviewZecAmount(zats)} ZEC';
          fact(
            find.descendant(of: row, matching: find.bySemanticsLabel(value)),
            value,
          );
        }

        final addressIds = <int>{};
        for (var index = 0; index < review.payments.length; index++) {
          final card = find.byKey(ValueKey('spend-payment-$index'));
          amountFact(
            find.descendant(of: card, matching: find.text('Amount')),
            'Amount',
            review.payments[index].amountZat,
          );
          fact(find.descendant(of: card, matching: find.text('To')), 'To');
          final address = review.payments[index].address;
          final node = fact(
            find.descendant(of: card, matching: find.byType(HazeChunkedValue)),
            address,
          );
          expect(addressIds.add(node.id), isTrue);
        }
        if (review.payments.isEmpty && review.orchardToIronwoodOutput == null) {
          fact(find.text('Within this account'), 'Within this account');
          fact(
            find.text('No payment leaves this account.'),
            'No payment leaves this account.',
          );
        }
        final migrationOutput = review.orchardToIronwoodOutput;
        if (migrationOutput != null) {
          amountFact(find.text('Amount'), 'Amount', migrationOutput.amountZat);
        }
        final feeLabel = migrationOutput == null ? 'Tx fee' : 'Fees';
        amountFact(find.text(feeLabel), feeLabel, review.feeZat);
        for (var index = 0; index < review.internalOutputs.length; index++) {
          final title = review.internalOutputs.length == 1
              ? 'Change'
              : 'Change ${index + 1} of ${review.internalOutputs.length}';
          if (migrationOutput == null) {
            amountFact(
              find.text(title),
              title,
              review.internalOutputs[index].amountZat,
            );
          }
          final ownership = review.payments.isEmpty
              ? 'Belongs to Account 0 · verified by this phone'
              : 'Back to Account 0 · verified by this phone';
          fact(find.text(ownership).at(index), ownership);
          final pool = switch (review.internalOutputs[index].pool) {
            SpendPool.transparent => 'Transparent',
            SpendPool.sapling => 'Sapling',
            SpendPool.orchard => 'Orchard',
            SpendPool.ironwood => 'Ironwood',
          };
          fact(find.text(pool).first, pool);
          final tile = find
              .ancestor(
                of: find.text('Full address'),
                matching: find.byType(ExpansionTile),
              )
              .at(index);
          final action = fact(
            find.descendant(of: tile, matching: find.text('Full address')),
            'Full address',
          );
          expect(
            action.getSemanticsData().hasAction(ui.SemanticsAction.tap),
            isTrue,
          );
          expect(action.getSemanticsData().flagsCollection.isButton, isTrue);
          tester.binding.renderViews.single.owner!.semanticsOwner!
              .performAction(action.id, ui.SemanticsAction.tap);
          await tester.pumpAndSettle();
          final address = fact(
            find
                .descendant(of: tile, matching: find.byType(HazeChunkedValue))
                .first,
            review.internalOutputs[index].address,
          );
          expect(addressIds.add(address.id), isTrue);
        }
        amountFact(
          find.text('Total leaving Account 0'),
          'Total leaving Account 0',
          review.externalDebitZat,
        );
        fact(find.text('Signing with'), 'Signing with');
        fact(
          find.text('Account 0 · Zcash testnet'),
          'Account 0 · Zcash testnet',
        );
        fact(find.text('Expires at block'), 'Expires at block');
        fact(find.text('${review.expiryHeight}'), '${review.expiryHeight}');
        expect(tester.takeException(), isNull);
        handle.dispose();
      },
    );
  }

  for (final viewport in [captureViewports[1], captureViewports[2]]) {
    testWidgets(
      'pointer tap expands and hides the address at ${viewport.name}',
      (tester) async {
        configureCaptureViewport(tester, viewport);
        final review = spendReviewFixture('ordinary');
        await tester.pumpWidget(frame(review));
        final tile = find.ancestor(
          of: find.text('Full address'),
          matching: find.byType(ExpansionTile),
        );
        final title = find.descendant(
          of: tile,
          matching: find.text('Full address'),
        );
        final address = find.byWidgetPredicate(
          (widget) =>
              widget is HazeChunkedValue &&
              widget.value == review.internalOutputs.single.address,
        );
        expect(address, findsNothing);
        await Scrollable.ensureVisible(tester.element(title), alignment: 0.3);
        await tester.pumpAndSettle();
        await tester.tap(title);
        await tester.pumpAndSettle();
        expect(address, findsOneWidget);
        await Scrollable.ensureVisible(tester.element(address), alignment: 0.3);
        await tester.pumpAndSettle();
        final viewportRect = tester.getRect(find.byType(SingleChildScrollView));
        final addressRect = tester.getRect(address);
        expect(addressRect.top, greaterThanOrEqualTo(viewportRect.top - 0.5));
        expect(
          addressRect.bottom,
          lessThanOrEqualTo(viewportRect.bottom + 0.5),
        );
        await Scrollable.ensureVisible(tester.element(title), alignment: 0.3);
        await tester.pumpAndSettle();
        await tester.tap(title);
        await tester.pumpAndSettle();
        expect(address, findsNothing);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('review keeps diagnostic identities out of product copy', (
    tester,
  ) async {
    final review = spendReviewFixture('ordinary');
    await tester.pumpWidget(frame(review));
    for (final label in [
      'Technical bindings',
      'Transaction version',
      'Consensus branch',
      'Request digest',
      'Review hash',
      'Effect hash',
      'Shielded sighash',
    ]) {
      expect(find.text(label), findsNothing);
    }
    String hex(List<int> bytes) =>
        bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
    final visibleValues = tester
        .widgetList<HazeChunkedValue>(find.byType(HazeChunkedValue))
        .map((widget) => widget.value);
    for (final identity in [
      review.requestDigest,
      review.effectHash,
      review.shieldedSighash,
    ]) {
      expect(visibleValues, isNot(contains(hex(identity))));
    }
  });

  testWidgets(
    'migration shows the exact owned target and fees without timing',
    (tester) async {
      final review = spendReviewFixture('migration-full-precision');
      await tester.pumpWidget(frame(review));
      final semantics = tester.ensureSemantics();
      expect(find.bySemanticsLabel('142.22500001 ZEC'), findsOneWidget);
      expect(find.text('Amount'), findsOneWidget);
      expect(find.text('Fees'), findsOneWidget);
      expect(find.text('Migration complete in'), findsNothing);
      expect(find.textContaining('after broadcast'), findsNothing);
      expect(
        find.textContaining('actual confirmation time can vary'),
        findsNothing,
      );
      expect(
        find.text('Belongs to Account 0 · verified by this phone'),
        findsOneWidget,
      );
      expect(find.text('Within this account'), findsNothing);
      expect(find.text('Internal output'), findsNothing);
      expect(find.textContaining('all funds'), findsNothing);
      expect(find.textContaining('all spendable'), findsNothing);
      expect(find.text('Full address'), findsOneWidget);
      expect(find.text('Total leaving Account 0'), findsOneWidget);
      expect(review.externalDebitZat, review.feeZat);
      semantics.dispose();
    },
  );

  testWidgets('local alias supplements the fixed signing account only', (
    tester,
  ) async {
    final review = spendReviewFixture('self');
    final commitment = List<int>.from(review.accountCommitment);
    await tester.pumpWidget(
      frame(review, accountName: AccountDisplayName.fromLocalInput('Main')),
    );
    expect(find.text('Main (Account 0) · Zcash testnet'), findsOneWidget);
    expect(find.text('Total leaving Account 0'), findsOneWidget);
    expect(find.text('This address belongs to Account 0'), findsOneWidget);
    expect(review.accountCommitment, commitment);
  });

  testWidgets('funding count excludes native preauthorized padding', (
    tester,
  ) async {
    await tester.pumpWidget(frame(spendReviewFixture('ordinary')));
    await tester.ensureVisible(find.text('How this is funded'));
    await tester.tap(find.text('How this is funded'));
    await tester.pumpAndSettle();
    expect(find.text('1 input'), findsOneWidget);
    expect(find.text('2 inputs'), findsNothing);
  });

  testWidgets('mixed pools disclose public movement and signed pool nets', (
    tester,
  ) async {
    await tester.pumpWidget(frame(spendReviewFixture('mixed-pools')));
    expect(find.text('Cross-pool amounts are public.'), findsOneWidget);
    await tester.ensureVisible(find.text('How this is funded'));
    await tester.tap(find.text('How this is funded'));
    await tester.pumpAndSettle();
    expect(find.text('Orchard net out'), findsOneWidget);
    expect(find.text('+0.0011 ZEC'), findsOneWidget);
    expect(find.text('Ironwood net in'), findsOneWidget);
    expect(find.text('−0.001 ZEC'), findsOneWidget);
    expect(
      find.text(
        'Pool net is inputs minus outputs. The sum of pool nets equals the verified Tx fee.',
      ),
      findsOneWidget,
    );
  });

  testWidgets('pool movement presents both verified pool directions', (
    tester,
  ) async {
    await tester.pumpWidget(frame(spendReviewFixture('pool-movement')));
    expect(find.text('Cross-pool amounts are public.'), findsOneWidget);
    await tester.ensureVisible(find.text('How this is funded'));
    await tester.tap(find.text('How this is funded'));
    await tester.pumpAndSettle();
    expect(find.text('Orchard net out'), findsOneWidget);
    expect(find.text('+0.01 ZEC'), findsOneWidget);
    expect(find.text('Ironwood net in'), findsOneWidget);
    expect(find.text('−0.0099 ZEC'), findsOneWidget);
  });

  testWidgets('ordinary review keeps one-pool funding concise', (tester) async {
    await tester.pumpWidget(frame(spendReviewFixture('ordinary')));
    expect(find.text('Cross-pool amounts are public.'), findsNothing);
    await tester.ensureVisible(find.text('How this is funded'));
    await tester.tap(find.text('How this is funded'));
    await tester.pumpAndSettle();
    expect(find.text('Ironwood net out'), findsOneWidget);
    expect(find.text('+0.0001 ZEC'), findsOneWidget);
    expect(find.textContaining('Orchard net'), findsNothing);
  });

  testWidgets('transparent output has no message and shows its public pool', (
    tester,
  ) async {
    await tester.pumpWidget(frame(spendReviewFixture('transparent-output')));
    expect(find.text('Transparent address'), findsOneWidget);
    expect(find.text('Output pool · Transparent'), findsOneWidget);
    expect(
      find.text('This output is public on the blockchain.'),
      findsOneWidget,
    );
    expect(find.text('Message'), findsNothing);
  });

  testWidgets('Sapling address kind uses the validated fallback label', (
    tester,
  ) async {
    await tester.pumpWidget(frame(spendReviewFixture('sapling-output')));
    expect(find.text('Shielded address'), findsOneWidget);
    expect(find.text('Output pool · Sapling'), findsOneWidget);
  });

  for (final scenario in ['empty-memo', 'binary-memo']) {
    testWidgets('$scenario preserves full raw memo inspection', (tester) async {
      final review = spendReviewFixture(scenario);
      await tester.pumpWidget(frame(review));
      expect(
        find.text(scenario == 'empty-memo' ? 'None' : 'Binary memo'),
        findsOneWidget,
      );
      final inspect = find.text('Inspect memo bytes').first;
      await tester.ensureVisible(inspect);
      await tester.tap(inspect);
      await tester.pumpAndSettle();
      expect(
        find.byWidgetPredicate(
          (widget) =>
              widget is HazeChunkedValue &&
              widget.value == review.payments.first.memo!.hex,
        ),
        findsOneWidget,
      );
    });
  }

  testWidgets(
    'self payment retains received amount but only fee leaves account',
    (tester) async {
      final review = spendReviewFixture('self');
      await tester.pumpWidget(frame(review));
      expect(review.externalPaymentZat, 200000);
      expect(review.externalDebitZat, 10000);
      expect(find.text('This address belongs to Account 0'), findsOneWidget);
      expect(find.text('Total leaving Account 0'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'Max without positive internal outputs has no invented change address',
    (tester) async {
      await tester.pumpWidget(frame(spendReviewFixture('max-no-change')));
      expect(find.text('No change returned'), findsOneWidget);
      expect(
        find.text('Back to Account 0 · verified by this phone'),
        findsNothing,
      );
      expect(
        find
            .byType(HazeChunkedValue)
            .evaluate()
            .where(
              (element) => (element.widget as HazeChunkedValue).value
                  .startsWith('utest'),
            )
            .length,
        1,
      );
    },
  );

  testWidgets(
    'multiple internal outputs retain distinct amounts and full addresses',
    (tester) async {
      await tester.pumpWidget(frame(spendReviewFixture('multiple-change')));
      expect(find.text('Change 1 of 2'), findsOneWidget);
      expect(find.text('Change 2 of 2'), findsOneWidget);
      expect(find.textContaining('Internal output'), findsNothing);
      expect(
        find.text('Back to Account 0 · verified by this phone'),
        findsNWidgets(2),
      );
      expect(find.text('Total leaving Account 0'), findsOneWidget);
    },
  );

  testWidgets(
    'all recipient addresses are in open cards without an exposure gate',
    (tester) async {
      final review = spendReviewFixture('many-recipients');
      await tester.pumpWidget(frame(review));
      expect(find.text('Recipient 8 of 8'), findsOneWidget);
      await tester.ensureVisible(find.byKey(const ValueKey('spend-payment-7')));
      await tester.pump();
      for (var index = 0; index < 8; index++) {
        final card = find.byKey(ValueKey('spend-payment-$index'));
        expect(
          find.descendant(of: card, matching: find.byType(HazeChunkedValue)),
          findsOneWidget,
        );
      }
      final dock = find.byType(HazeActionDock);
      expect(
        find.descendant(
          of: dock,
          matching: find.text('Total leaving Account 0'),
        ),
        findsNothing,
      );
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'dependent scope is distinct from independent batch and chain completion',
    (tester) async {
      await tester.pumpWidget(frame(spendReviewFixture('dependent')));
      expect(find.text('Dependent transaction'), findsOneWidget);
      expect(find.text('Stage 2 · Part 3'), findsOneWidget);
      expect(
        find.textContaining('Vizor coordinates the remaining steps.'),
        findsOneWidget,
      );
      expect(find.textContaining('independent'), findsNothing);
      expect(find.text('No payment leaves this account.'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  for (final viewport in captureViewports) {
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
      'sapling-output',
    ]) {
      testWidgets('core spend $scenario ${viewport.name}', (tester) async {
        configureCaptureViewport(tester, viewport);
        final boundary = GlobalKey();
        await tester.pumpWidget(
          frame(spendReviewFixture(scenario), boundary: boundary),
        );
        await tester.pumpAndSettle();
        for (final element
            in find
                .byWidgetPredicate(
                  (widget) => widget is Text && widget.softWrap == false,
                )
                .evaluate()) {
          final paragraph = element.findRenderObject()! as RenderParagraph;
          expect(
            paragraph.getMaxIntrinsicWidth(double.infinity),
            lessThanOrEqualTo(paragraph.size.width + 0.5),
            reason: 'Every atomic amount segment must paint completely at the selected text scale.',
          );
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: 'core-spend-$scenario',
          viewport: viewport,
          primaryControls: ['Slide to sign', 'Cancel request'],
          evidence: {
            'presentationOnly': true,
            'nativeAdmissionEstablished': false,
            'numericDock': false,
          },
        );
        if (scenario == 'mixed-pools' || scenario == 'pool-movement') {
          final warning = find.text('Cross-pool amounts are public.');
          await tester.ensureVisible(warning);
          await tester.pumpAndSettle();
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'core-spend-$scenario-cross-pool',
            viewport: viewport,
            primaryControls: ['Slide to sign', 'Cancel request'],
            evidence: {
              'presentationOnly': true,
              'crossPoolWarningVisible': true,
            },
          );
          final funding = find.text('How this is funded');
          await tester.ensureVisible(funding);
          await tester.tap(funding);
          await tester.pumpAndSettle();
          await tester.ensureVisible(find.text('Ironwood net in'));
          await tester.pumpAndSettle();
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'core-spend-$scenario-funding',
            viewport: viewport,
            primaryControls: ['Slide to sign', 'Cancel request'],
            evidence: {
              'presentationOnly': true,
              'poolNetsExpanded': true,
            },
          );
        }
        if (scenario == 'multiple-change') {
          for (var index = 1; index <= 2; index++) {
            final heading = find.text('Change $index of 2');
            expect(heading, findsOneWidget);
            await tester.ensureVisible(heading);
            await tester.pumpAndSettle();
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'core-spend-change-$index-of-2',
              viewport: viewport,
              primaryControls: ['Slide to sign', 'Cancel request'],
            );
          }
        }
      });
    }
  }
}
