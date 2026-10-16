import 'package:seal/data/transparent_operation_review.dart';

const transparentOperationFixtureHandle =
    'dadadadadadadadadadadadadadadadadadadadadadadadadadadadadadada';
const transparentOperationFixtureDigest =
    'dbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdbdb';
const transparentOperationFixtureReviewHash =
    'dcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdc';

const _unifiedTestnet =
    'utest193cp07fx3zftz4vaq6aks7c7n96e70fqmmtwwa2vzjq0xhk5pjx64ezxf29erqq29ayjatenuwdvc6l8a364p8dxprvhkh7vputva6ry';
const _saplingTestnet =
    'ztestsapling15u6f5k0637kx0n8q5lcauxadjl0ey99d35c9c76jf8v8knvyk3h83qx8g7yferxk58emq8fh94';

Map<String, dynamic> _transaction({
  int fee = 1000,
  int transparentInputs = 1,
  int shieldedInputs = 0,
  int temporaryOutput = 0,
  int temporaryInput = 0,
}) => {
  'fee_zat': fee,
  'expiry_height': 3000000,
  'transparent_input_count': transparentInputs,
  'shielded_input_count': shieldedInputs,
  'temporary_output_zat': temporaryOutput,
  'temporary_input_zat': temporaryInput,
};

Map<String, dynamic> transparentOperationReviewFields(String presentation) =>
    switch (presentation) {
      'payment' => {
        'schema_version': 1,
        'network': 'testnet',
        'account_commitment': List<int>.filled(32, 0x71),
        'presentation_kind': 'payment',
        'amount_zat': 75000,
        'total_fee_zat': 1000,
        'total_debit_zat': 76000,
        'recipient': {
          'kind': 'unified',
          'address': _unifiedTestnet,
          'memo_kind': 'empty',
          'memo': [0xf6, ...List<int>.filled(511, 0)],
        },
        'owned_internal_outputs': [
          {'pool': 'transparent', 'amount_zat': 24000},
        ],
        'transaction_count': 1,
        'transactions': [_transaction()],
      },
      'linked_payment' => {
        'schema_version': 1,
        'network': 'testnet',
        'account_commitment': List<int>.filled(32, 0x72),
        'presentation_kind': 'linked_payment',
        'amount_zat': 75000,
        'total_fee_zat': 2000,
        'total_debit_zat': 77000,
        'recipient': {
          'kind': 'sapling',
          'address': _saplingTestnet,
          'memo_kind': 'empty',
          'memo': [0xf6, ...List<int>.filled(511, 0)],
        },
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
      },
      'shielding' => {
        'schema_version': 1,
        'network': 'testnet',
        'account_commitment': List<int>.filled(32, 0x73),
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
      },
      _ => throw ArgumentError.value(presentation, 'presentation'),
    };

Map<String, dynamic> transparentOperationReviewResult({
  String presentation = 'payment',
  String handle = transparentOperationFixtureHandle,
  int remainingMs = 120000,
}) => {
  'profile': TransparentOperationReview.profileName,
  'binding': {
    'profile': TransparentOperationReview.profileName,
    'handle': handle,
    'operationDigest': transparentOperationFixtureDigest,
    'reviewHash': transparentOperationFixtureReviewHash,
  },
  'review': transparentOperationReviewFields(presentation),
  'remainingMs': remainingMs,
};
