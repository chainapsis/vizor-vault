import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/review/spend_review.dart';
import 'package:vizor_vault/core/review/transparent_operation_review.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_components.dart';
import 'package:vizor_vault/features/signing/review/transparent_operation_review_body.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/design_capture.dart';
import 'support/vault_icon_finders.dart';

const _transparentTestnet = 'tmHQF7bVtsvvFHtLjR2SWUAhKQTSbpNozsc';
const _transparentMainnet = 't1dc8cc7ey5v4xfzemhv4tgg3yzj5s3ca4a';
const _texTestnet = 'textest1qszqgpqyqszqgpqyqszqgpqyqszqgpqyeujf00';
const _unifiedTestnet =
    'utest193cp07fx3zftz4vaq6aks7c7n96e70fqmmtwwa2vzjq0xhk5pjx64ezxf29erqq29ayjatenuwdvc6l8a364p8dxprvhkh7vputva6ry';
const _saplingTestnet =
    'ztestsapling15u6f5k0637kx0n8q5lcauxadjl0ey99d35c9c76jf8v8knvyk3h83qx8g7yferxk58emq8fh94';
const _unifiedMainnet =
    'u1essp5mc0hj69x0pwy3akdhxs78vusd79upcx0xslwnqyrzl3n092y85scml6wr5u3mkg63k6yhttjxqmgl6t34xspv3n59kenq4d4ghk';
const _texMainnet = 'tex1qqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqqq';

List<int> _emptyMemo() => [0xf6, ...List<int>.filled(511, 0)];

List<int> _textMemo(String value) {
  final bytes = value.codeUnits;
  return [...bytes, ...List<int>.filled(512 - bytes.length, 0)];
}

Map<String, Object?> _recipient(String kind, String address) => {
  'kind': kind,
  'address': address,
  'memo_kind': kind == 'unified' ? 'empty' : 'none',
  'memo': kind == 'unified' ? _emptyMemo() : null,
};

Map<String, dynamic> _transaction({
  int fee = 1000,
  int expiry = 3000000,
  int transparentInputs = 1,
  int shieldedInputs = 0,
  int temporaryOutput = 0,
  int temporaryInput = 0,
}) => {
  'fee_zat': fee,
  'expiry_height': expiry,
  'transparent_input_count': transparentInputs,
  'shielded_input_count': shieldedInputs,
  'temporary_output_zat': temporaryOutput,
  'temporary_input_zat': temporaryInput,
};

Map<String, dynamic> _payment({
  String network = 'testnet',
  String address = _transparentTestnet,
}) => {
  'schema_version': 1,
  'network': network,
  'account_commitment': List<int>.filled(32, 0x11),
  'presentation_kind': 'payment',
  'amount_zat': 75000,
  'total_fee_zat': 1000,
  'total_debit_zat': 76000,
  'recipient': _recipient('transparent', address),
  'owned_internal_outputs': [
    {'pool': 'transparent', 'amount_zat': 24000},
  ],
  'transaction_count': 1,
  'transactions': [_transaction()],
};

Map<String, dynamic> _linked() => {
  'schema_version': 1,
  'network': 'testnet',
  'account_commitment': List<int>.filled(32, 0x22),
  'presentation_kind': 'linked_payment',
  'amount_zat': 75000,
  'total_fee_zat': 2000,
  'total_debit_zat': 77000,
  'recipient': _recipient('tex', _texTestnet),
  'owned_internal_outputs': [
    {'pool': 'ironwood', 'amount_zat': 23000},
  ],
  'transaction_count': 2,
  'transactions': [
    _transaction(
      transparentInputs: 0,
      shieldedInputs: 1,
      temporaryOutput: 76000,
    ),
    _transaction(temporaryInput: 76000),
  ],
};

Map<String, dynamic> _shielding() => {
  'schema_version': 1,
  'network': 'testnet',
  'account_commitment': List<int>.filled(32, 0x33),
  'presentation_kind': 'shielding',
  'amount_zat': 99000,
  'total_fee_zat': 1000,
  'total_debit_zat': 1000,
  'recipient': null,
  'owned_internal_outputs': [
    {'pool': 'ironwood', 'amount_zat': 99000},
  ],
  'transaction_count': 1,
  'transactions': [_transaction(transparentInputs: 2)],
};

Widget _frame(
  TransparentOperationReview review, {
  Brightness brightness = Brightness.light,
  AccountDisplayName accountName = AccountDisplayName.defaultAccount0,
  GlobalKey? boundary,
}) => MaterialApp(
  theme: buildAppTheme(brightness),
  home: RepaintBoundary(
    key: boundary,
    child: Scaffold(
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: TransparentOperationReviewBody(
          review: review,
          accountName: accountName,
          detailsSemanticsIdentifier: VaultSemanticIds.reviewTransactionDetails,
        ),
      ),
    ),
  ),
);

void main() {
  setUpAll(loadCaptureFonts);
  group('TransparentOperationReview', () {
    test('accepts payment, linked payment and shielding projections', () {
      final payment = TransparentOperationReview.fromNative(_payment());
      final linked = TransparentOperationReview.fromNative(_linked());
      final shielding = TransparentOperationReview.fromNative(_shielding());

      expect(
        payment.presentationKind,
        TransparentOperationPresentation.payment,
      );
      expect(payment.recipient?.kind, SpendAddressKind.transparent);
      expect(
        linked.presentationKind,
        TransparentOperationPresentation.linkedPayment,
      );
      expect(linked.recipient?.kind, SpendAddressKind.tex);
      expect(
        shielding.presentationKind,
        TransparentOperationPresentation.shielding,
      );
      expect(shielding.recipient, isNull);
      expect(shielding.totalDebitZat, shielding.totalFeeZat);
      expect(shielding.accountCommitmentHex, List.filled(32, '33').join());
    });

    test('accepts the mainnet transparent address family', () {
      final review = TransparentOperationReview.fromNative(
        _payment(network: 'mainnet', address: _transparentMainnet),
      );
      expect(review.network, SpendNetwork.mainnet);
    });

    test('accepts a linked payment to an ordinary transparent address', () {
      final operation = _linked();
      operation['recipient'] = _recipient('transparent', _transparentTestnet);

      final review = TransparentOperationReview.fromNative(operation);

      expect(review.recipient?.kind, SpendAddressKind.transparent);
      expect(
        review.presentationKind,
        TransparentOperationPresentation.linkedPayment,
      );
    });

    test('accepts a network-matched unified recipient', () {
      final operation = _payment();
      operation['recipient'] = _recipient('unified', _unifiedTestnet);
      final review = TransparentOperationReview.fromNative(operation);
      expect(review.recipient?.kind, SpendAddressKind.unified);
    });

    test('accepts every mainnet recipient family at its wire length', () {
      for (final (kind, address) in [
        ('transparent', _transparentMainnet),
        ('tex', _texMainnet),
        ('unified', _unifiedMainnet),
      ]) {
        final operation = _payment(
          network: 'mainnet',
          address: _transparentMainnet,
        );
        operation['recipient'] = _recipient(kind, address);
        expect(
          TransparentOperationReview.fromNative(operation).recipient?.kind.name,
          kind,
        );
      }
    });

    test('rejects wrong recipient family lengths before presentation', () {
      for (final (kind, address) in [
        ('transparent', '${_transparentTestnet}q'),
        ('tex', _texTestnet.substring(0, _texTestnet.length - 1)),
        ('unified', _unifiedTestnet.substring(0, 109)),
      ]) {
        final operation = _payment();
        operation['recipient'] = _recipient(kind, address);
        expect(
          () => TransparentOperationReview.fromNative(operation),
          throwsFormatException,
        );
      }
    });

    test('rejects Sapling recipients before presentation', () {
      final operation = _payment();
      operation['recipient'] = {
        'kind': 'sapling',
        'address': _saplingTestnet,
        'memo_kind': 'empty',
        'memo': _emptyMemo(),
      };
      expect(
        () => TransparentOperationReview.fromNative(operation),
        throwsFormatException,
      );
    });

    test('requires a canonical memo contract for every recipient family', () {
      for (final invalid in [
        {
          'kind': 'transparent',
          'address': _transparentTestnet,
          'memo_kind': 'empty',
          'memo': _emptyMemo(),
        },
        {
          'kind': 'unified',
          'address': _unifiedTestnet,
          'memo_kind': 'none',
          'memo': null,
        },
        {
          'kind': 'sapling',
          'address': _saplingTestnet,
          'memo_kind': 'text',
          'memo': _emptyMemo(),
        },
        {
          'kind': 'unified',
          'address': _unifiedTestnet,
          'memo_kind': 'arbitrary',
          'memo': List<int>.filled(511, 0xff),
        },
      ]) {
        final operation = _payment();
        operation['recipient'] = invalid;
        expect(
          () => TransparentOperationReview.fromNative(operation),
          throwsFormatException,
        );
      }
    });

    test(
      'rejects extra fields, wrong address networks and oversized inputs',
      () {
        expect(
          () => TransparentOperationReview.fromNative({
            ..._payment(),
            'extra': 1,
          }),
          throwsFormatException,
        );
        expect(
          () => TransparentOperationReview.fromNative(
            _payment(network: 'mainnet', address: _transparentTestnet),
          ),
          throwsFormatException,
        );
        final tooMany = _payment();
        tooMany['transactions'] = [_transaction(transparentInputs: 65)];
        expect(
          () => TransparentOperationReview.fromNative(tooMany),
          throwsFormatException,
        );
      },
    );

    test('rejects incomplete links and mismatched operation totals', () {
      final wrongLink = _linked();
      wrongLink['transactions'] = [
        _transaction(
          transparentInputs: 0,
          shieldedInputs: 1,
          temporaryOutput: 76000,
        ),
        _transaction(temporaryInput: 75000),
      ];
      expect(
        () => TransparentOperationReview.fromNative(wrongLink),
        throwsFormatException,
      );

      final wrongDebit = _payment();
      wrongDebit['total_debit_zat'] = 75000;
      expect(
        () => TransparentOperationReview.fromNative(wrongDebit),
        throwsFormatException,
      );
    });

    test('enforces the input limit across both linked transactions', () {
      final operation = _linked();
      operation['transactions'] = [
        _transaction(
          transparentInputs: 0,
          shieldedInputs: 32,
          temporaryOutput: 76000,
        ),
        _transaction(
          transparentInputs: 1,
          shieldedInputs: 32,
          temporaryInput: 76000,
        ),
      ];

      expect(
        () => TransparentOperationReview.fromNative(operation),
        throwsFormatException,
      );
    });

    test('rejects shielding presented as a payment or with public change', () {
      final recipient = _shielding();
      recipient['recipient'] = _recipient('transparent', _transparentTestnet);
      expect(
        () => TransparentOperationReview.fromNative(recipient),
        throwsFormatException,
      );

      final publicOutput = _shielding();
      publicOutput['owned_internal_outputs'] = [
        {'pool': 'transparent', 'amount_zat': 99000},
      ];
      expect(
        () => TransparentOperationReview.fromNative(publicOutput),
        throwsFormatException,
      );
    });
  });

  testWidgets('payment mirrors the ordinary send hierarchy', (tester) async {
    final review = TransparentOperationReview.fromNative(_payment());
    await tester.pumpWidget(
      _frame(
        review,
        accountName: AccountDisplayName.fromLocalInput('Main vault'),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('To recipient'), findsNWidgets(2));
    expect(find.text('Transparent'), findsWidgets);
    expect(
      find.byWidgetPredicate(
        (w) => w is VaultChunkedValue && w.value == review.recipient!.address,
      ),
      findsOneWidget,
    );
    expect(find.text('Public recipient'), findsOneWidget);
    expect(find.text('Network fee'), findsOneWidget);
    expect(find.text('Back to you'), findsOneWidget);
    expect(find.text('Total'), findsOneWidget);
    expect(find.text('Payment transaction'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('Transaction details'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
    await tester.pumpAndSettle();
    expect(find.text('Spending from'), findsOneWidget);
    expect(find.text('Payment transaction'), findsOneWidget);
    expect(find.text('Transparent inputs'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('linked mechanics and per-transaction fees stay collapsed', (
    tester,
  ) async {
    final review = TransparentOperationReview.fromNative(_linked());
    await tester.pumpWidget(_frame(review));
    await tester.pumpAndSettle();

    expect(find.text('Transparent'), findsWidgets);
    expect(find.text('Network fee'), findsOneWidget);
    expect(find.text('Two linked transactions'), findsNothing);
    expect(find.text('Temporary output'), findsNothing);
    expect(find.text('Transaction fee'), findsNothing);

    await tester.scrollUntilVisible(
      find.text('Transaction details'),
      240,
      scrollable: find.byType(Scrollable).first,
    );
    await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
    await tester.pumpAndSettle();
    expect(find.text('Two linked transactions'), findsOneWidget);
    expect(find.text('1. Create temporary output'), findsOneWidget);
    expect(find.text('2. Complete payment'), findsOneWidget);
    expect(find.text('Transaction fee'), findsNWidgets(2));
    expect(tester.takeException(), isNull);
  });

  testWidgets('shielded recipient message is presented from verified bytes', (
    tester,
  ) async {
    final operation = _payment();
    operation['recipient'] = {
      ..._recipient('unified', _unifiedTestnet),
      'memo_kind': 'text',
      'memo': _textMemo('For the orchard'),
    };
    await tester.pumpWidget(
      _frame(TransparentOperationReview.fromNative(operation)),
    );
    await tester.pumpAndSettle();

    expect(find.bySemanticsLabel(RegExp('Message, .*')), findsOneWidget);
    expect(find.text('For the orchard'), findsOneWidget);
    expect(find.text('Raw memo bytes'), findsNothing);
    await tester.ensureVisible(
      vaultControl(VaultSemanticIds.reviewTransactionDetails),
    );
    await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
    await tester.pumpAndSettle();
    expect(find.text('Raw memo bytes'), findsNothing);
    final technical = find.byKey(const ValueKey('review-technical-details'));
    await tester.ensureVisible(technical);
    await tester.tap(technical);
    await tester.pumpAndSettle();
    expect(find.text('Raw memo bytes'), findsOneWidget);
    expect(find.text('Public recipient'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('arbitrary memo is identified without decoding it as text', (
    tester,
  ) async {
    final operation = _payment();
    operation['recipient'] = {
      ..._recipient('unified', _unifiedTestnet),
      'memo_kind': 'arbitrary',
      'memo': List<int>.filled(512, 0xff),
    };
    await tester.pumpWidget(
      _frame(TransparentOperationReview.fromNative(operation)),
    );
    await tester.pumpAndSettle();

    expect(find.bySemanticsLabel(RegExp('Message, .*')), findsOneWidget);
    expect(find.text('Binary memo'), findsOneWidget);
    expect(find.text('Raw memo bytes'), findsNothing);
    await tester.ensureVisible(
      vaultControl(VaultSemanticIds.reviewTransactionDetails),
    );
    await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
    await tester.pumpAndSettle();
    expect(find.text('Raw memo bytes'), findsNothing);
    final technical = find.byKey(const ValueKey('review-technical-details'));
    await tester.ensureVisible(technical);
    await tester.tap(technical);
    await tester.pumpAndSettle();
    expect(find.text('Raw memo bytes'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('shielding presents account movement and fee-only debit', (
    tester,
  ) async {
    final review = TransparentOperationReview.fromNative(_shielding());
    await tester.pumpWidget(_frame(review));
    await tester.pumpAndSettle();

    expect(find.text('Public recipient'), findsNothing);
    expect(find.text('Becomes private'), findsOneWidget);
    expect(find.text('Network fee'), findsOneWidget);
    expect(find.text('Total'), findsOneWidget);
    expect(find.text('Back to you'), findsNothing);
    expect(findVaultIcon(VaultGlyph.arrowOutward), findsNothing);
    expect(
      find.byWidgetPredicate(
        (widget) => widget is VaultAmountText && widget.amount == 1000,
      ),
      findsWidgets,
    );
    await tester.ensureVisible(
      vaultControl(VaultSemanticIds.reviewTransactionDetails),
    );
    await tester.tap(vaultControl(VaultSemanticIds.reviewTransactionDetails));
    await tester.pumpAndSettle();
    expect(find.text('Spending from'), findsOneWidget);
    expect(find.text('Back to you'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  for (final brightness in Brightness.values) {
    testWidgets('holds at 320px and 200% text in ${brightness.name}', (
      tester,
    ) async {
      tester.view.physicalSize = const Size(640, 2400);
      tester.view.devicePixelRatio = 2;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final review = TransparentOperationReview.fromNative(_linked());
      await tester.pumpWidget(
        MediaQuery(
          data: MediaQueryData(
            size: const Size(320, 1200),
            textScaler: const TextScaler.linear(2),
          ),
          child: _frame(review, brightness: brightness),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.text('Transaction details'), findsOneWidget);
      expect(tester.takeException(), isNull);
    });
  }

  for (final viewport in captureViewports) {
    testWidgets('captures transparent linked flow at ${viewport.name}', (
      tester,
    ) async {
      configureCaptureViewport(tester, viewport, safeArea: true);
      final boundary = GlobalKey();
      await tester.pumpWidget(
        _frame(
          TransparentOperationReview.fromNative(_linked()),
          brightness: viewport.brightness,
          boundary: boundary,
        ),
      );
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.text('Total'), findsOneWidget);
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'transparent-linked-verified-flow',
        viewport: viewport,
        primaryControls: const [],
        evidence: const {
          'bodyOnly': true,
          'mechanismCollapsed': true,
          'bodyTotalDebit': false,
        },
      );
    });
  }
}
