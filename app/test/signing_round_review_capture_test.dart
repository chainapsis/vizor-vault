import 'dart:convert';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/core/review/review_format.dart' show formatZat;
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/design/widgets/vault_identity.dart';
import 'package:vizor_vault/features/signing/review/review_presentation.dart';
import 'package:vizor_vault/features/signing/review/signing_intent_review.dart'
    show ReviewMessageRow;
import 'package:vizor_vault/core/design/widgets/vault_components.dart'
    show VaultChunkedValue;
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/core/qr/widgets/qr_frame_player.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/spend_review_fixtures.dart';

final class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

final class _PresentationEffects implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

// Public display fixture only. Both transactions keep coherent native-shaped
// review facts, with different recipient, amount and memo in the second member.
Map<String, dynamic> _distinctPaymentBatch(Map<String, dynamic> original) {
  final result = repeatIndependentRoundMembers(original, count: 2);
  final content = result['content'] as Map<String, dynamic>;
  final secondMember = (content['members'] as List)[1] as Map<String, dynamic>;
  final second =
      jsonDecode(jsonEncode(secondMember['review'])) as Map<String, dynamic>;
  secondMember['review'] = second;
  final outputs = (second['outputs'] as List).cast<Map<String, dynamic>>();
  final recipient = outputs.singleWhere(
    (output) => output['role'] == 'external_payment',
  );
  final change = outputs.singleWhere(
    (output) => output['role'] == 'owned_internal',
  );
  final alternative = publicAlternateShieldedRecipient();
  const delta = 23000;
  final memo = utf8.encode('Second invoice');
  recipient
    ..['address'] = alternative.address
    ..['receiver_hex'] = alternative.receiverHex
    ..['amount_zat'] = (recipient['amount_zat'] as int) + delta
    ..['memo_kind'] = 'text'
    ..['memo_hex'] =
        memo.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join() +
        ('00' * (512 - memo.length));
  change['amount_zat'] = (change['amount_zat'] as int) - delta;
  second['external_payment_zat'] =
      (second['external_payment_zat'] as int) + delta;
  second['external_debit_zat'] = (second['external_debit_zat'] as int) + delta;
  for (final pool in second['pool_balances'] as List) {
    final amountChange =
        (pool['pool'] == recipient['pool'] ? delta : 0) -
        (pool['pool'] == change['pool'] ? delta : 0);
    pool['output_zat'] = (pool['output_zat'] as int) + amountChange;
    pool['net_zat'] = (pool['net_zat'] as int) - amountChange;
  }
  for (final pool in content['pools'] as List) {
    if (pool['pool'] == change['pool']) {
      pool['owned_output_zat'] = (pool['owned_output_zat'] as int) - delta;
      pool['net_zat'] = (int.parse(pool['net_zat'] as String) + delta)
          .toString();
    }
    if (pool['pool'] == recipient['pool']) {
      pool['external_output_zat'] =
          (pool['external_output_zat'] as int) + delta;
    }
  }
  content['total_leaving_zat'] = (content['total_leaving_zat'] as int) + delta;
  return result;
}

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  setUp(
    () => binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed),
  );

  for (final viewport in captureViewports) {
    for (final scenario in const [
      'payment-single',
      'payment-batch',
      'payment-forty',
      'shielding',
      'voting',
    ]) {
      testWidgets('capture signing round $scenario at ${viewport.name}', (
        tester,
      ) async {
        late final RecordingSharedSpendService service;
        service = RecordingSharedSpendService(
          canonicalRound: true,
          roundReviewBuilder: switch (scenario) {
            'payment-single' => null,
            'payment-batch' => (id) => _distinctPaymentBatch(
              service.defaultRoundReview(id),
            ),
            'payment-forty' => (id) => repeatIndependentRoundMembers(
              service.defaultRoundReview(id),
              count: 40,
            ),
            'voting' => (id) => service.votingRoundReview(id),
            'shielding' => (id) => shieldingRoundForDisplay(
              service.defaultRoundReview(id),
            ),
            _ => throw StateError('unknown capture scenario'),
          },
        )..installChannel();
        final publicQr = jsonDecode(
          File('../fixtures/native-vault/response-display.json')
              .readAsStringSync(),
        ) as Map<String, dynamic>;
        service.presentationFrame = Map<String, dynamic>.from(
          (publicQr['frames'] as List).single as Map,
        );
        final controller = SharedRequestController(
          service,
          expectedNetwork: SpendNetwork.testnet,
          waitForHiddenFrame: () async {},
          camera: _AllowedCamera(),
        );
        final boundaryKey = GlobalKey();
        configureCaptureViewport(tester, viewport, safeArea: true);

        await controller.start();
        service.emitScanReady(controller.operationId!);
        await tester.pump();
        await tester.pump();
        expect(controller.phase, RequestPhase.reviewing);
        await tester.pumpWidget(
          RepaintBoundary(
            key: boundaryKey,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(Brightness.light),
              darkTheme: buildAppTheme(Brightness.dark),
              themeMode: ThemeMode.system,
              home: VaultIdentityScope(
                name: 'Selected vault',
                shortId: scenario == 'voting' ? 'A3B6 9B12' : null,
                child: SharedRequestScreen(
                  controller: controller,
                  accountName: AccountDisplayName.defaultAccount0,
                  walletName: 'Wrong fallback',
                  presentationService: _PresentationEffects(),
                  onExit: () async {},
                ),
              ),
            ),
          ),
        );
        await tester.pump();
        final link = find.byType(DetailsLink);
        final details = tester.widget<DetailsLink>(link);
        expect(
          details.label,
          scenario == 'voting'
              ? ScreenCopy.delegationDetails
              : ScreenCopy.transactionDetails,
        );
        expect(
          find.text(ScreenCopy.transactionDetailsContents),
          scenario == 'voting' ? findsNothing : findsOneWidget,
        );
        expect(tester.getSize(link).height, greaterThanOrEqualTo(44));
        if (scenario == 'voting') {
          expect(find.text('Signing with'), findsNothing);
          final account = tester.widget<DetailRow>(
            find.byWidgetPredicate(
              (widget) => widget is DetailRow && widget.label == 'Account',
            ),
          );
          final accountContent = find.byWidget(account.valueContent!);
          expect(
            find.descendant(
              of: accountContent,
              matching: find.text('Wrong fallback'),
            ),
            findsNothing,
          );
          final name = tester.widget<Text>(
            find.descendant(
              of: accountContent,
              matching: find.text('Selected vault'),
            ),
          );
          final networkText = tester.widget<Text>(
            find.text(ScreenCopy.zcashTestnet),
          );
          expect(name.style, networkText.style);
          expect(account.crossAxisAlignment, WrapCrossAlignment.center);
          expect(
            find.descendant(
              of: accountContent,
              matching: find.text('Selected vault'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: accountContent,
              matching: find.text('A3B6 9B12'),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: accountContent,
              matching: find.byType(VaultIdentityValue),
            ),
            findsOneWidget,
          );
          expect(find.text('Hidden vault'), findsNothing);
          final network = tester.widget<DetailRow>(
            find.byWidgetPredicate(
              (widget) => widget is DetailRow && widget.label == 'Network',
            ),
          );
          expect(network.value, 'Zcash testnet');
          expect(find.byType(AddressBlock), findsOneWidget);
          expect(find.text('No funds are sent'), findsOneWidget);
          expect(find.text('Zcash testnet'), findsOneWidget);
        }

        if (scenario == 'shielding') {
          expect(find.text('Shield funds'), findsOneWidget);
          expect(find.text('Mixed'), findsOneWidget);
          expect(find.text('Ironwood'), findsOneWidget);
          expect(
            find.byKey(const ValueKey('review-pool-direction')),
            findsOneWidget,
          );
          expect(find.text('Selected vault'), findsOneWidget);
          expect(find.text('Wrong fallback'), findsNothing);
        }
        await captureDesignSurface(
          tester,
          boundaryKey: boundaryKey,
          scenario: switch (scenario) {
            'payment-single' => 'signing-round-single-ordinary',
            'payment-batch' => 'signing-round-two-member',
            'payment-forty' => 'signing-round-forty-member',
            'shielding' => 'special-review-R1',
            _ => 'signing-round-voting-delegation',
          },
          viewport: viewport,
          primaryControls: [
            tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
            'Cancel request',
          ],
          evidence: {
            'renderPath': 'SharedRequestScreen canonical round review',
            'fixture': '../fixtures/app/spend_v2_review.json',
            'memberCount':
                scenario == 'payment-single' || scenario == 'shielding'
                ? 1
                : scenario == 'payment-forty'
                ? 40
                : 2,
            'purpose': scenario == 'voting' ? 'voting_delegation' : 'payment',
            'nativeAuthenticationExecuted': false,
            'physicalDeviceTested': false,
            'capturePosition': 'initial viewport',
          },
        );
        if (scenario == 'payment-batch') {
          final selected = controller.review! as SharedRoundReviewReady;
          final payments = selected.review.members
              .map((member) => member.review.review.payments.single)
              .toList();
          expect(
            payments.map((output) => output.address).toSet(),
            hasLength(2),
          );
          expect(
            payments.map((output) => output.amountZat).toSet(),
            hasLength(2),
          );
          expect(
            payments.map((output) => output.memo?.decodedText).toSet(),
            hasLength(2),
          );
          final dock = tester.getRect(find.byType(SlideToApprove));
          for (var index = 0; index < 2; index++) {
            final row = vaultControl(
              VaultSemanticIds.reviewOutputSummary(index),
            );
            await tester.ensureVisible(row);
            await tester.pumpAndSettle();
            expect(row.hitTestable(), findsOneWidget);
            final expected = payments[index];
            final summary = tester.widget<NavRow>(
              find.ancestor(of: row, matching: find.byType(NavRow)),
            );
            expect(
              summary.subtitle,
              contains(compactReviewAddress(expected.address)),
            );
            expect(summary.trailing, formatZat(expected.amountZat));
            await tester.tap(row);
            await tester.pumpAndSettle();
            final address = vaultControl(
              VaultSemanticIds.reviewOutputAddress(0),
            );
            expect(address, findsOneWidget);
            final full = tester.widget<VaultChunkedValue>(
              find.descendant(
                of: address,
                matching: find.byType(VaultChunkedValue),
              ),
            );
            expect(full.value, expected.address);
            expect(full.style?.fontSize, 17);
            expect(
              find.text('Transaction ${index + 1} of 2').hitTestable(),
              findsOneWidget,
            );
            final amount = find.byType(AmountHero);
            expect(amount.hitTestable(), findsOneWidget);
            expect(
              tester.widget<AmountHero>(amount).amount,
              formatReviewZecAmount(expected.amountZat),
            );
            await tester.ensureVisible(find.text(ScreenCopy.to));
            await tester.pumpAndSettle();
            expect(find.text(ScreenCopy.to).hitTestable(), findsOneWidget);
            expect(find.text(ScreenCopy.shieldedAddress), findsOneWidget);
            final memo = find.byWidgetPredicate(
              (widget) =>
                  widget is ReviewMessageRow &&
                  widget.value ==
                      (expected.memo?.decodedText ?? ScreenCopy.intentNone),
            );
            expect(memo, findsOneWidget);
            expect(find.byType(SlideToApprove), findsNothing);
            await captureDesignSurface(
              tester,
              boundaryKey: boundaryKey,
              scenario: 'signing-round-transaction-${index + 1}',
              viewport: viewport,
              primaryControls: const ['Back to summary'],
              evidence: {
                'memberOrdinal': index,
                'renderPath': 'SharedRequestScreen active round drill-down',
                'syntheticOnly': true,
              },
            );
            await tester.tap(find.text('Back to summary'));
            await tester.pumpAndSettle();
            expect(controller.review, same(selected));
            expect(tester.getRect(find.byType(SlideToApprove)), dock);
            expect(service.approvalBindings, isEmpty);
          }
        }
        final target = vaultControl(
          scenario == 'voting'
              ? VaultSemanticIds.reviewDelegationDetails
              : VaultSemanticIds.reviewTransactionDetails,
        );
        await tester.scrollUntilVisible(
          target,
          280,
          scrollable: find.byType(Scrollable).first,
        );
        await tester.pumpAndSettle();
        expect(find.byType(SlideToApprove).hitTestable(), findsOneWidget);
        await captureDesignSurface(
          tester,
          boundaryKey: boundaryKey,
          scenario: 'signing-round-$scenario-bottom',
          viewport: viewport,
          primaryControls: [
            tester.widget<SlideToApprove>(find.byType(SlideToApprove)).label,
            'Cancel request',
          ],
          evidence: {
            'renderPath': 'SharedRequestScreen canonical round review',
            'capturePosition': 'decision facts',
            'syntheticOnly': true,
          },
        );
        if (scenario == 'payment-forty' || scenario == 'payment-batch') {
          final details = vaultControl(
            VaultSemanticIds.reviewTransactionDetails,
          );
          await tester.ensureVisible(details);
          await tester.pumpAndSettle();
          if (scenario == 'payment-batch') {
            await tester.tap(details);
            await tester.pumpAndSettle();
          }
          await captureDesignSurface(
            tester,
            boundaryKey: boundaryKey,
            scenario: 'signing-round-$scenario-details',
            viewport: viewport,
            primaryControls: scenario == 'payment-batch'
                ? const ['Back to summary']
                : const ['Cancel request'],
            evidence: {
              'syntheticOnly': true,
              'capturePosition': scenario == 'payment-batch'
                  ? 'transaction mechanics page'
                  : 'end of the open recipient list',
            },
          );
          if (scenario == 'payment-batch') {
            await tester.tap(find.text('Back to summary'));
            await tester.pumpAndSettle();
          }
        }
        final semantics = tester.ensureSemantics();
        tester.semantics.tap(
          vaultSemanticsControl(VaultSemanticIds.reviewApprove),
        );
        await tester.pumpAndSettle();
        expect(controller.phase, RequestPhase.responded);
        expect(service.approvalBindings, hasLength(1));
        expect(
          find.byWidgetPredicate(
            (widget) =>
                widget is CustomPaint && widget.painter is QrMatrixPainter,
          ),
          findsOneWidget,
        );
        await captureDesignSurface(
          tester,
          boundaryKey: boundaryKey,
          scenario: 'signing-round-$scenario-response',
          viewport: viewport,
          primaryControls: const ['Done'],
          evidence: const {
            'renderPath': 'SharedRequestScreen canonical round response',
            'qrIllustration': 'repeated frozen public ordinary QR; not a generated round response',
            'nativeAuthenticationExecuted': false,
          },
        );
        semantics.dispose();
        await tester.pumpWidget(const SizedBox.shrink());
        var closed = false;
        final closing = controller.close().whenComplete(() => closed = true);
        for (var frame = 0; frame < 20 && !closed; frame++) {
          await tester.pump(const Duration(milliseconds: 1));
        }
        expect(closed, isTrue);
        await closing;
        controller.dispose();
        await service.dispose();
      });
    }
  }
}
