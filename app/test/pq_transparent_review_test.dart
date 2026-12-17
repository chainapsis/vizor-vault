import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/note.dart';
import 'package:vizor_vault/core/design/widgets/review_parts.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/features/scanning/native/camera_permission_client.dart';
import 'package:vizor_vault/features/signing/review/pq_transparent_details_screen.dart';
import 'package:vizor_vault/features/signing/review/pq_transparent_review.dart';
import 'package:vizor_vault/features/signing/review/review_exposure.dart';
import 'package:vizor_vault/features/signing/review/review_route.dart';
import 'package:vizor_vault/features/signing/screens/shared_request_screen.dart';
import 'package:vizor_vault/features/signing/state/request_phase.dart';
import 'package:vizor_vault/features/signing/state/shared_request_controller.dart';

import 'support/design_capture.dart';
import 'support/independent_adapter_fixtures.dart';
import 'support/shared_spend_fixture_service.dart';

const _payee = 'tmBsTi2xWTjUdEXnuTceL7fecEQKeWaPDJd';
// The length of a real post-quantum testnet address, with invented characters.
final _change = 'tutest1${'q0z9x8w7y6' * 9}qp';
// The length of a real shielded testnet address, with invented characters.
final _shielded = 'utest1${'q0z9x8w7y6' * 10}qpzr';
const _fee = 265000;
const _sent = 500000;
const _returned = 735000;

final _corpus = independentAdapterCorpus('pq-review.json');
final _captures = {
  for (final family
      in (_corpus['families'] as List).cast<Map<String, dynamic>>())
    family['family'] as String: (
      binding: family['binding_proof']['review_binding'] as String,
      review:
          (family['cases'] as List).singleWhere(
                (entry) => entry['id'] == 'valid',
              )['review']
              as Map<String, dynamic>,
    ),
};

Map<String, dynamic> _output(
  String kind,
  String address,
  int amount, {
  String role = 'recipient',
  bool headline = true,
}) => {
  'kind': kind,
  'address': address,
  'amount_zat': amount,
  'role': role,
  'headline': headline,
};

Map<String, dynamic> _changeOutput() => _output(
  'pq_transparent',
  _change,
  _returned,
  role: 'own_address_payment',
  headline: true,
);

Map<String, dynamic> _transparentReturn() => _output(
  'transparent_change',
  _payee,
  _returned,
  role: 'verified_return',
  headline: false,
);

/// Start with the Rust carrier and supply explicit facts for each widget case.
Map<String, dynamic> _review({
  String action = 'send',
  String inputKind = 'pq_transparent',
  int headline = _sent + _returned,
  int recipients = 2,
  int kept = 0,
  int leaving = _sent + _returned + _fee,
  List<Map<String, dynamic>>? outputs,
  bool feeAboveStandard = false,
  bool changeIndexUnusual = false,
}) {
  final source = _captures['send']!.review;
  return {
    ...source,
    'content': {
      ...source['content'] as Map<String, dynamic>,
      'action': action,
      'input_kind': inputKind,
      'input_zat': kept + leaving,
      'headline_zat': headline,
      'recipient_count': recipients,
      'fee_zat': _fee,
      'fee_above_standard': feeAboveStandard,
      'change_index_unusual': changeIndexUnusual,
      'total_leaving_zat': leaving,
      'kept_zat': kept,
      'outputs':
          outputs ?? [_output('transparent', _payee, _sent), _changeOutput()],
    },
  };
}

Map<String, dynamic> _twoRecipients() => _review(
  headline: 2 * _sent + _returned,
  recipients: 3,
  leaving: 2 * _sent + _returned + _fee,
  outputs: [
    _output('transparent', _payee, _sent),
    _output('pq_transparent', _change, _sent),
    _changeOutput(),
  ],
);

Map<String, dynamic> _moveIn({bool changeIndexUnusual = false}) => _review(
  changeIndexUnusual: changeIndexUnusual,
  action: 'move_in',
  inputKind: 'transparent',
  headline: _returned,
  recipients: 1,
  kept: _sent,
  leaving: _returned + _fee,
  outputs: [
    _output(
      'transparent_change',
      _payee,
      _sent,
      role: 'verified_return',
      headline: false,
    ),
    _output('pq_transparent', _change, _returned, role: 'own_address_payment'),
  ],
);

Map<String, dynamic> _moveOut({bool changeIndexUnusual = false}) => _review(
  action: 'send',
  headline: _returned,
  recipients: 1,
  kept: _sent,
  leaving: _returned + _fee,
  changeIndexUnusual: changeIndexUnusual,
  outputs: [
    _output(
      'transparent_change',
      _payee,
      _sent,
      role: 'verified_return',
      headline: false,
    ),
    _changeOutput(),
  ],
);

Map<String, dynamic> _shielding() => _review(
  action: 'send',
  headline: _returned,
  recipients: 1,
  kept: _sent,
  leaving: _returned + _fee,
  outputs: [
    _changeOutput(),
    _output(
      'shielded',
      _shielded,
      _sent,
      role: 'verified_return',
      headline: false,
    ),
  ],
);

Map<String, dynamic> _moveWithin() => _review(
  action: 'send',
  headline: _sent + _returned,
  recipients: 2,
  kept: 0,
  leaving: _sent + _returned + _fee,
  outputs: [
    _output('pq_transparent', _change, _sent, role: 'own_address_payment'),
    _output('pq_transparent', _change, _returned, role: 'own_address_payment'),
  ],
);

NativeSigningRoundReview _parse(
  Map<String, dynamic> source, {
  String family = 'send',
}) => NativeSigningRoundReview.fromNative(
  source,
  expectedBinding: _captures[family]!.binding,
);

final class _AllowedCamera implements CameraPermissionClient {
  @override
  Future<bool> requestPermission() async => true;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('an own Quantum-Safe payment beside a shielded recipient is neither '
      'transparent nor a recipient in the exposure note', () {
    final review = _parse(
      _review(
        outputs: [
          _output('shielded_payment', 'utest1${'s0h1e2l3d4' * 9}qp', _sent),
          _changeOutput(),
        ],
      ),
    ).pqTransparent!;
    // Still public on chain: disclosed as this vault's, never as a recipient.
    expect(
      quantumExposure(review),
      ScreenCopy.shieldedRecipientPublicOwnOutputDetail,
    );
    final alone = _parse(
      _review(
        recipients: 1,
        outputs: [
          _output('shielded_payment', 'utest1${'s0h1e2l3d4' * 9}qp', _sent),
        ],
      ),
    ).pqTransparent!;
    expect(
      quantumExposure(alone),
      ScreenCopy.shieldedRecipientPublicSourceDetail,
    );
  });

  test('every review Rust shows parses as its own kind of request', () {
    expect(_corpus['schema'], 'vault.pq-review-adapter-contract.v1');
    expect(
      _captures.keys,
      unorderedEquals([
        'send',
        'move_in',
        'move_out',
        'shielding',
        'transparent_send',
        'transparent_mixed_send',
      ]),
    );
    for (final MapEntry(:key, :value) in _captures.entries) {
      expect(value.review['purpose'], 'pq_transparent', reason: key);
      final review = _parse(value.review, family: key);
      final request = review.pqTransparent!;
      expect(
        review.purpose,
        NativeSigningRoundPurpose.pqTransparent,
        reason: key,
      );
      final expected = {
        'send': (PqReviewAction.send, 1450000, 0, 1500000),
        'move_in': (PqReviewAction.moveIn, 2485000, 500000, 2500000),
        'move_out': (PqReviewAction.moveOut, 1450000, 1450000, 50000),
        'shielding': (PqReviewAction.shielding, 1440000, 1440000, 60000),
        // Transparent coins paying another wallet's Quantum-Safe address are
        // a send; everything but the fee is sent, and the fee leaves too.
        'transparent_send': (PqReviewAction.send, 2990000, 0, 3000000),
        'transparent_mixed_send': (PqReviewAction.send, 2985000, 0, 3000000),
      }[key]!;
      expect(
        (
          request.action,
          request.headlineZat,
          request.keptZat,
          review.totalLeavingZat,
        ),
        expected,
        reason: key,
      );
      expect(review.content, same(request));
      expect(review.isPayment, isFalse);
      expect(review.isVoting, isFalse);
      expect(review.network, SpendNetwork.testnet);
      expect(
        request.inputKind,
        const {
              'move_in',
              'transparent_send',
              'transparent_mixed_send',
            }.contains(key)
            ? PqInputKind.transparent
            : PqInputKind.quantumSafe,
      );
      expect(
        request.recipientCount,
        const {'send': 2, 'move_in': 1, 'transparent_send': 1}[key] ??
            (key == 'transparent_mixed_send' ? 2 : 0),
      );
    }
  });

  test('PQ decodes the Rust facts without inferring them from outputs', () {
    final source = _review();
    final content = source['content'] as Map<String, dynamic>;
    // Individually well-typed but inconsistent synthetic facts cannot be
    // produced by Rust. This boundary only decodes them.
    content.addAll({
      'action': 'shielding',
      'input_kind': 'transparent',
      'headline_zat': 10,
      'total_leaving_zat': 11,
      'kept_zat': 12,
      'input_zat': 13,
      'recipient_count': 3,
      'change_index_unusual': true,
    });
    content['outputs'][0]['role'] = 'own_address_payment';
    content['outputs'][0]['headline'] = false;
    final request = _parse(source).pqTransparent!;
    expect(request.action, PqReviewAction.shielding);
    expect(request.inputKind, PqInputKind.transparent);
    expect(request.headlineZat, 10);
    expect(request.totalLeavingZat, 11);
    expect(request.keptZat, 12);
    expect(request.inputZat, 13);
    expect(request.recipientCount, 3);
    expect(request.changeIndexUnusual, isTrue);
    expect(request.outputs.first.role, PqOutputRole.ownAddressPayment);
    expect(request.outputs.first.headline, isFalse);
  });

  test(
    'PQ keeps closed fields, types, resource bounds and the carrier binding',
    () {
      expect(_parse(_review()).pqTransparent, isNotNull);
      final changes = <String, void Function(Map<String, dynamic>)>{
        'unknown network': (v) => v['network'] = 'regtest',
        'account': (v) => v['account_commitment'] = 'ab',
        'unknown input': (v) => v['input_kind'] = 'other',
        'unknown action': (v) => v['action'] = 'other',
        'extra field': (v) => v['members'] = [],
        'missing field': (v) => v.remove('expiry_height'),
        'no expiry': (v) => v['expiry_height'] = 0,
        'oversized expiry': (v) => v['expiry_height'] = 0x100000000,
        'no outputs': (v) => v['outputs'] = <Object>[],
        'too many outputs': (v) =>
            v['outputs'] = List.filled(17, v['outputs'][0]),
        'too many recipients': (v) => v['recipient_count'] = 17,
        'invalid change flag': (v) => v['change_index_unusual'] = 0,
        'invalid fee flag': (v) => v['fee_above_standard'] = 'false',
        'zero output': (v) => v['outputs'][0]['amount_zat'] = 0,
        'extra output key': (v) =>
            v['outputs'][0]['own_address_payment'] = false,
        'unknown output': (v) => v['outputs'][0]['kind'] = 'other',
        'unknown role': (v) => v['outputs'][0]['role'] = 'other',
        'invalid headline flag': (v) => v['outputs'][0]['headline'] = 1,
        'unprintable address': (v) => v['outputs'][0]['address'] = 'tm bad',
        'oversized address': (v) => v['outputs'][0]['address'] = 'a' * 129,
        for (final key in [
          'input_zat',
          'headline_zat',
          'kept_zat',
          'fee_zat',
          'total_leaving_zat',
        ])
          key: (v) => v[key] = 2100000000000001,
      };
      for (final MapEntry(:key, :value) in changes.entries) {
        final source = _review();
        value(source['content'] as Map<String, dynamic>);
        expect(() => _parse(source), throwsFormatException, reason: key);
      }
      for (final change in [
        {'purpose': 'payment'},
        {'network': 'mainnet'},
        {'account_commitment': '00' * 32},
        {'roundCount': 2},
        {'final_round': false},
        {'first_ordinal': 1},
        {'end_ordinal': 2},
        {'review_binding': '00' * 32},
      ]) {
        expect(
          () => _parse({..._review(), ...change}),
          throwsFormatException,
          reason: change.keys.single,
        );
      }
    },
  );

  Future<void> pumpReview(
    WidgetTester tester,
    Map<String, dynamic> source, {
    String family = 'send',
    double scale = 1.0,
    VoidCallback? onOpenDetails,
  }) async {
    configureCaptureViewport(tester, (
      name: 'narrow',
      size: const Size(320, 740),
      textScale: scale,
      brightness: Brightness.light,
    ), safeArea: true);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: Scaffold(
          body: SingleChildScrollView(
            child: PqTransparentReview(
              review: _parse(source, family: family).pqTransparent!,
              onOpenDetails: onOpenDetails,
            ),
          ),
        ),
      ),
    );
    expect(tester.takeException(), isNull);
  }

  List<(String, String, String?, bool)> cards(WidgetTester tester) => [
    for (final card in tester.widgetList<PayeeCard>(find.byType(PayeeCard)))
      (card.address, card.kind, card.amount?.label, card.quantumSafe),
  ];

  DetailRow row(WidgetTester tester, String label) => tester
      .widgetList<DetailRow>(find.byType(DetailRow))
      .singleWhere((row) => row.label == label);

  ReviewActionAmount headline(WidgetTester tester) =>
      tester.widget<ReviewActionAmount>(find.byType(ReviewActionAmount));

  testWidgets('a scope-zero own-key output is shown as a payment and leaves', (
    tester,
  ) async {
    final source = _review(
      headline: _sent + _returned,
      recipients: 2,
      kept: 0,
      leaving: _sent + _returned + _fee,
      outputs: [
        _output('transparent', _payee, _sent),
        _output(
          'pq_transparent',
          _change,
          _returned,
          role: 'own_address_payment',
        ),
      ],
    );
    await pumpReview(tester, source);
    expect(find.text('Payment to your own address'), findsOneWidget);
    expect(row(tester, 'Total leaving').value, startsWith('0.015 '));
    expect(find.textContaining('change address'), findsNothing);
    expect(find.text('Back to Quantum-Safe funds'), findsNothing);
  });

  for (final (name, verb, amount, total, first) in [
    ('payment', ScreenCopy.youSend, 1450000, '0.015', 0),
    ('move_in', ScreenCopy.youMove, 2485000, '0.025', 1),
    ('move_out', ScreenCopy.youMove, 1450000, '0.0005', 0),
    ('shielding', ScreenCopy.youShield, 1440000, '0.0006', 0),
  ]) {
    testWidgets(
      'the Rust $name review shows the bound amount and destination',
      (tester) async {
        final family = name == 'payment' ? 'send' : name;
        final source = _captures[family]!.review;
        await pumpReview(tester, source, family: family);
        expect(headline(tester).action, verb);
        expect(headline(tester).amountZat, amount);
        expect(row(tester, 'Total leaving').value, startsWith('$total '));
        final outputs = source['content']['outputs'] as List;
        expect(cards(tester), hasLength(outputs.length));
        expect(cards(tester).first.$1, outputs[first]['address']);
        expect(
          cards(tester).first.$3,
          outputs.where((o) => o['headline'] == true).length == 1
              ? isNull
              : isNotNull,
        );
      },
    );
  }

  for (final family in ['transparent_send', 'transparent_mixed_send']) {
    for (final scale in [1.0, 2.0]) {
      testWidgets(
        'the Rust $family review shows the external Quantum-Safe payment '
        'as sent at $scale',
        (tester) async {
          final source = _captures[family]!.review;
          final content = source['content'] as Map<String, dynamic>;
          final outputs = (content['outputs'] as List)
              .cast<Map<String, dynamic>>();
          final external = outputs.singleWhere((o) => o['role'] == 'recipient');
          expect(external['kind'], 'pq_transparent');
          expect(content['total_leaving_zat'], 3000000);
          expect(
            content['total_leaving_zat'],
            (content['headline_zat'] as int) + (content['fee_zat'] as int),
          );
          await pumpReview(tester, source, family: family, scale: scale);
          expect(headline(tester).action, ScreenCopy.youSend);
          expect(headline(tester).amountZat, content['headline_zat']);
          expect(row(tester, 'Total leaving').value, startsWith('0.03 '));
          final shown = cards(tester);
          expect(shown, hasLength(outputs.length));
          // The full address, labeled by its kind, never as our own.
          final card = shown.singleWhere((c) => c.$1 == external['address']);
          expect(card.$1, hasLength((external['address'] as String).length));
          expect(card.$2, ScreenCopy.quantumSafeAddress);
          expect(card.$4, isTrue);
          if (family == 'transparent_mixed_send') {
            expect(card.$3, ScreenCopy.toRecipient);
            expect(
              shown.where((c) => c.$2 == ScreenCopy.paymentToOwnAddress),
              hasLength(1),
            );
            expect(
              find.text(ScreenCopy.quantumSafeOwnPaymentCheckedAtSigning),
              findsOneWidget,
            );
            final amount = tester
                .widgetList<PayeeCard>(find.byType(PayeeCard))
                .singleWhere((c) => c.address == external['address'])
                .amount!;
            expect(amount.value, startsWith('0.005 '));
          } else {
            // One headline output: the amount is the headline.
            expect(card.$3, isNull);
            expect(find.text(ScreenCopy.paymentToOwnAddress), findsNothing);
            expect(
              find.text(ScreenCopy.quantumSafeOwnPaymentCheckedAtSigning),
              findsNothing,
            );
          }
          expect(find.text(ScreenCopy.quantumSafeFundsPaymentNote), findsOne);
        },
      );
    }
  }

  testWidgets(
    'PQ review and details follow both frozen networks across mirror drift',
    (tester) async {
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger = tester.binding.defaultBinaryMessenger;
      Future<void> select(int network) async {
        messenger.setMockMethodCallHandler(channel, (call) async {
          expect(call.method, 'networkState');
          return {
            'version': 1,
            'network': network,
            'epoch': signerNetworkState.epoch + 1,
          };
        });
        await verifyNativeSignerNetwork();
        messenger.setMockMethodCallHandler(channel, null);
      }

      final previous = signerNetworkState.network;
      addTearDown(() => select(previous));
      await select(1);
      // A stale process mirror must not relabel the already verified testnet facts.
      final testnet = _review();
      await pumpReview(tester, testnet);
      expect(row(tester, 'Tx fee').value, '0.00265 TAZ');
      expect(
        row(tester, ScreenCopy.networkLabel).value,
        ScreenCopy.zcashTestnet,
      );
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: PqTransparentDetailsScreen(
            review: _parse(testnet).pqTransparent!,
            walletName: 'Public vault',
            onBack: () {},
          ),
        ),
      );
      expect(row(tester, 'Fee').value, '0.00265 TAZ');
      await select(2);
      final source = _review();
      source['network'] = 'mainnet';
      source['content']['network'] = 'mainnet';
      await pumpReview(tester, source);
      expect(find.text(ScreenCopy.networkLabel), findsNothing);
      expect(find.text(ScreenCopy.zcashTestnet), findsNothing);
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: PqTransparentDetailsScreen(
            review: _parse(source).pqTransparent!,
            walletName: 'Public vault',
            onBack: () {},
          ),
        ),
      );
      expect(
        row(tester, ScreenCopy.networkLabel).value,
        ScreenCopy.zcashMainnet,
      );
      expect(row(tester, 'Fee').value, '0.00265 ZEC');
      expect(find.text(ScreenCopy.zcashTestnet), findsNothing);
    },
  );

  for (final (name, source, kinds) in [
    (
      'payment',
      _review(),
      [ScreenCopy.transparentAddress, ScreenCopy.quantumSafeAddress],
    ),
    (
      'return',
      _moveOut(),
      [ScreenCopy.transparentYours, ScreenCopy.quantumSafeAddress],
    ),
    (
      'shielding',
      _shielding(),
      [ScreenCopy.quantumSafeAddress, ScreenCopy.shieldedYours],
    ),
  ]) {
    testWidgets('PQ details keep each $name output address and kind at 200%', (
      tester,
    ) async {
      configureCaptureViewport(tester, (
        name: 'narrow',
        size: const Size(320, 740),
        textScale: 2.0,
        brightness: Brightness.light,
      ), safeArea: true);
      final review = _parse(source).pqTransparent!;
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: PqTransparentDetailsScreen(
            review: review,
            walletName: 'Public vault',
            onBack: () {},
          ),
        ),
      );
      final addresses = find.byType(AddressBlock);
      expect(addresses, findsNWidgets(kinds.length));
      for (final (index, output) in review.outputs.indexed) {
        final address = addresses.at(index);
        expect(tester.widget<AddressBlock>(address).address, output.address);
        final fact = find.ancestor(
          of: address,
          matching: find.byType(DetailRow),
        );
        expect(
          find.descendant(of: fact, matching: find.text(kinds[index])),
          findsOne,
        );
        await tester.ensureVisible(fact);
        await tester.pumpAndSettle();
        final label = tester.getSemantics(fact).label;
        expect(label, contains(ScreenCopy.fullAddress(output.address)));
        expect(label, contains(kinds[index]));
      }
      expect(tester.takeException(), isNull);
    });
  }

  testWidgets('Transaction details names the vault and the network', (
    tester,
  ) async {
    var opened = 0;
    await pumpReview(tester, _review(), onOpenDetails: () => opened++);
    final link = find.text(ScreenCopy.transactionDetails);
    await tester.ensureVisible(link);
    await tester.tap(link);
    expect(opened, 1);

    var backs = 0;
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: PqTransparentDetailsScreen(
          review: _parse(_review()).pqTransparent!,
          walletName: 'Public vault',
          onBack: () => backs++,
        ),
      ),
    );
    expect(tester.takeException(), isNull);
    expect(find.text(ScreenCopy.signingWith), findsOne);
    expect(find.text('Public vault'), findsOne);
    expect(row(tester, ScreenCopy.networkLabel).value, ScreenCopy.zcashTestnet);
    expect(
      row(tester, 'Inputs · ${ScreenCopy.quantumSafeFunds}').value,
      startsWith('0.015 '),
    );
    expect(row(tester, ScreenCopy.toRecipient).value, startsWith('0.005 '));
    expect(
      row(tester, ScreenCopy.paymentToOwnAddress).value,
      startsWith('0.00735 '),
    );
    expect(row(tester, 'Fee').value, startsWith('0.00265 '));
    expect(row(tester, 'Expires at block').value, '5,000,100');
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: PqTransparentDetailsScreen(
          review: _parse(_moveIn()).pqTransparent!,
          walletName: 'Public vault',
          onBack: () => backs++,
        ),
      ),
    );
    // A move-in puts coins into Quantum-Safe funds; nothing comes back to it.
    expect(find.text('Inputs · ${ScreenCopy.transparent}'), findsOne);
    expect(find.text(ScreenCopy.paymentToOwnAddress), findsOne);
    expect(find.text(ScreenCopy.toOwnAddress), findsNothing);
    final back = find.text('Back to review');
    await tester.ensureVisible(back);
    await tester.tap(back);
    expect(backs, 1);
  });

  testWidgets('a payment leads with its recipient and amount', (tester) async {
    await pumpReview(tester, _review(feeAboveStandard: true));
    expect(headline(tester).action, ScreenCopy.youSend);
    expect(headline(tester).amountZat, _sent + _returned);
    expect(row(tester, ScreenCopy.networkLabel).value, ScreenCopy.zcashTestnet);
    expect(find.text(ScreenCopy.zcashTestnet), findsOne);
    expect(
      tester.getBottomLeft(find.text(ScreenCopy.networkLabel)).dy,
      lessThan(tester.getTopLeft(find.text('Tx fee')).dy),
    );
    expect(
      find.widgetWithText(Note, ScreenCopy.quantumSafeFundsPaymentNote),
      findsOne,
    );
    // Both payments contribute to the headline, so each card shows its amount.
    expect(cards(tester), [
      (_payee, ScreenCopy.transparentAddress, ScreenCopy.toRecipient, false),
      (_change, ScreenCopy.paymentToOwnAddress, ScreenCopy.toOwnAddress, true),
    ]);
    expect(row(tester, ScreenCopy.toOwnAddress).value, startsWith('0.00735 '));
    expect(row(tester, 'Tx fee').value, startsWith('0.00265 '));
    expect(find.byType(NetworkFeeWarning), findsOne);
    expect(row(tester, 'Total leaving').value, startsWith('0.015 '));
    expect(row(tester, 'Expires at block').value, '5,000,100');
    expect(find.textContaining('Experimental'), findsNothing);
    expect(
      find.text(ScreenCopy.quantumSafeOwnPaymentCheckedAtSigning),
      findsOne,
    );
  });

  for (final scale in [1.0, 2.0]) {
    testWidgets('a move-in leads with Quantum-Safe funds at $scale', (
      tester,
    ) async {
      await pumpReview(tester, _moveIn(changeIndexUnusual: true), scale: scale);
      expect(find.text(ScreenCopy.changeIndexUnusualWarning), findsOneWidget);
      expect(headline(tester).action, ScreenCopy.youMove);
      expect(headline(tester).amountZat, _returned);
      expect(find.text(ScreenCopy.quantumSafeFundsMoveInNote), findsOne);
      expect(cards(tester), [
        (_change, ScreenCopy.paymentToOwnAddress, null, true),
        (_payee, ScreenCopy.transparentYours, ScreenCopy.backToYou, false),
      ]);
      expect(row(tester, 'Total leaving').value, startsWith('0.01 '));
      expect(
        find.text(ScreenCopy.quantumSafeOwnPaymentCheckedAtSigning),
        findsOne,
      );
    });

    testWidgets(
      'an own PQ payment beside a transparent return leads at $scale',
      (tester) async {
        await pumpReview(
          tester,
          _moveOut(changeIndexUnusual: true),
          scale: scale,
        );
        expect(headline(tester).action, ScreenCopy.youSend);
        expect(headline(tester).amountZat, _returned);
        expect(find.text(ScreenCopy.quantumSafeFundsPaymentNote), findsOne);
        expect(cards(tester), [
          (_change, ScreenCopy.paymentToOwnAddress, null, true),
          (_payee, ScreenCopy.transparentYours, ScreenCopy.backToYou, false),
        ]);
        expect(find.text(ScreenCopy.changeIndexUnusualWarning), findsOne);
        expect(row(tester, 'Total leaving').value, startsWith('0.01 '));
      },
    );

    testWidgets('an own PQ payment beside a shielded return leads at $scale', (
      tester,
    ) async {
      await pumpReview(tester, _shielding(), scale: scale);
      expect(headline(tester).action, ScreenCopy.youSend);
      expect(headline(tester).amountZat, _returned);
      expect(find.text(ScreenCopy.quantumSafeFundsPaymentNote), findsOne);
      expect(cards(tester), [
        (_change, ScreenCopy.paymentToOwnAddress, null, true),
        (_shielded, ScreenCopy.shieldedYours, ScreenCopy.backToYou, false),
      ]);
      expect(find.text(ScreenCopy.changeIndexUnusualWarning), findsNothing);
      expect(row(tester, 'Total leaving').value, startsWith('0.01 '));
    });
  }

  testWidgets('a payment of two recipients gives each its amount', (
    tester,
  ) async {
    await pumpReview(tester, _twoRecipients());
    expect(headline(tester).amountZat, _sent * 2 + _returned);
    expect(cards(tester), [
      (_payee, ScreenCopy.transparentAddress, ScreenCopy.toRecipient, false),
      (_change, ScreenCopy.quantumSafeAddress, ScreenCopy.toRecipient, true),
      (_change, ScreenCopy.paymentToOwnAddress, ScreenCopy.toOwnAddress, true),
    ]);
  });

  testWidgets('payments to own external keys are sends to own addresses', (
    tester,
  ) async {
    await pumpReview(tester, _moveWithin());
    expect(headline(tester).action, ScreenCopy.youSend);
    expect(find.text(ScreenCopy.quantumSafeFundsPaymentNote), findsOne);
    expect(cards(tester), [
      (_change, ScreenCopy.paymentToOwnAddress, ScreenCopy.toOwnAddress, true),
      (_change, ScreenCopy.paymentToOwnAddress, ScreenCopy.toOwnAddress, true),
    ]);
    expect(find.text(ScreenCopy.toRecipient), findsNothing);
  });

  testWidgets('an external Quantum-Safe recipient gets no ownership note', (
    tester,
  ) async {
    await pumpReview(
      tester,
      _review(
        outputs: [
          _output('pq_transparent', _change, _sent),
          _transparentReturn(),
        ],
      ),
    );
    expect(
      find.text(ScreenCopy.quantumSafeOwnPaymentCheckedAtSigning),
      findsNothing,
    );
    expect(
      find.text(ScreenCopy.quantumSafeOwnPaymentCheckedAtSigning),
      findsNothing,
    );
    await pumpReview(
      tester,
      _review(
        outputs: [_output('pq_transparent', _change, _sent), _changeOutput()],
      ),
    );
    expect(
      find.text(ScreenCopy.quantumSafeOwnPaymentCheckedAtSigning),
      findsOne,
    );
  });

  testWidgets('without a Quantum-Safe output there is no signing note', (
    tester,
  ) async {
    await pumpReview(
      tester,
      _review(
        outputs: [_output('transparent', _payee, _sent), _transparentReturn()],
      ),
    );
    expect(
      find.text(ScreenCopy.quantumSafeOwnPaymentCheckedAtSigning),
      findsNothing,
    );
  });

  testWidgets('signing names how many recipients it pays', (tester) async {
    final signing = Completer<void>();
    late final RecordingSharedSpendService service;
    service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => {
        ..._twoRecipients(),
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
    expect(
      find.text(ScreenCopy.approvingPayment('0.01735', 3)),
      findsOneWidget,
    );
    signing.complete();
    await frames();
    await approving;
    await tester.pumpWidget(const SizedBox.shrink());
  });

  final requests = <String, (Map<String, dynamic> Function(), String)>{
    'a payment': (_review, ScreenCopy.sendFromQuantumSafeFunds),
    // Its change leaves Quantum-Safe funds, but it still pays someone else.
    'a payment with transparent change': (
      () => _review(
        outputs: [_output('transparent', _payee, _sent), _transparentReturn()],
      ),
      ScreenCopy.sendFromQuantumSafeFunds,
    ),
    'a move-in': (_moveIn, ScreenCopy.moveToQuantumSafeFunds),
    'a move inside Quantum-Safe funds': (
      _moveWithin,
      ScreenCopy.sendFromQuantumSafeFunds,
    ),
    'an own payment beside a transparent return': (
      _moveOut,
      ScreenCopy.sendFromQuantumSafeFunds,
    ),
    'an own payment beside shielding': (
      _shielding,
      ScreenCopy.sendFromQuantumSafeFunds,
    ),
  };
  for (final (name, scale) in [
    for (final name in requests.keys)
      for (final scale in [1.0, 2.0]) (name, scale),
  ]) {
    final (source, title) = requests[name]!;
    testWidgets('the request screen reviews and approves $name at $scale', (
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
          ...source(),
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
      expect(find.text(title), findsOneWidget);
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
      for (final reviewNote in [
        ScreenCopy.quantumSafeFundsPaymentNote,
        ScreenCopy.quantumSafeFundsShieldNote,
        ScreenCopy.quantumSafeFundsMoveInNote,
        ScreenCopy.quantumSafeFundsMoveOutNote,
        'Sapling activity',
        ' public',
      ]) {
        expect(find.textContaining(reviewNote), findsNothing);
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  // A transparent-funded send spends no Quantum-Safe funds; its title says so.
  for (final family in ['transparent_send', 'transparent_mixed_send']) {
    testWidgets('the request screen titles the Rust $family review by its '
        'transparent funds', (tester) async {
      final source = _captures[family]!.review;
      expect(source['content']['input_kind'], 'transparent');
      expect(source['content']['action'], 'send');
      final service = RecordingSharedSpendService(
        canonicalRound: true,
        roundReviewBuilder: (id) => {
          ...source,
          'operation_id': id,
          'review_binding': sharedSpendFixtureHandle,
        },
      )..installChannel();
      final network = source['network'] == 'mainnet'
          ? SpendNetwork.mainnet
          : SpendNetwork.testnet;
      final controller = SharedRequestController(
        service,
        expectedNetwork: network,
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
      expect(find.text(ScreenCopy.sendFromTransparentFunds), findsOneWidget);
      expect(find.text(ScreenCopy.sendFromQuantumSafeFunds), findsNothing);
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }

  testWidgets('an Android finish refused for an unowned key shows its cause', (
    tester,
  ) async {
    // After admission Android's credential reply is closed to
    // vault_unavailable, and the round then closes. Only the coded error
    // event, sent before the round closes, names the cause.
    final service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => {
        ..._review(),
        'operation_id': id,
        'review_binding': sharedSpendFixtureHandle,
      },
    );
    service.onFinish = (id, _) async {
      service.emitError(id, 'pq_transparent_not_owned');
      service.emitRevoked(id);
      await Future<void>.value();
      throw const NativeFailure('vault_unavailable');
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
    unawaited(controller.approve());
    await frames();
    expect(controller.response, isNull);
    expect(
      controller.message,
      SharedRequestController.quantumStorageNotOwnedMessage,
    );
  });

  testWidgets('a Quantum-Safe address the seed does not own ends the request', (
    tester,
  ) async {
    final service = RecordingSharedSpendService(
      canonicalRound: true,
      roundReviewBuilder: (id) => {
        ..._review(),
        'operation_id': id,
        'review_binding': sharedSpendFixtureHandle,
      },
    );
    service.onFinish = (_, _) async =>
        throw const NativeFailure('pq_transparent_not_owned');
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
    unawaited(controller.approve());
    await frames();
    expect(
      controller.message,
      SharedRequestController.quantumStorageNotOwnedMessage,
    );
    expect(controller.response, isNull);
    expect(find.text(ScreenCopy.quantumSafeAddressNotOwnedTitle), findsOne);
    expect(
      find.text('Nothing was signed. Create a new request in Vizor Wallet.'),
      findsOne,
    );
    // Signing again cannot help: the wallet has to prepare a new request.
    expect(find.text(ScreenCopy.tryAgain), findsNothing);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
