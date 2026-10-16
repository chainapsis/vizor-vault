import 'dart:collection';

import 'review_memo.dart';
import 'spend_review.dart';

const _maximumMoney = 2100000000000000;
const _maximumUint32 = 0xffffffff;
const _maximumItems = 2;
const _maximumSignatures = 64;
const _maximumInternalOutputs = 64;

enum TransparentOperationPresentation { payment, linkedPayment, shielding }

final class TransparentOperationRecipient {
  const TransparentOperationRecipient._({
    required this.kind,
    required this.address,
    required this.memo,
  });

  final SpendAddressKind kind;
  final String address;
  final ReviewMemo? memo;
}

final class TransparentOperationInternalOutput {
  const TransparentOperationInternalOutput._({
    required this.pool,
    required this.amountZat,
  });

  final SpendPool pool;
  final int amountZat;
}

final class TransparentOperationTransaction {
  const TransparentOperationTransaction._({
    required this.feeZat,
    required this.expiryHeight,
    required this.transparentInputCount,
    required this.shieldedInputCount,
    required this.temporaryOutputZat,
    required this.temporaryInputZat,
  });

  final int feeZat;
  final int expiryHeight;
  final int transparentInputCount;
  final int shieldedInputCount;
  final int temporaryOutputZat;
  final int temporaryInputZat;

  int get requiredSignatureCount => transparentInputCount + shieldedInputCount;
}

/// Immutable presentation of one native-validated transparent operation.
///
/// Native code owns the PCZTs, derives [presentationKind] from their verified
/// effects and binds this projection to the operation digest and review hash.
/// Dart accepts only the exact bounded shape needed for product presentation.
final class TransparentOperationReview {
  factory TransparentOperationReview.fromNative(Object? value) {
    try {
      final source = _exactMap(value, _keys);
      if (source['schema_version'] != 1) throw const FormatException();
      final network = switch (source['network']) {
        'mainnet' => SpendNetwork.mainnet,
        'testnet' => SpendNetwork.testnet,
        _ => throw const FormatException(),
      };
      final presentationKind = switch (source['presentation_kind']) {
        'payment' => TransparentOperationPresentation.payment,
        'linked_payment' => TransparentOperationPresentation.linkedPayment,
        'shielding' => TransparentOperationPresentation.shielding,
        _ => throw const FormatException(),
      };
      final accountCommitment = _bytes(source['account_commitment'], 32);
      final amountZat = _uint(source['amount_zat'], _maximumMoney);
      final totalFeeZat = _uint(source['total_fee_zat'], _maximumMoney);
      final totalDebitZat = _uint(source['total_debit_zat'], _maximumMoney);
      final recipient = _recipient(source['recipient'], network);
      final internalOutputs = _internalOutputs(
        source['owned_internal_outputs'],
      );
      final transactionCount = _uint(
        source['transaction_count'],
        _maximumItems,
      );
      final transactions = _transactions(source['transactions']);

      if (amountZat == 0 ||
          transactionCount == 0 ||
          transactionCount != transactions.length ||
          transactions.fold<int>(0, (sum, item) => sum + item.feeZat) !=
              totalFeeZat ||
          transactions.fold<int>(
                0,
                (sum, item) => sum + item.requiredSignatureCount,
              ) >
              _maximumSignatures) {
        throw const FormatException();
      }

      switch (presentationKind) {
        case TransparentOperationPresentation.payment:
          if (recipient == null ||
              transactionCount != 1 ||
              transactions.single.transparentInputCount == 0 ||
              transactions.single.temporaryInputZat != 0 ||
              transactions.single.temporaryOutputZat != 0 ||
              totalDebitZat != amountZat + totalFeeZat) {
            throw const FormatException();
          }
        case TransparentOperationPresentation.linkedPayment:
          if (recipient == null || transactionCount != 2) {
            throw const FormatException();
          }
          final parent = transactions.first;
          final child = transactions.last;
          if (parent.temporaryOutputZat == 0 ||
              parent.temporaryInputZat != 0 ||
              child.temporaryOutputZat != 0 ||
              child.temporaryInputZat != parent.temporaryOutputZat ||
              child.transparentInputCount != 1 ||
              child.temporaryInputZat != amountZat + child.feeZat ||
              totalDebitZat != amountZat + totalFeeZat) {
            throw const FormatException();
          }
        case TransparentOperationPresentation.shielding:
          final shieldedAmount = internalOutputs.fold<int>(
            0,
            (sum, output) => sum + output.amountZat,
          );
          if (recipient != null ||
              transactionCount != 1 ||
              transactions.single.transparentInputCount == 0 ||
              transactions.single.temporaryInputZat != 0 ||
              transactions.single.temporaryOutputZat != 0 ||
              internalOutputs.isEmpty ||
              internalOutputs.any(
                (output) => output.pool == SpendPool.transparent,
              ) ||
              shieldedAmount != amountZat ||
              totalDebitZat != totalFeeZat) {
            throw const FormatException();
          }
      }

      return TransparentOperationReview._(
        network: network,
        accountCommitment: accountCommitment,
        presentationKind: presentationKind,
        amountZat: amountZat,
        totalFeeZat: totalFeeZat,
        totalDebitZat: totalDebitZat,
        recipient: recipient,
        ownedInternalOutputs: internalOutputs,
        transactions: transactions,
      );
    } catch (_) {
      throw const FormatException('Invalid transparent operation review');
    }
  }

  const TransparentOperationReview._({
    required this.network,
    required this.accountCommitment,
    required this.presentationKind,
    required this.amountZat,
    required this.totalFeeZat,
    required this.totalDebitZat,
    required this.recipient,
    required this.ownedInternalOutputs,
    required this.transactions,
  });

  static const profileName = 'transparent_operation_v1';
  static const _keys = {
    'schema_version',
    'network',
    'account_commitment',
    'presentation_kind',
    'amount_zat',
    'total_fee_zat',
    'total_debit_zat',
    'recipient',
    'owned_internal_outputs',
    'transaction_count',
    'transactions',
  };

  final SpendNetwork network;
  final List<int> accountCommitment;
  final TransparentOperationPresentation presentationKind;
  final int amountZat;
  final int totalFeeZat;
  final int totalDebitZat;
  final TransparentOperationRecipient? recipient;
  final List<TransparentOperationInternalOutput> ownedInternalOutputs;
  final List<TransparentOperationTransaction> transactions;

  String get accountCommitmentHex => _hex(accountCommitment);
}

TransparentOperationRecipient? _recipient(Object? value, SpendNetwork network) {
  if (value == null) return null;
  final source = _exactMap(value, const {
    'kind',
    'address',
    'memo_kind',
    'memo',
  });
  final kind = switch (source['kind']) {
    'unified' => SpendAddressKind.unified,
    'sapling' => SpendAddressKind.sapling,
    'transparent' => SpendAddressKind.transparent,
    'tex' => SpendAddressKind.tex,
    _ => throw const FormatException(),
  };
  final address = source['address'];
  if (address is! String || !_addressMatches(kind, network, address)) {
    throw const FormatException();
  }
  final memoKind = source['memo_kind'];
  final ReviewMemo? memo;
  if (kind == SpendAddressKind.transparent || kind == SpendAddressKind.tex) {
    if (memoKind != 'none' || source['memo'] != null) {
      throw const FormatException();
    }
    memo = null;
  } else {
    if (memoKind == 'none' || source['memo'] == null) {
      throw const FormatException();
    }
    memo = ReviewMemo(
      bytes: _bytes(source['memo'], 512),
      kind: switch (memoKind) {
        'empty' => ReviewMemoKind.empty,
        'text' => ReviewMemoKind.text,
        'arbitrary' => ReviewMemoKind.arbitrary,
        _ => throw const FormatException(),
      },
    );
  }
  return TransparentOperationRecipient._(
    kind: kind,
    address: address,
    memo: memo,
  );
}

bool _addressMatches(
  SpendAddressKind kind,
  SpendNetwork network,
  String address,
) {
  if (address.trim() != address ||
      address.codeUnits.any((code) => code < 0x21 || code > 0x7e)) {
    return false;
  }
  const bech32 = r'[qpzry9x8gf2tvdw0s3jn54khce6mua7l]';
  const base58 =
      r'[123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz]';
  return switch ((kind, network)) {
    (SpendAddressKind.transparent, SpendNetwork.mainnet) => RegExp(
      '^t[13]$base58{33}\$',
    ).hasMatch(address),
    (SpendAddressKind.transparent, SpendNetwork.testnet) => RegExp(
      '^(tm|t2)$base58{33}\$',
    ).hasMatch(address),
    (SpendAddressKind.tex, SpendNetwork.mainnet) => RegExp(
      '^tex1$bech32{38}\$',
    ).hasMatch(address),
    (SpendAddressKind.tex, SpendNetwork.testnet) => RegExp(
      '^textest1$bech32{38}\$',
    ).hasMatch(address),
    (SpendAddressKind.sapling, SpendNetwork.mainnet) => RegExp(
      '^zs1$bech32{75}\$',
    ).hasMatch(address),
    (SpendAddressKind.sapling, SpendNetwork.testnet) => RegExp(
      '^ztestsapling1$bech32{74}\$',
    ).hasMatch(address),
    (SpendAddressKind.unified, SpendNetwork.mainnet) =>
      address.length >= 106 &&
          address.length <= 512 &&
          RegExp('^u1$bech32+\$').hasMatch(address),
    (SpendAddressKind.unified, SpendNetwork.testnet) =>
      address.length >= 110 &&
          address.length <= 512 &&
          RegExp('^utest1$bech32+\$').hasMatch(address),
  };
}

List<TransparentOperationInternalOutput> _internalOutputs(Object? value) {
  if (value is! List || value.length > _maximumInternalOutputs) {
    throw const FormatException();
  }
  return UnmodifiableListView([
    for (final item in value)
      () {
        final source = _exactMap(item, const {'pool', 'amount_zat'});
        final pool = switch (source['pool']) {
          'transparent' => SpendPool.transparent,
          'orchard' => SpendPool.orchard,
          'ironwood' => SpendPool.ironwood,
          _ => throw const FormatException(),
        };
        final amount = _uint(source['amount_zat'], _maximumMoney);
        if (amount == 0) throw const FormatException();
        return TransparentOperationInternalOutput._(
          pool: pool,
          amountZat: amount,
        );
      }(),
  ]);
}

List<TransparentOperationTransaction> _transactions(Object? value) {
  if (value is! List || value.isEmpty || value.length > _maximumItems) {
    throw const FormatException();
  }
  return UnmodifiableListView([
    for (final item in value)
      () {
        final source = _exactMap(item, const {
          'fee_zat',
          'expiry_height',
          'transparent_input_count',
          'shielded_input_count',
          'temporary_output_zat',
          'temporary_input_zat',
        });
        final transparentInputs = _uint(
          source['transparent_input_count'],
          _maximumSignatures,
        );
        final shieldedInputs = _uint(
          source['shielded_input_count'],
          _maximumSignatures,
        );
        if (transparentInputs + shieldedInputs == 0 ||
            transparentInputs + shieldedInputs > _maximumSignatures) {
          throw const FormatException();
        }
        return TransparentOperationTransaction._(
          feeZat: _uint(source['fee_zat'], _maximumMoney),
          expiryHeight: _uint(source['expiry_height'], _maximumUint32),
          transparentInputCount: transparentInputs,
          shieldedInputCount: shieldedInputs,
          temporaryOutputZat: _uint(
            source['temporary_output_zat'],
            _maximumMoney,
          ),
          temporaryInputZat: _uint(
            source['temporary_input_zat'],
            _maximumMoney,
          ),
        );
      }(),
  ]);
}

Map<String, dynamic> _exactMap(Object? value, Set<String> keys) {
  if (value is! Map ||
      value.length != keys.length ||
      value.keys.any((key) => key is! String || !keys.contains(key))) {
    throw const FormatException();
  }
  return Map<String, dynamic>.from(value);
}

List<int> _bytes(Object? value, int length) {
  if (value is! List ||
      value.length != length ||
      value.any((byte) => byte is! int || byte < 0 || byte > 255)) {
    throw const FormatException();
  }
  return UnmodifiableListView<int>(List<int>.from(value));
}

int _uint(Object? value, int maximum) {
  if (value is! int || value < 0 || value > maximum) {
    throw const FormatException();
  }
  return value;
}

String _hex(List<int> value) =>
    value.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();
