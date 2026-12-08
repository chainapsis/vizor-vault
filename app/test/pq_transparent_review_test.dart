import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/review/pq_transparent_review.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/design_capture.dart';
import 'support/shared_spend_fixture_service.dart';

const _payee = 'tmBsTi2xWTjUdEXnuTceL7fecEQKeWaPDJd';
// The length of a real post-quantum testnet address, with invented characters.
final _change = 'tutest1${'q0z9x8w7y6' * 9}qp';
const _fee = 265000;
const _sent = 500000;
const _returned = 735000;

Map<String, dynamic> _output(
  String kind,
  String address,
  int amount, {
  bool claimed = false,
}) => {
  'kind': kind,
  'address': address,
  'amount_zat': amount,
  'claimed_change': claimed,
};

/// The JSON that Rust's post-quantum projection writes.
Map<String, dynamic> _review({
  List<Map<String, dynamic>>? outputs,
  bool feeAboveStandard = false,
}) {
  final shown =
      outputs ??
      [
        _output('transparent', _payee, _sent),
        _output('pq_transparent', _change, _returned, claimed: true),
      ];
  int sum(bool claimed) => shown
      .where((output) => output['claimed_change'] == claimed)
      .fold(0, (total, output) => total + (output['amount_zat'] as int));
  final leaving = sum(false) + _fee;
  return {
    'schema_version': 2,
    'profile': 'signing_round_v1',
    'purpose': 'payment',
    'operation_id': '51' * 32,
    'manifest_digest': '52' * 32,
    'round_index': 0,
    'roundCount': 1,
    'first_ordinal': 0,
    'end_ordinal': 1,
    'expected_prefix_digest': null,
    'projected_prefix_digest': '52' * 32,
    'final_round': true,
    'review_binding': '53' * 32,
    'projected_response_geometry': {
      'canonical_bytes': 7890,
      'fragment_count': 20,
      'max_qr_side': null,
      'qr_payload_bytes': null,
    },
    'content': {
      'fee_zat': _fee,
      'fee_above_standard': feeAboveStandard,
      'change_index_unusual': false,
      'total_leaving_zat': leaving,
      'pools': [
        {
          'pool': 'transparent',
          'input_zat': leaving + sum(true),
          'owned_output_zat': sum(true),
          'external_output_zat': sum(false),
          'net_zat': '$leaving',
        },
      ],
      'verified_intermediates': <Object>[],
      'members': [
        {
          'global_ordinal': 0,
          'change_index_unusual': false,
          'review': {
            'schema_version': 3,
            'kind': 'pq_transparent',
            'network': 'testnet',
            'account_commitment': '54' * 32,
            'expiry_height': 5000100,
            'input_zat': leaving + sum(true),
            'fee_zat': _fee,
            'fee_above_standard': feeAboveStandard,
            'change_index_unusual': false,
            'inputs': <Object>[],
            'opaque_zero_outputs': <Object>[],
            'outputs': shown,
          },
        },
      ],
    },
  };
}

NativeSigningRoundReview _parse(Map<String, dynamic> source) =>
    NativeSigningRoundReview.fromNative(source, expectedBinding: '53' * 32);

Map<String, dynamic> _member(Map<String, dynamic> source) =>
    source['content']['members'][0]['review'] as Map<String, dynamic>;

final class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a post-quantum member is its own kind of review', () {
    final review = _parse(_review());
    final payment = review.pqTransparent!;
    expect(review.purpose, NativeSigningRoundPurpose.pqTransparent);
    expect(review.isPayment, isFalse);
    expect(review.isVoting, isFalse);
    expect(review.finalRound, isTrue);
    expect(review.network, SpendNetwork.testnet);
    expect(review.totalLeavingZat, _sent + _fee);
    expect(payment.amountZat, _sent);
    expect(payment.isMove, isFalse);
    expect(payment.expiryHeight, 5000100);
    expect(
      payment.outputs.map((output) => (output.address, output.claimedChange)),
      [(_payee, false), (_change, true)],
    );
  });

  test('paying only claimed outputs is a move of their total', () {
    final payment = _parse(
      _review(
        outputs: [
          _output('pq_transparent', _change, _returned, claimed: true),
          _output('pq_transparent', _change, _sent, claimed: true),
        ],
      ),
    ).pqTransparent!;
    expect(payment.isMove, isTrue);
    expect(payment.amountZat, _returned + _sent);
    expect(payment.totalLeavingZat, _fee);
  });

  test('anything the native projection would not write is refused', () {
    final changes = <String, void Function(Map<String, dynamic>)>{
      'mainnet': (v) => _member(v)['network'] = 'mainnet',
      'another kind': (v) => _member(v)['kind'] = 'other',
      'an unknown field': (v) => _member(v)['extra'] = 1,
      'a missing field': (v) => _member(v).remove('expiry_height'),
      'no expiry': (v) => _member(v)['expiry_height'] = 0,
      'another schema': (v) => _member(v)['schema_version'] = 2,
      'a shielded input': (v) => _member(v)['inputs'] = [<String, Object>{}],
      'no outputs': (v) => _member(v)['outputs'] = <Object>[],
      'a zero output': (v) => _member(v)['outputs'][0]['amount_zat'] = 0,
      'a wrong fee': (v) => _member(v)['fee_zat'] = _fee - 1,
      'a wrong input': (v) => _member(v)['input_zat'] = 1,
      'a wrong total': (v) => v['content']['total_leaving_zat'] = _sent,
      'a wrong pool': (v) => v['content']['pools'][0]['pool'] = 'ironwood',
      'a fee flag that differs': (v) =>
          v['content']['fee_above_standard'] = true,
      'a claim moved into the total': (v) =>
          _member(v)['outputs'][1]['claimed_change'] = false,
      'a transparent claim': (v) {
        _member(v)['outputs'][1]['kind'] = 'transparent';
      },
      'an unprintable address': (v) =>
          _member(v)['outputs'][0]['address'] = 'tm bad',
      'a second round': (v) {
        v['roundCount'] = 2;
        v['final_round'] = false;
      },
      'another binding': (v) => v['review_binding'] = '00' * 32,
    };
    for (final MapEntry(:key, :value) in changes.entries) {
      final source = _review();
      value(source);
      expect(() => _parse(source), throwsFormatException, reason: key);
    }
  });

  testWidgets('every output shows its whole address and its amount', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: PqTransparentReview(
              review: _parse(_review(feeAboveStandard: true)).pqTransparent!,
              walletName: 'Public vault',
            ),
          ),
        ),
      ),
    );
    final cards = tester.widgetList<PayeeCard>(find.byType(PayeeCard)).toList();
    expect(cards.map((card) => (card.address, card.kind)), [
      (_payee, ScreenCopy.transparentAddress),
      (_change, ScreenCopy.thisAccount),
    ]);
    // A claim is not shown as verified: this review cannot verify it.
    expect(find.text(ScreenCopy.verifiedThisAccount), findsNothing);
    DetailRow row(String label) => tester
        .widgetList<DetailRow>(find.byType(DetailRow))
        .singleWhere((row) => row.label == label);
    expect(row(ScreenCopy.toRecipient).value, startsWith('0.005 '));
    expect(row(ScreenCopy.backToYou).value, startsWith('0.00735 '));
    expect(row('Tx fee').value, startsWith('0.00265 '));
    expect(row('Total leaving').value, startsWith('0.00765 '));
    expect(row('Expires at block').value, '5,000,100');
    expect(row(ScreenCopy.networkLabel).value, ScreenCopy.zcashTestnet);
    // Testnet and experimental are said above the amount.
    final mark = find.text('${ScreenCopy.zcashTestnet} · Experimental');
    expect(
      tester.getRect(mark).bottom,
      lessThan(
        tester.getRect(find.byKey(const ValueKey('review-action-amount'))).top,
      ),
    );
    expect(find.text(ScreenCopy.pqTransparentSigningSetting), findsOneWidget);
    expect(find.text(ScreenCopy.publicRecipientCaution), findsOneWidget);
  });

  testWidgets('signing names how many recipients it pays', (tester) async {
    final signing = Completer<void>();
    late final RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => {
        ..._review(
          outputs: [
            _output('transparent', _payee, _sent),
            _output('pq_transparent', _change, _sent),
            _output('pq_transparent', _change, _returned, claimed: true),
          ],
        ),
        'operation_id': id,
        'review_binding': sharedSpendFixtureHandle,
      },
    );
    service.onFinish = (id, binding) async {
      await signing.future;
      return service.response(id, binding);
    };
    service.installChannel();
    final controller = SharedRequestController(
      service,
      expectedNetwork: SpendNetwork.testnet,
      camera: _AllowedCamera(),
      waitForHiddenFrame: () async {},
    );
    addTearDown(() async {
      if (controller.hasOwner) await controller.close(terminal: true);
      controller.dispose();
      await service.dispose();
    });
    Future<void> frames() async {
      for (var i = 0; i < 8; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    await controller.start();
    service.emitScanReady(controller.operationId!);
    await frames();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SharedRequestScreen(controller: controller, onExit: () async {}),
      ),
    );
    await frames();
    final approving = controller.approve();
    await frames();
    expect(find.text(ScreenCopy.approvingPayment('0.01', 2)), findsOneWidget);
    signing.complete();
    await frames();
    await approving;
    await tester.pumpWidget(const SizedBox.shrink());
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('the request screen reviews and approves it at $scale', (
      tester,
    ) async {
      configureCaptureViewport(tester, (
        name: 'narrow',
        size: const Size(320, 740),
        textScale: scale,
        brightness: Brightness.light,
      ), safeArea: true);
      final service = RecordingSharedSpendService(
        canonicalRound: true,
        roundReviewBuilder: (id) => {
          ..._review(),
          'operation_id': id,
          'review_binding': sharedSpendFixtureHandle,
        },
      )..installChannel();
      final controller = SharedRequestController(
        service,
        expectedNetwork: SpendNetwork.testnet,
        camera: _AllowedCamera(),
        waitForHiddenFrame: () async {},
      );
      addTearDown(() async {
        if (controller.hasOwner) await controller.close(terminal: true);
        controller.dispose();
        await service.dispose();
      });
      Future<void> frames() async {
        for (var i = 0; i < 8; i++) {
          await tester.pump(const Duration(milliseconds: 16));
        }
      }

      await controller.start();
      service.emitScanReady(controller.operationId!);
      await frames();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: SharedRequestScreen(
            controller: controller,
            onExit: () async {},
          ),
        ),
      );
      await frames();
      expect(controller.phase, RequestPhase.reviewing);
      expect(find.text(ScreenCopy.reviewPayment), findsOneWidget);
      expect(find.byType(PqTransparentReview), findsOneWidget);
      expect(find.byType(PayeeCard), findsNWidgets(2));
      await tester.scrollUntilVisible(
        find.text('Total leaving'),
        200,
        scrollable: find.byType(Scrollable).first,
      );
      expect(
        find.bySemanticsIdentifier(VaultSemanticIds.reviewTotalDebit),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);

      await controller.approve();
      await frames();
      expect(service.approvals, hasLength(1));
      expect(controller.response, isNotNull);
      expect(find.text(ScreenCopy.responseInstruction), findsOneWidget);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
