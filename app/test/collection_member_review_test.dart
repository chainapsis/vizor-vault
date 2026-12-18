import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';

import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/review/review_format.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/features/signing/review/review_inline_warnings.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart';
import 'package:vizor_vault/features/signing/review/payment_details_screen.dart';

import 'support/independent_adapter_fixtures.dart';
import 'support/design_capture.dart';
import 'support/product_review_harness.dart';
import 'support/sapling_payment_display_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/spend_review_fixtures.dart';
import 'support/vault_semantic_finders.dart';

class _Camera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

Map<String, dynamic> _review(String scenario) {
  Object? native(Object? value) {
    if (value is List && value.isNotEmpty && value.every((b) => b is int)) {
      return value
          .cast<int>()
          .map((b) => b.toRadixString(16).padLeft(2, '0'))
          .join();
    }
    if (value is List) return value.map(native).toList();
    if (value is Map) {
      return {
        for (final e in value.entries)
          switch (e.key) {
            'receiver' => 'receiver_hex',
            'memo' => 'memo_hex',
            final k => k,
          }: native(e.value),
      };
    }
    return value;
  }

  return {
    for (final e in spendReviewFields(scenario).entries) e.key: native(e.value),
    'scope': {'kind': 'single'},
    'review_hash':
        firstPaymentMember('ordinary-send-review.json')['review_hash'],
  };
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );
  const fold = (
    name: 'fold',
    size: Size(864, 800),
    textScale: 1.0,
    brightness: Brightness.light,
  );
  const hinge = Rect.fromLTWH(420, 0, 24, 800);
  for (final viewport in [
    ...captureViewports.where(
      (v) => v.textScale == 1 || v.brightness == Brightness.dark,
    ),
    fold,
  ]) {
    for (final scenario in [
      'batch-shielded',
      'multi-recipient',
      'batch-transparent',
      'batch-mixed',
      'batch-internal',
    ]) {
      testWidgets('collection member flow $scenario ${viewport.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, viewport, safeArea: viewport != fold);
        if (viewport == fold) {
          tester.view.displayFeatures = const [
            ui.DisplayFeature(
              bounds: hinge,
              type: ui.DisplayFeatureType.hinge,
              state: ui.DisplayFeatureState.postureHalfOpened,
            ),
          ];
          addTearDown(tester.view.resetDisplayFeatures);
        }
        final batch = scenario != 'multi-recipient';
        final internal = scenario == 'batch-internal';
        final mixed = internal || scenario == 'batch-mixed';
        final mixedReview = switch (scenario) {
          'batch-internal' => mixedBatchForDisplay(
            signingRoundReviewFixture(
              sharedSpendFixtureHandle,
              _review('ordinary'),
            ),
            signingRoundReviewFixture(
              sharedSpendFixtureHandle,
              _review('migration-orchard'),
            ),
          ),
          'batch-mixed' => mixedBatchForDisplay(
            saplingCollectionForDisplay(batch: false),
            publicSaplingPaymentReview('owned-transparent'),
          ),
          _ => null,
        };
        late RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          review: _review(switch (scenario) {
            'batch-transparent' => 'transparent-output',
            'batch-shielded' => 'ordinary',
            _ when viewport == fold => 'fidelity-distinct-mixed-recipients',
            _ => 'three-mixed-recipients',
          }),
          canonicalRound: true,
          roundReviewBuilder: (id) {
            if (mixedReview != null) {
              return {
                ...mixedReview,
                'operation_id': id,
                'review_binding': sharedSpendFixtureHandle,
              };
            }
            final source = service.defaultRoundReview(id);
            if (!batch) return source;
            final result =
                jsonDecode(
                      jsonEncode(
                        repeatIndependentRoundMembers(source, count: 2),
                      ),
                    )
                    as Map<String, dynamic>;
            final content = result['content'] as Map;
            content['fee_above_standard'] = true;
            content['change_index_unusual'] = true;
            for (final (index, member)
                in (content['members'] as List).indexed) {
              member['review']['fee_above_standard'] = index == 0;
              // The raw spend flag and terminal member flag deliberately differ.
              member['review']['change_index_unusual'] = index == 0;
              member['change_index_unusual'] = index == 1;
            }
            return result;
          },
        )..installChannel();
        final controller = SharedRequestController(
          service,
          camera: _Camera(),
          waitForHiddenFrame: () async {},
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          if (controller.hasOwner) await controller.close(terminal: true);
          controller.dispose();
          await service.dispose();
        });
        await controller.start();
        service.emitScanReady(controller.operationId!);
        await tester.pump();
        await tester.pump();
        final boundary = GlobalKey();
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(viewport.brightness),
              home: SharedRequestScreen(
                controller: controller,
                walletName: 'Vault 1',
                onExit: () async {},
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(
          controller.review,
          isA<SharedRoundReviewReady>(),
          reason: '${controller.phase} ${controller.message}',
        );
        final frozen = controller.review! as SharedRoundReviewReady;
        final round = frozen.review;
        expect(
          find.text(batch ? 'Review 2 transactions' : ScreenCopy.reviewPayment),
          findsOneWidget,
        );
        expect(
          find.text(
            mixed
                ? 'To other recipients'
                : batch
                ? 'in 2 separate transactions'
                : 'to 3 recipients',
          ),
          findsOneWidget,
        );
        expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
        Future<void> shot(String state) async {
          // The phone capture helper expects a full-window Scaffold.
          if (viewport == fold) {
            expect(tester.takeException(), isNull);
            return;
          }
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: '$scenario-$state',
            viewport: viewport,
            primaryControls: [
              state == 'summary'
                  ? 'Slide to sign'
                  : state.contains('details')
                  ? 'Back to review'
                  : 'Back to summary',
            ],
            evidence: const {
              'actualControllerFlow': true,
              'syntheticOnly': true,
              'nativeAdmissionExecuted': false,
            },
          );
        }

        expect(
          find.text(ScreenCopy.transactionDetailsContents),
          findsOneWidget,
        );
        await shot('summary');
        if (mixed) {
          final rows = tester.widgetList<NavRow>(find.byType(NavRow)).toList();
          expect(rows, hasLength(2));
          expect(rows.first.title, 'Transaction 1');
          expect(rows.last.title, 'Transaction 2 · To this vault');
          expect(rows.first.trailing, formatZat(internal ? 200000 : 1970000));
          expect(rows.last.trailing, formatZat(internal ? 990000 : 1985000));
          if (!internal) {
            expect(rows.first.subtitle, 'Fee 0.0003 · 3 recipients');
          }
          expect(
            rows.last.subtitle,
            startsWith(internal ? 'Fee 0.0001 · ' : 'Fee 0.00015 · '),
          );
          expect(
            tester.widget<AmountHero>(find.byType(AmountHero)).amount,
            formatReviewZecAmount(round.externalOutgoingZat),
          );
          expect(find.byType(PayeeCard), findsNothing);
          if (internal) {
            final details = vaultControl(
              VaultSemanticIds.reviewTransactionDetails,
            );
            await tester.ensureVisible(details);
            await tester.pumpAndSettle();
            await tester.tap(details);
            await tester.pumpAndSettle();
            expect(find.text('To this vault'), findsOneWidget);
            expect(find.byType(SlideToApprove), findsNothing);
            await tester.tap(find.text('Back to summary'));
            await tester.pumpAndSettle();
          }
        }
        final outputs =
            round.members.first.review.review.paymentDestinations.toList();
        final count = batch ? round.members.length : outputs.length;
        for (var index = 0; index < count; index++) {
          final spend = round.members[batch ? index : 0].review.review;
          final amount =
              !batch
                  ? outputs[index].amountZat
                  : internal && index == 1
                  ? 990000
                  : spend.externalPaymentZat;
          final row = vaultControl(VaultSemanticIds.reviewOutputSummary(index));
          await tester.ensureVisible(row);
          await tester.pumpAndSettle();
          await tester.tap(row);
          await tester.pumpAndSettle();
          final title = find.text(
            '${batch ? 'Transaction' : 'Recipient'} ${index + 1} of $count',
          );
          expect(title, findsOneWidget);
          expect(find.byType(SlideToApprove), findsNothing);
          expect(
            tester.widget<AmountHero>(find.byType(AmountHero)).amount,
            formatReviewZecAmount(amount),
          );
          if (viewport == fold) {
            final back = vaultControl(VaultSemanticIds.actionBack);
            final summary = find.text('Back to summary');
            expect(back.hitTestable(), findsOneWidget);
            expect(summary.hitTestable(), findsOneWidget);
            for (final part in [
              back,
              title,
              find.byType(AmountHero),
              if (!mixed) ...[
                find.byType(PayeeCard),
                find.byType(ReviewMessageRow),
              ],
              summary,
            ]) {
              expect(tester.getRect(part).right, lessThanOrEqualTo(hinge.left));
            }
            if (!batch) {
              expect(
                tester.widget<PayeeCard>(find.byType(PayeeCard)).address,
                outputs[index].address,
              );
              expect(
                tester
                    .widget<ReviewMessageRow>(find.byType(ReviewMessageRow))
                    .value,
                [
                  'Studio deposit',
                  'Invoice 2041',
                  ScreenCopy.noTransparentMemo,
                ][index],
              );
            }
          }
          expect(
            find.text(ScreenCopy.transactionDetailsContents),
            batch ? findsOneWidget : findsNothing,
          );
          await shot('item-${index + 1}-top');
          if (batch) {
            final member = round.members[index];
            if (mixed) {
              final intent = tester.widget<SigningIntentReview>(
                find.byType(SigningIntentReview),
              );
              expect(
                intent.action,
                index == 0 ? ScreenCopy.youSend : ScreenCopy.youMove,
              );
              if (!internal && index == 0) {
                expect(
                  tester
                      .widgetList<PayeeCard>(find.byType(PayeeCard))
                      .map((c) => c.address),
                  spend.paymentDestinations.map((o) => o.address),
                );
              }
              if (!internal && index == 1) {
                expect(
                  find.text(ScreenCopy.verifiedThisAccount),
                  findsOneWidget,
                );
              }
            }
            expect(
              tester
                  .widget<SigningIntentReview>(find.byType(SigningIntentReview))
                  .review,
              same(spend),
            );
            expect(
              tester
                  .widget<DetailRow>(find.widgetWithText(DetailRow, 'Tx fee'))
                  .value,
              formatZat(spend.feeZat),
            );
            expect(
              tester
                  .widget<DetailRow>(
                    find.widgetWithText(DetailRow, 'Total leaving'),
                  )
                  .value,
              formatZat(spend.externalDebitZat),
            );
            expect(
              find.byType(NetworkFeeWarning),
              spend.feeAboveStandard ? findsOneWidget : findsNothing,
            );
            expect(
              find.byType(ChangeIndexUnusualWarning),
              member.changeIndexUnusual ? findsOneWidget : findsNothing,
            );
            final details = vaultControl(
              VaultSemanticIds.reviewTransactionDetails,
            );
            await tester.ensureVisible(details);
            await tester.pumpAndSettle();
            if (viewport == fold) {
              expect(details.hitTestable(), findsOneWidget);
              expect(
                tester.getRect(details).right,
                lessThanOrEqualTo(hinge.left),
              );
            }
            await shot('item-${index + 1}-end');
            await tester.tap(details);
            await tester.pumpAndSettle();
            expect(
              tester
                  .widget<PaymentDetailsScreen>(
                    find.byType(PaymentDetailsScreen),
                  )
                  .review,
              same(spend),
            );
            if (mixed && index == 1) {
              expect(find.text('To this vault'), findsOneWidget);
            }
            expect(find.byType(NetworkFeeWarning), findsNothing);
            expect(find.byType(ChangeIndexUnusualWarning), findsNothing);
            expect(find.byType(SlideToApprove), findsNothing);
            await shot('item-${index + 1}-details');
            await tester.tap(find.text('Back to review'));
            await tester.pumpAndSettle();
            expect(
              find.text('Transaction ${index + 1} of $count'),
              findsOneWidget,
            );
          }
          await tester.tap(
            viewport == fold && index == 1
                ? vaultControl(VaultSemanticIds.actionBack)
                : find.text('Back to summary'),
          );
          await tester.pumpAndSettle();
          expect(controller.review, same(frozen));
          expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
          expect(service.approvals, isEmpty);
        }
        if (scenario == 'batch-transparent' && viewport.name == '390-light') {
          final row = vaultControl(VaultSemanticIds.reviewOutputSummary(0));
          await tester.ensureVisible(row);
          await tester.pumpAndSettle();
          await tester.tap(row);
          await tester.pumpAndSettle();
          final details = vaultControl(
            VaultSemanticIds.reviewTransactionDetails,
          );
          await tester.ensureVisible(details);
          await tester.pumpAndSettle();
          await tester.tap(details);
          await tester.pumpAndSettle();
          controller.onLifecycle(AppLifecycleState.inactive);
          await tester.pumpAndSettle();
          expect(find.byType(PaymentDetailsScreen), findsNothing);
          expect(find.text('Transaction 1 of 2'), findsNothing);
          expect(service.approvals, isEmpty);
        }
      });
    }
  }

  testWidgets(
    'forty-member summary precedes all transaction rows and keeps every row',
    (tester) async {
      tester.view
        ..physicalSize = const Size(390, 5000)
        ..devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final fixture = RecordingSharedSpendService(canonicalRound: true);
      addTearDown(fixture.dispose);
      final source = repeatIndependentRoundMembers(
        fixture.defaultRoundReview('ab' * 32),
        count: 40,
      );
      final (:round, controller: _, service: _) = await pumpProductReview(
        tester,
        source,
      );
      expect(round.memberCount, 40);
      expect(round.members, hasLength(40));
      expect(
        find.byKey(const ValueKey('review-action-amount')),
        findsOneWidget,
      );
      final caption = find.text('in 40 separate transactions');
      expect(caption, findsOneWidget);
      final summaryBottom = tester.getRect(caption).bottom;
      final rows = find.byType(NavRow);
      expect(rows, findsNWidgets(40));
      expect(summaryBottom, lessThanOrEqualTo(tester.getRect(rows.first).top));
      double? previousTop;
      for (var index = 0; index < 40; index++) {
        final control = vaultControl(
          VaultSemanticIds.reviewOutputSummary(index),
        );
        expect(control, findsOneWidget, reason: 'row $index');
        final row = find.ancestor(of: control, matching: find.byType(NavRow));
        expect(row, findsOneWidget, reason: 'row $index');
        final nav = tester.widget<NavRow>(row);
        expect(nav.title, 'Transaction ${index + 1}');
        expect(
          nav.trailing,
          formatZat(round.members[index].amounts.destinationZat),
        );
        final top = tester.getTopLeft(row).dy;
        expect(top, greaterThan(summaryBottom));
        if (previousTop != null) {
          expect(top, greaterThan(previousTop));
        }
        previousTop = top;
      }
      expect(tester.takeException(), isNull);
    },
  );
}
