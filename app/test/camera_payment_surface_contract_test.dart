import 'dart:convert';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:vizor_vault/core/review/review_format.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/spend_review_details.dart';
import 'package:vizor_vault/features/signing/review/spend_review_body.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/features/signing/review/review_pool_flow.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'support/spend_review_fixtures.dart';

void main() {
  testWidgets(
    'camera payment checks the pushed facts page then returns to review',
    (tester) async {
      final semantics = tester.ensureSemantics();
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      try {
        final fields = spendReviewFields('ordinary');
        final cameraFixture = jsonDecode(
          File('../fixtures/native-vault/review.json').readAsStringSync(),
        ) as Map<String, dynamic>;
        // Keep the presentation fixture's expiry aligned with the actor's actual APK oracle.
        fields['expiry_height'] = cameraFixture['expiry_height'];
        final review = SpendReview.fromVerifiedFacts(fields);
        final recipient = review.outputs.singleWhere(
          (output) => output.role == SpendOutputRole.externalPayment,
        );
        final change = review.outputs.singleWhere(
          (output) => output.role == SpendOutputRole.ownedInternal,
        );
        const memo = 'Seal G1 synthetic external memo';
        expect(recipient.memo!.decodedText, memo);
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(Brightness.light),
            builder: (context, child) => VaultIdentityScope(
              name: 'Camera fixture vault',
              shortId: 'AB CD',
              child: child!,
            ),
            home: Builder(
              builder: (context) => Scaffold(
                appBar: AppBar(title: const Text('Review payment')),
                body: SingleChildScrollView(
                  child: SigningIntentReview(
                    amountZat: review.externalPaymentZat,
                    action: ScreenCopy.youSend,
                    accountName: AccountDisplayName.defaultAccount0,
                    review: review,
                    memberAmounts: syntheticMemberAmounts(review),
                    detailsContent: SpendReviewDetails(
                      review: review,
                      retainedZat: syntheticRetainedZat(review),
                      outputs: verifiedSpendOutputs(
                        review,
                        AccountDisplayName.defaultAccount0,
                      ),
                    ),
                    onOpenDetails: (_) => Navigator.of(context).push<void>(
                      MaterialPageRoute(
                        builder: (detailsContext) => PaymentDetailsScreen(
                          review: review,
                          account: 'Account 0',
                          onBack: () => Navigator.of(detailsContext).pop(),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        final memoNode = find.bySemanticsLabel(RegExp(RegExp.escape(memo)));
        await tester.ensureVisible(memoNode);
        expect(memoNode, findsOneWidget);
        final details = find.text('Transaction details');
        await tester.ensureVisible(details);
        await tester.tap(details);
        await tester.pumpAndSettle();
        expect(find.byType(PaymentDetailsScreen), findsOneWidget);
        expect(find.text('Hashes and memo bytes'), findsNothing);
        List<String> detailLabels() {
          final identity = find.byWidgetPredicate(
            (widget) => widget is DetailRow && widget.label == 'Signing with',
          );
          final labels = <String>[];
          tester.getSemantics(identity).parent!.visitChildren((node) {
            if (node.label.isNotEmpty) labels.add(node.label);
            return true;
          });
          return labels;
        }

        const headings = ['Pools', 'Inputs', 'Outputs', 'Expiry'];
        final entirePage = detailLabels();
        for (final heading in headings) {
          expect(entirePage.where((label) => label == heading), hasLength(1));
        }
        expect(
          headings.map(entirePage.indexOf),
          orderedEquals(headings.map(entirePage.indexOf).toList()..sort()),
        );
        // Mirror AccessibilityBridge's IS_HIDDEN skip before addChild, rather
        // than treating Flutter's complete hidden-child list as an Android tree.
        final identityRow = find.byWidgetPredicate(
          (widget) => widget is DetailRow && widget.label == 'Signing with',
        );
        final content = tester.getSemantics(identityRow).parent!;
        final scrollable = tester.state<ScrollableState>(
          find
              .descendant(
                of: find.byType(PaymentDetailsScreen),
                matching: find.byType(Scrollable),
              )
              .first,
        );
        final position = scrollable.position;
        final fullIds = <int>[];
        content.visitChildren((node) {
          if (node.label.isNotEmpty) fullIds.add(node.id + 1);
          return true;
        });
        final projected = <Map<String, Object>>[];
        final maxOffset = position.maxScrollExtent.ceil();
        for (var offset = 0; offset <= maxOffset; offset++) {
          position.jumpTo(offset.toDouble().clamp(0, position.maxScrollExtent));
          await tester.pumpAndSettle();
          expect(
            content.getSemanticsData().hasAction(SemanticsAction.scrollDown),
            position.pixels > position.minScrollExtent,
          );
          expect(
            content.getSemanticsData().hasAction(SemanticsAction.scrollUp),
            position.pixels < position.maxScrollExtent,
          );
          final nodes = <Map<String, Object>>[];
          content.visitChildren((node) {
            if (node.flagsCollection.isHidden || node.label.isEmpty) {
              return true;
            }
            final rect = node.transform == null
                ? node.rect
                : MatrixUtils.transformRect(node.transform!, node.rect);
            nodes.add({
              'identity': node.id + 1,
              'parentIdentity': content.id + 1,
              'label': node.label,
              'left': rect.left.round(),
              'top': rect.top.round(),
              'right': rect.right.round(),
              'bottom': rect.bottom.round(),
            });
            return true;
          });
          projected.add({
            'nodes': nodes,
            'atStart': position.pixels == position.minScrollExtent,
            'atEnd': position.pixels == position.maxScrollExtent,
          });
        }
        expect(
          projected.where((snapshot) {
            final labels = (snapshot['nodes']! as List<Map<String, Object>>)
                .map((node) => node['label']);
            return headings.every(labels.contains);
          }),
          isEmpty,
        );
        final assembled = <int, String>{};
        Set<int>? previousAnchors;
        for (final snapshot in projected) {
          final nodes = snapshot['nodes']! as List<Map<String, Object>>;
          final anchors = nodes
              .where(
                (node) =>
                    headings.contains(node['label']) ||
                    (node['label']! as String).contains('\n'),
              )
              .map((node) => node['identity']! as int)
              .toSet();
          if (previousAnchors != null) {
            expect(anchors.intersection(previousAnchors), isNotEmpty);
          }
          previousAnchors = anchors;
          final order = nodes
              .map((node) => fullIds.indexOf(node['identity']! as int))
              .toList();
          expect(order, orderedEquals(order.toList()..sort()));
          for (final node in nodes) {
            final id = node['identity']! as int;
            final label = node['label']! as String;
            if (assembled.containsKey(id)) expect(assembled[id], label);
            assembled[id] = label;
          }
        }
        expect(assembled.keys.toSet(), fullIds.toSet());
        expect(fullIds.map((id) => assembled[id]), entirePage);
        expect(projected.first['atStart'], isTrue);
        expect(projected.last['atEnd'], isTrue);
        final export = Platform.environment['VAULT_CAMERA_PROJECTION_PATH'];
        if (export != null) {
          File(export).writeAsStringSync(jsonEncode(projected));
        }
        // This log reports only counts from public synthetic widgets.
        debugPrint(
          'Android hidden-child projection: ${projected.length} observations, '
          '${assembled.length} unique nodes, 0 complete single snapshots',
        );
        position.jumpTo(0);
        await tester.pumpAndSettle();

        void expectInSection(String? section, String label) {
          // This full Flutter tree is only the layout reference. Android drops
          // hidden children; its projected observations are exercised below.
          expect(detailLabels(), entirePage);
          final start = section == null ? 0 : entirePage.indexOf(section) + 1;
          final next = section == null ? 0 : headings.indexOf(section) + 1;
          final end = next == headings.length
              ? entirePage.length
              : entirePage.indexOf(headings[next]);
          expect(
            entirePage.sublist(start, end).where((value) => value == label),
            hasLength(1),
          );
          expect(
            entirePage.where(
              (value) => value.split('\n').first == label.split('\n').first,
            ),
            hasLength(1),
          );
        }

        Future<void> expectRow(
          String? section,
          String role,
          String value, [
          String? address,
        ]) async {
          final row = find.byWidgetPredicate(
            (widget) => widget is DetailRow && widget.label == role,
          );
          await tester.ensureVisible(row);
          final node = tester.getSemantics(row);
          expect(
            node.label,
            [
              role,
              value,
              if (address != null) ScreenCopy.fullAddress(address),
            ].join('\n'),
          );
          // Android receives this entire merged row, not independent facts.
          expect(node.childrenCount, 0);
          expectInSection(section, node.label);
        }

        await expectRow(
          null,
          'Signing with',
          'Camera fixture vault\nVault ID A B C D',
        );
        await expectRow(null, 'Network', 'Zcash testnet');
        await tester.ensureVisible(find.byType(ReviewPoolFlow));
        final poolNodes = find.bySemanticsLabel('Ironwood');
        expect(poolNodes, findsNWidgets(2));
        final from = tester.getSemantics(poolNodes.at(0));
        final arrow = tester.getSemantics(find.bySemanticsLabel('To'));
        final to = tester.getSemantics(poolNodes.at(1));
        // Direction is positional: the two labels are distinct siblings around
        // the arrow, on the same visual line, even at phone width.
        expect(from.parent, same(arrow.parent));
        expect(to.parent, same(arrow.parent));
        final siblings = <int>[];
        from.parent!.visitChildren((node) {
          siblings.add(node.id);
          return true;
        });
        expectInSection('Pools', 'To');
        final poolStart = entirePage.indexOf('Pools');
        final poolEnd = entirePage.indexOf('Inputs');
        expect(
          entirePage.sublist(poolStart + 1, poolEnd),
          containsAllInOrder(['Ironwood', 'To', 'Ironwood']),
        );
        final index = siblings.indexOf(arrow.id);
        expect(siblings.sublist(index - 1, index + 2), [
          from.id,
          arrow.id,
          to.id,
        ]);
        final fromRect = tester.getRect(poolNodes.at(0));
        final arrowRect = tester.getRect(find.bySemanticsLabel('To'));
        final toRect = tester.getRect(poolNodes.at(1));
        expect(fromRect.right, lessThanOrEqualTo(arrowRect.left));
        expect(arrowRect.right, lessThanOrEqualTo(toRect.left));
        expect(
          fromRect.overlaps(
            Rect.fromLTRB(
              fromRect.left,
              arrowRect.top,
              toRect.right,
              arrowRect.bottom,
            ),
          ),
          isTrue,
        );
        expect(
          toRect.overlaps(
            Rect.fromLTRB(
              fromRect.left,
              arrowRect.top,
              toRect.right,
              arrowRect.bottom,
            ),
          ),
          isTrue,
        );
        await expectRow('Inputs', '1 note · Ironwood', formatZat(1000000));
        await expectRow(
          'Outputs',
          'To ${compactReviewAddress(recipient.address)}',
          formatZat(recipient.amountZat),
          recipient.address,
        );
        await expectRow(
          'Outputs',
          'Change',
          formatZat(change.amountZat),
          change.address,
        );
        await expectRow('Outputs', 'Fee', formatZat(review.feeZat));
        await expectRow(
          'Expiry',
          'Expires at block',
          formatBlockHeight(review.expiryHeight),
        );
        final back = find.text('Back to review');
        await tester.ensureVisible(back);
        await tester.tap(back);
        await tester.pumpAndSettle();
        expect(find.byType(PaymentDetailsScreen), findsNothing);
        expect(find.text('Review payment'), findsOneWidget);
      } finally {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
        semantics.dispose();
      }
    },
  );
}
