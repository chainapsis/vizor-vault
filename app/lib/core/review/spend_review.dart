import '../qr/response_limits.dart';
import 'review_memo.dart';
import 'supported_consensus_branches.dart';

const int _standaloneSchemaVersion = 2;
const int _roundMemberSchemaVersion = 1;
const int _maximumMoney = ResponseLimits.maximumMoney;
const int _maximumUint32 = 0xffffffff;
const int _maximumSignerPcztBytes = ResponseLimits.maximumSignerPcztBytes;
const int _maximumReviewCborBytes = ResponseLimits.maximumReviewCborBytes;
const int _maximumActionsPerPool = ResponseLimits.maximumActionsPerPool;
const int _maximumTotalActions = ResponseLimits.maximumTotalActions;
const int _maximumRequiredSignatures = ResponseLimits.maximumRequiredSignatures;
const int _maximumReviewItems = ResponseLimits.maximumReviewItems;

enum SpendNetwork { mainnet, testnet }

enum SpendPool { transparent, sapling, orchard, ironwood }

const _reviewPools = <SpendPool>{
  SpendPool.transparent,
  SpendPool.orchard,
  SpendPool.ironwood,
};

const _allowedReviewPools = <SpendPool>{..._reviewPools, SpendPool.sapling};

enum SpendInputAuthorization { required, preauthorizedDummy }

/// Native-verified address derivation purpose, not an economic refund claim.
enum SpendInputAddressSource { standard, oneTime, refund }

enum SpendOutputRole {
  externalPayment,
  ownedExternalPayment,
  ownedInternal,

  /// A Quantum-Safe output that names this account's receiving key. Native
  /// signing proves the key; the value still counts as leaving.
  claimedOwnPayment,
}

extension SpendOutputRolePayee on SpendOutputRole {
  /// A recipient payment: external, or a Quantum-Safe payment claimed as this
  /// vault's, which only signing proves and which still counts as leaving.
  bool get paysRecipient =>
      this == SpendOutputRole.externalPayment ||
      this == SpendOutputRole.claimedOwnPayment;
}

enum SpendAddressKind { unified, sapling, transparent, tex, quantumSafe }

enum SpendReceiverKind { transparent, sapling, orchard, quantumSafe }

sealed class SpendScope {
  const SpendScope();
}

final class SingleSpendScope extends SpendScope {
  const SingleSpendScope();
}

final class DependentSpendScope extends SpendScope {
  const DependentSpendScope._({
    required this.plan,
    required this.approvalRecordDigest,
  });

  final DependentSpendPlan plan;
  final List<int> approvalRecordDigest;

  List<int> get operationId => plan.operationId;
  List<List<int>> get parentEffectHashes => plan.parentEffectHashes;
  int get stageIndex => plan.stageIndex;
  int get partIndex => plan.partIndex;
  int get scheduledHeight => plan.scheduledHeight;
  int get targetHeight => plan.targetHeight;
  List<int> get approvedEffectHash => plan.approvedEffectHash;
  List<int> get approvedSighash => plan.approvedSighash;
  List<DeferredAnchorUpdate> get allowedAnchorUpdates =>
      plan.allowedAnchorUpdates;
}

final class DependentSpendPlan {
  const DependentSpendPlan._({
    required this.operationId,
    required this.parentEffectHashes,
    required this.stageIndex,
    required this.partIndex,
    required this.scheduledHeight,
    required this.targetHeight,
    required this.approvedEffectHash,
    required this.approvedSighash,
    required this.allowedAnchorUpdates,
  });

  final List<int> operationId;
  final List<List<int>> parentEffectHashes;
  final int stageIndex;
  final int partIndex;
  final int scheduledHeight;
  final int targetHeight;
  final List<int> approvedEffectHash;
  final List<int> approvedSighash;
  final List<DeferredAnchorUpdate> allowedAnchorUpdates;
}

final class DeferredAnchorUpdate {
  const DeferredAnchorUpdate._({
    required this.pool,
    required this.actionIndex,
    required this.nullifier,
  });

  final SpendPool pool;
  final int actionIndex;
  final List<int> nullifier;
}

final class SpendInput {
  const SpendInput._({
    required this.pool,
    required this.actionIndex,
    required this.valueZat,
    required this.nullifier,
    required this.randomizedKey,
    required this.authorization,
    required this.addressSource,
  });

  final SpendPool pool;
  final int actionIndex;
  final int valueZat;
  final List<int> nullifier;
  final List<int> randomizedKey;
  final SpendInputAuthorization authorization;
  final SpendInputAddressSource addressSource;
}

enum SpendTransparentInputScope { external, internal, ephemeral }

/// Public, validator-produced transparent input facts for presentation/support.
///
/// These facts do not carry signing authority. In particular, the public key
/// and signature hash must not be promoted to primary product copy.
final class SpendTransparentInput {
  const SpendTransparentInput._({
    required this.actionIndex,
    required this.prevoutTxid,
    required this.prevoutIndex,
    required this.valueZat,
    required this.publicKey,
    required this.scope,
    required this.childIndex,
    required this.sighashType,
    required this.sighash,
  });

  final int actionIndex;
  final List<int> prevoutTxid;
  final int prevoutIndex;
  final int valueZat;
  final List<int> publicKey;
  final SpendTransparentInputScope scope;
  final int childIndex;
  final int sighashType;
  final List<int> sighash;
}

final class SpendOutput {
  const SpendOutput._({
    required this.pool,
    required this.actionIndex,
    required this.role,
    required this.addressKind,
    required this.receiverKind,
    required this.address,
    required this.receiver,
    required this.amountZat,
    required this.memo,
  });

  final SpendPool pool;
  final int actionIndex;
  final SpendOutputRole role;
  final SpendAddressKind addressKind;
  final SpendReceiverKind receiverKind;
  final String address;
  final List<int> receiver;
  final int amountZat;
  final ReviewMemo? memo;
}

/// A verified zero-value shielded output whose recipient and memo could not be
/// decoded. It is intentionally not promoted to a normal [SpendOutput].
final class SpendOpaqueZeroOutput {
  const SpendOpaqueZeroOutput._({required this.pool, required this.count});

  final SpendPool pool;
  final int count;
}

final class SpendPoolBalance {
  const SpendPoolBalance._({
    required this.pool,
    required this.inputZat,
    required this.outputZat,
    required this.netZat,
  });

  final SpendPool pool;
  final int inputZat;
  final int outputZat;
  final int netZat;
}

final class SpendSignatureLocation {
  const SpendSignatureLocation._({
    required this.pool,
    required this.actionIndex,
  });

  final SpendPool pool;
  final int actionIndex;
}

final class SpendActionCount {
  const SpendActionCount._({required this.pool, required this.actions});

  final SpendPool pool;
  final int actions;
}

final class SpendResourceUsage {
  const SpendResourceUsage._({
    required this.signerPcztBytes,
    required this.totalActions,
    required this.requiredSignatures,
    required this.reviewCborBytes,
  });

  final int signerPcztBytes;
  final int totalActions;
  final int requiredSignatures;
  final int reviewCborBytes;
}

/// Immutable presentation adapter for normalized standalone and round member facts.
///
/// Passing these checks does not authenticate the review or authorize signing.
/// Native code remains responsible for cryptographic validation and approval
/// binding. [fromVerifiedFacts] consumes an in-memory normalized map whose byte
/// fields are byte arrays. It is not a decoder for an SDK or native wire format,
/// and accepting a dependent scope here does not enable it in production.
final class SpendReview {
  factory SpendReview.fromVerifiedFacts(Map<String, dynamic> value) {
    try {
      final schemaVersion = _uint(
        value['schema_version'],
        _standaloneSchemaVersion,
      );
      if (schemaVersion != _standaloneSchemaVersion &&
          schemaVersion != _roundMemberSchemaVersion) {
        throw const FormatException();
      }
      _requireKeys(
        value,
        schemaVersion == _roundMemberSchemaVersion
            ? _roundMemberTopLevelKeys
            : _topLevelKeys,
      );

      final requestId = _bytes(value['request_id'], 32);
      final requestDigest = _bytes(value['request_digest'], 32);
      final network = _network(value['network']);
      final accountCommitment = _bytes(value['account_commitment'], 32);
      final transactionVersion = _uint(value['transaction_version'], 7);
      if (transactionVersion < 5) {
        throw const FormatException();
      }
      final consensusBranchId = _uint(
        value['consensus_branch_id'],
        _maximumUint32,
      );
      if (!supportedConsensusBranches.contains(consensusBranchId)) {
        throw const FormatException();
      }
      final expiryHeight = _uint(value['expiry_height'], _maximumUint32);
      final effectHash = _bytes(value['effect_hash'], 32);
      final shieldedSighash = _bytes(value['shielded_sighash'], 32);

      final inputs = _boundedList(
        value['inputs'],
        _maximumTotalActions,
      ).map(_input).toList(growable: false);
      final transparentInputs = schemaVersion == _roundMemberSchemaVersion
          ? _boundedList(
              value['transparent_inputs'],
              _maximumTotalActions,
            ).map(_transparentInput).toList(growable: false)
          : const <SpendTransparentInput>[];
      final outputs = _boundedList(value['outputs'], _maximumTotalActions)
          .map(
            (value) => _output(
              value,
              allowOwnedTransparent: schemaVersion == _roundMemberSchemaVersion,
            ),
          )
          .toList(growable: false);
      final opaqueZeroOutputs = _boundedList(
        value['opaque_zero_outputs'],
        2,
      ).map(_opaqueZeroOutput).toList(growable: false);
      for (var index = 1; index < opaqueZeroOutputs.length; index++) {
        if (opaqueZeroOutputs[index - 1].pool.index >=
            opaqueZeroOutputs[index].pool.index) {
          throw const FormatException();
        }
      }
      final poolBalances = _boundedList(
        value['pool_balances'],
        _allowedReviewPools.length,
      ).map(_poolBalance).toList(growable: false);
      final feeZat = _uint(value['fee_zat'], _maximumMoney);
      final conventionalFeeZat = _uint(
        value['conventional_fee_zat'],
        _maximumMoney,
      );
      final feeOverpayZat = _uint(value['fee_overpay_zat'], _maximumMoney);
      final feeAboveStandard = value['fee_above_standard'];
      if (feeAboveStandard is! bool) throw const FormatException();
      final changeIndexUnusual = value['change_index_unusual'];
      if (changeIndexUnusual is! bool) throw const FormatException();
      final externalPaymentZat = _uint(
        value['external_payment_zat'],
        _maximumMoney,
      );
      final externalDebitZat = _uint(
        value['external_debit_zat'],
        _maximumMoney,
      );
      final requiredSignatures = _boundedList(
        value['required_signatures'],
        _maximumRequiredSignatures,
      ).map(_signatureLocation).toList(growable: false);
      final actionCounts = _boundedList(
        value['action_counts'],
        _allowedReviewPools.length,
      ).map(_actionCount).toList(growable: false);
      if (schemaVersion != _roundMemberSchemaVersion &&
          actionCounts.any((count) => count.pool == SpendPool.sapling)) {
        throw const FormatException();
      }
      final resourceUsage = _resourceUsage(value['resource_usage']);
      final scope = _scope(
        value['scope'],
        effectHash: effectHash,
        shieldedSighash: shieldedSighash,
      );

      _validateTopology(
        inputs: inputs,
        transparentInputs: transparentInputs,
        outputs: outputs,
        opaqueZeroOutputs: opaqueZeroOutputs,
        poolBalances: poolBalances,
        requiredSignatures: requiredSignatures,
        actionCounts: actionCounts,
        resourceUsage: resourceUsage,
        transactionVersion: transactionVersion,
        feeZat: feeZat,
        externalPaymentZat: externalPaymentZat,
        externalDebitZat: externalDebitZat,
        scope: scope,
      );

      final frozenOutputs = List<SpendOutput>.unmodifiable(outputs);
      return SpendReview._(
        schemaVersion: schemaVersion,
        requestId: requestId,
        requestDigest: requestDigest,
        network: network,
        accountCommitment: accountCommitment,
        transactionVersion: transactionVersion,
        consensusBranchId: consensusBranchId,
        expiryHeight: expiryHeight,
        scope: scope,
        effectHash: effectHash,
        shieldedSighash: shieldedSighash,
        inputs: List<SpendInput>.unmodifiable(inputs),
        transparentInputs: List<SpendTransparentInput>.unmodifiable(
          transparentInputs,
        ),
        outputs: frozenOutputs,
        opaqueZeroOutputs: List<SpendOpaqueZeroOutput>.unmodifiable(
          opaqueZeroOutputs,
        ),
        poolBalances: List<SpendPoolBalance>.unmodifiable(poolBalances),
        feeZat: feeZat,
        conventionalFeeZat: conventionalFeeZat,
        feeOverpayZat: feeOverpayZat,
        feeAboveStandard: feeAboveStandard,
        changeIndexUnusual: changeIndexUnusual,
        externalPaymentZat: externalPaymentZat,
        externalDebitZat: externalDebitZat,
        requiredSignatures: List<SpendSignatureLocation>.unmodifiable(
          requiredSignatures,
        ),
        actionCounts: List<SpendActionCount>.unmodifiable(actionCounts),
        resourceUsage: resourceUsage,
        payments: List<SpendOutput>.unmodifiable(
          frozenOutputs.where(
            (output) => output.role != SpendOutputRole.ownedInternal,
          ),
        ),
        internalOutputs: List<SpendOutput>.unmodifiable(
          frozenOutputs.where(
            (output) =>
                output.amountZat > 0 &&
                output.role == SpendOutputRole.ownedInternal,
          ),
        ),
      );
    } catch (_) {
      throw const FormatException('Invalid spend review');
    }
  }

  const SpendReview._({
    required this.schemaVersion,
    required this.requestId,
    required this.requestDigest,
    required this.network,
    required this.accountCommitment,
    required this.transactionVersion,
    required this.consensusBranchId,
    required this.expiryHeight,
    required this.scope,
    required this.effectHash,
    required this.shieldedSighash,
    required this.inputs,
    required this.transparentInputs,
    required this.outputs,
    required this.opaqueZeroOutputs,
    required this.poolBalances,
    required this.feeZat,
    required this.conventionalFeeZat,
    required this.feeOverpayZat,
    required this.feeAboveStandard,
    required this.changeIndexUnusual,
    required this.externalPaymentZat,
    required this.externalDebitZat,
    required this.requiredSignatures,
    required this.actionCounts,
    required this.resourceUsage,
    required this.payments,
    required this.internalOutputs,
  });

  static const _topLevelKeys = {
    'schema_version',
    'request_id',
    'request_digest',
    'network',
    'account_commitment',
    'transaction_version',
    'consensus_branch_id',
    'expiry_height',
    'scope',
    'effect_hash',
    'shielded_sighash',
    'inputs',
    'outputs',
    'opaque_zero_outputs',
    'pool_balances',
    'fee_zat',
    'conventional_fee_zat',
    'fee_overpay_zat',
    'fee_above_standard',
    'change_index_unusual',
    'external_payment_zat',
    'external_debit_zat',
    'required_signatures',
    'action_counts',
    'resource_usage',
  };
  static const _roundMemberTopLevelKeys = {
    ..._topLevelKeys,
    'transparent_inputs',
  };

  final int schemaVersion;
  final List<int> requestId;
  final List<int> requestDigest;
  final SpendNetwork network;
  final List<int> accountCommitment;
  final int transactionVersion;
  final int consensusBranchId;
  final int expiryHeight;
  final SpendScope scope;
  final List<int> effectHash;
  final List<int> shieldedSighash;
  final List<SpendInput> inputs;
  final List<SpendTransparentInput> transparentInputs;
  final List<SpendOutput> outputs;
  final List<SpendOpaqueZeroOutput> opaqueZeroOutputs;
  final List<SpendPoolBalance> poolBalances;
  final int feeZat;
  final int conventionalFeeZat;
  final int feeOverpayZat;
  final bool feeAboveStandard;
  final bool changeIndexUnusual;
  final int externalPaymentZat;
  final int externalDebitZat;
  final List<SpendSignatureLocation> requiredSignatures;
  final List<SpendActionCount> actionCounts;
  final SpendResourceUsage resourceUsage;
  final List<SpendOutput> payments;
  final List<SpendOutput> internalOutputs;

  bool get hasSaplingSpends => requiredSignatures.any(
    (signature) => signature.pool == SpendPool.sapling,
  );

  /// Owned zero Sapling padding stays in the facts and details, not the
  /// recipient count or primary payment presentation.
  Iterable<SpendOutput> get paymentDestinations => hasSaplingSpends
      ? payments.where((output) => output.amountZat > 0)
      : payments;

  /// A Sapling transaction without external payments moves within this account.
  /// Keep explicit owned external-scope padding in the facts, without
  /// misclassifying it as an external payment for the move presentation.
  bool get isSelfOnlySaplingMove =>
      actionCounts.any((count) => count.pool == SpendPool.sapling) &&
      outputs.every((output) => output.role != SpendOutputRole.externalPayment);

  /// A proven owned transparent payment remains public on the review.
  bool get isShieldedSaplingMove =>
      isSelfOnlySaplingMove &&
      !paymentDestinations.any(
        (output) => output.pool == SpendPool.transparent,
      );

  /// Count nonzero pool balances within a transaction, never across a batch.
  bool get movesBetweenPools =>
      poolBalances.where((balance) => balance.netZat != 0).length > 1;

  /// The verified net value added across the supported shielded pools.
  ///
  /// Pool transfers and shielded change cancel before the presentation clamps
  /// a net decrease to zero. This is presentation data only; it does not alter
  /// transaction admission or signing.
  int get shieldedValueIncreaseZat {
    final increase = poolBalances
        .where(
          (balance) =>
              balance.pool == SpendPool.orchard ||
              balance.pool == SpendPool.ironwood,
        )
        .fold<int>(
          0,
          (sum, balance) => sum + balance.outputZat - balance.inputZat,
        );
    return increase > 0 ? increase : 0;
  }

  /// The sole destination of a locally verified Orchard-to-Ironwood move.
  ///
  /// This classifies this transaction's effects for presentation. It does not
  /// authenticate a producer's migration intent, prove that every spendable
  /// wallet note was selected, or establish broadcast or confirmation.
  SpendOutput? get orchardToIronwoodOutput {
    if (scope is! SingleSpendScope ||
        transactionVersion != 6 ||
        payments.length + internalOutputs.length != 1 ||
        payments.isNotEmpty ||
        internalOutputs.length != 1 ||
        externalPaymentZat != 0 ||
        externalDebitZat != feeZat) {
      return null;
    }
    final destination = internalOutputs.single;
    if (destination.pool != SpendPool.ironwood ||
        !inputs.any(
          (input) => input.authorization == SpendInputAuthorization.required,
        ) ||
        inputs.any(
          (input) => switch (input.authorization) {
            SpendInputAuthorization.required =>
              input.pool != SpendPool.orchard || input.valueZat <= 0,
            SpendInputAuthorization.preauthorizedDummy => input.valueZat != 0,
          },
        )) {
      return null;
    }
    for (final balance in poolBalances) {
      final matches = switch (balance.pool) {
        SpendPool.orchard => balance.inputZat > 0 && balance.outputZat == 0,
        SpendPool.ironwood =>
          balance.inputZat == 0 && balance.outputZat == destination.amountZat,
        SpendPool.transparent ||
        SpendPool.sapling => balance.inputZat == 0 && balance.outputZat == 0,
      };
      if (!matches) return null;
    }
    return destination;
  }
}

SpendInput _input(Object? value) {
  final map = _object(value);
  _requireKeys(map, const {
    'pool',
    'action_index',
    'value_zat',
    'nullifier',
    'randomized_key',
    'authorization',
    'address_source',
  });
  final pool = _pool(map['pool']);
  if (pool == SpendPool.transparent) {
    throw const FormatException();
  }
  final amount = _uint(map['value_zat'], _maximumMoney);
  final authorization = _inputAuthorization(map['authorization']);
  final addressSource = _inputAddressSource(map['address_source']);
  if (addressSource != SpendInputAddressSource.standard &&
      pool != SpendPool.ironwood) {
    throw const FormatException();
  }
  if (authorization == SpendInputAuthorization.preauthorizedDummy &&
      (amount != 0 || addressSource != SpendInputAddressSource.standard)) {
    throw const FormatException();
  }
  return SpendInput._(
    pool: pool,
    actionIndex: _uint(map['action_index'], _maximumUint32),
    valueZat: amount,
    nullifier: _bytes(map['nullifier'], 32),
    randomizedKey: _bytes(map['randomized_key'], 32),
    authorization: authorization,
    addressSource: addressSource,
  );
}

SpendTransparentInput _transparentInput(Object? value) {
  final map = _object(value);
  _requireKeys(map, const {
    'action_index',
    'prevout_txid',
    'prevout_index',
    'value_zat',
    'pubkey',
    'scope',
    'child_index',
    'sighash_type',
    'sighash',
  });
  final scope = switch (map['scope']) {
    'external' => SpendTransparentInputScope.external,
    'internal' => SpendTransparentInputScope.internal,
    'ephemeral' => SpendTransparentInputScope.ephemeral,
    _ => throw const FormatException(),
  };
  return SpendTransparentInput._(
    actionIndex: _uint(map['action_index'], _maximumUint32),
    prevoutTxid: _bytes(map['prevout_txid'], 32),
    prevoutIndex: _uint(map['prevout_index'], _maximumUint32),
    valueZat: _uint(map['value_zat'], _maximumMoney),
    publicKey: _bytes(map['pubkey'], 33),
    scope: scope,
    childIndex: _uint(map['child_index'], _maximumUint32),
    sighashType: _uint(map['sighash_type'], 0xff),
    sighash: _bytes(map['sighash'], 32),
  );
}

SpendOutput _output(Object? value, {bool allowOwnedTransparent = false}) {
  final map = _object(value);
  _requireKeys(map, const {
    'pool',
    'action_index',
    'role',
    'address_kind',
    'receiver_kind',
    'address',
    'receiver',
    'amount_zat',
    'memo',
    'memo_kind',
  });
  final pool = _pool(map['pool']);
  if (!_allowedReviewPools.contains(pool)) throw const FormatException();
  final role = _outputRole(map['role']);
  final addressKind = _addressKind(map['address_kind']);
  final receiverKind = _receiverKind(map['receiver_kind']);
  final address = map['address'];
  if (address is! String ||
      address.isEmpty ||
      address.length > ResponseLimits.maximumReviewAddressBytes ||
      address.codeUnits.any((codeUnit) => codeUnit < 0x21 || codeUnit > 0x7e)) {
    throw const FormatException();
  }

  final receiverLength = switch (receiverKind) {
    SpendReceiverKind.transparent => const {23, 25},
    SpendReceiverKind.sapling || SpendReceiverKind.orchard => const {43},
    SpendReceiverKind.quantumSafe => const {32},
  };
  final receiver = _bytesOneOf(map['receiver'], receiverLength);
  final quantumSafe = receiverKind == SpendReceiverKind.quantumSafe;
  final expectedReceiver = switch (pool) {
    SpendPool.transparent =>
      quantumSafe
          ? SpendReceiverKind.quantumSafe
          : SpendReceiverKind.transparent,
    SpendPool.orchard || SpendPool.ironwood => SpendReceiverKind.orchard,
    SpendPool.sapling => SpendReceiverKind.sapling,
  };
  final addressKindMatchesPool = switch (pool) {
    SpendPool.transparent when quantumSafe =>
      addressKind == SpendAddressKind.quantumSafe,
    SpendPool.transparent =>
      addressKind == SpendAddressKind.transparent ||
          (allowOwnedTransparent && addressKind == SpendAddressKind.tex),
    SpendPool.orchard ||
    SpendPool.ironwood => addressKind == SpendAddressKind.unified,
    SpendPool.sapling =>
      addressKind == SpendAddressKind.sapling ||
          addressKind == SpendAddressKind.unified,
  };
  final roleMatchesPool = switch (pool) {
    _ when role == SpendOutputRole.claimedOwnPayment => quantumSafe,
    SpendPool.transparent when quantumSafe =>
      role == SpendOutputRole.externalPayment,
    SpendPool.transparent =>
      role == SpendOutputRole.externalPayment ||
          (allowOwnedTransparent &&
              (role == SpendOutputRole.ownedExternalPayment ||
                  role == SpendOutputRole.ownedInternal)),
    SpendPool.orchard || SpendPool.ironwood => true,
    SpendPool.sapling =>
      role == SpendOutputRole.ownedExternalPayment ||
          role == SpendOutputRole.ownedInternal,
  };
  final amount = _uint(map['amount_zat'], _maximumMoney);
  if (receiverKind != expectedReceiver ||
      !addressKindMatchesPool ||
      !roleMatchesPool ||
      (amount == 0 && pool == SpendPool.transparent)) {
    throw const FormatException();
  }

  final memoKind = map['memo_kind'];
  final ReviewMemo? memo;
  if (pool == SpendPool.transparent) {
    if (memoKind != 'none' || map['memo'] != null) {
      throw const FormatException();
    }
    memo = null;
  } else {
    if (memoKind == 'none' || map['memo'] == null) {
      throw const FormatException();
    }
    memo = ReviewMemo(
      bytes: _bytes(map['memo'], 512),
      kind: switch (memoKind) {
        'empty' => ReviewMemoKind.empty,
        'text' => ReviewMemoKind.text,
        'arbitrary' => ReviewMemoKind.arbitrary,
        _ => throw const FormatException(),
      },
    );
  }

  return SpendOutput._(
    pool: pool,
    actionIndex: _uint(map['action_index'], _maximumUint32),
    role: role,
    addressKind: addressKind,
    receiverKind: receiverKind,
    address: address,
    receiver: receiver,
    amountZat: amount,
    memo: memo,
  );
}

SpendOpaqueZeroOutput _opaqueZeroOutput(Object? value) {
  final map = _object(value);
  _requireKeys(map, const {'pool', 'count'});
  final pool = _pool(map['pool']);
  if (pool != SpendPool.orchard && pool != SpendPool.ironwood) {
    throw const FormatException();
  }
  final count = _uint(map['count'], _maximumUint32);
  if (count == 0) throw const FormatException();
  return SpendOpaqueZeroOutput._(pool: pool, count: count);
}

SpendPoolBalance _poolBalance(Object? value) {
  final map = _object(value);
  _requireKeys(map, const {'pool', 'input_zat', 'output_zat', 'net_zat'});
  final input = _uint(map['input_zat'], _maximumMoney);
  final output = _uint(map['output_zat'], _maximumMoney);
  final net = _signed(map['net_zat'], _maximumMoney);
  if (net != input - output) throw const FormatException();
  final pool = _pool(map['pool']);
  if (!_allowedReviewPools.contains(pool)) throw const FormatException();
  return SpendPoolBalance._(
    pool: pool,
    inputZat: input,
    outputZat: output,
    netZat: net,
  );
}

SpendSignatureLocation _signatureLocation(Object? value) {
  final map = _object(value);
  _requireKeys(map, const {'pool', 'action_index'});
  final pool = _pool(map['pool']);
  if (!_allowedReviewPools.contains(pool)) {
    throw const FormatException();
  }
  return SpendSignatureLocation._(
    pool: pool,
    actionIndex: _uint(map['action_index'], _maximumUint32),
  );
}

SpendActionCount _actionCount(Object? value) {
  final map = _object(value);
  _requireKeys(map, const {'pool', 'actions'});
  final pool = _pool(map['pool']);
  if (!_allowedReviewPools.contains(pool)) throw const FormatException();
  final maximum = switch (pool) {
    SpendPool.sapling ||
    SpendPool.orchard ||
    SpendPool.ironwood => _maximumActionsPerPool,
    SpendPool.transparent => _maximumTotalActions,
  };
  return SpendActionCount._(
    pool: pool,
    actions: _uint(map['actions'], maximum),
  );
}

SpendResourceUsage _resourceUsage(Object? value) {
  final map = _object(value);
  _requireKeys(map, const {
    'signer_pczt_bytes',
    'total_actions',
    'required_signatures',
    'review_cbor_bytes',
  });
  final signerBytes = _uint(map['signer_pczt_bytes'], _maximumSignerPcztBytes);
  final reviewBytes = _uint(map['review_cbor_bytes'], _maximumReviewCborBytes);
  if (signerBytes == 0 || reviewBytes == 0) throw const FormatException();
  return SpendResourceUsage._(
    signerPcztBytes: signerBytes,
    totalActions: _uint(map['total_actions'], _maximumTotalActions),
    requiredSignatures: _uint(
      map['required_signatures'],
      _maximumRequiredSignatures,
    ),
    reviewCborBytes: reviewBytes,
  );
}

SpendScope _scope(
  Object? value, {
  required List<int> effectHash,
  required List<int> shieldedSighash,
}) {
  if (value == 'single') return const SingleSpendScope();
  final outer = _object(value);
  _requireKeys(outer, const {'dependent'});
  final approved = _object(outer['dependent']);
  _requireKeys(approved, const {'plan', 'approval_record_digest'});
  final plan = _object(approved['plan']);
  _requireKeys(plan, const {
    'operation_id',
    'parent_effect_hashes',
    'stage_index',
    'part_index',
    'scheduled_height',
    'target_height',
    'approved_effect_hash',
    'approved_sighash',
    'allowed_anchor_updates',
  });
  final operationId = _bytes(plan['operation_id'], 32);
  final parents = _boundedList(
    plan['parent_effect_hashes'],
    _maximumReviewItems,
    nonEmpty: true,
  ).map((item) => _bytes(item, 32)).toList(growable: false);
  final approvedEffectHash = _bytes(plan['approved_effect_hash'], 32);
  final approvedSighash = _bytes(plan['approved_sighash'], 32);
  final updates = _boundedList(
    plan['allowed_anchor_updates'],
    _maximumRequiredSignatures,
    nonEmpty: true,
  ).map(_anchorUpdate).toList(growable: false);
  final approvalRecordDigest = _bytes(approved['approval_record_digest'], 32);
  if (operationId.every((byte) => byte == 0) ||
      approvalRecordDigest.every((byte) => byte == 0) ||
      !_sameBytes(approvedEffectHash, effectHash) ||
      !_sameBytes(approvedSighash, shieldedSighash)) {
    throw const FormatException();
  }
  return DependentSpendScope._(
    plan: DependentSpendPlan._(
      operationId: operationId,
      parentEffectHashes: List<List<int>>.unmodifiable(parents),
      stageIndex: _uint(plan['stage_index'], _maximumUint32),
      partIndex: _uint(plan['part_index'], _maximumUint32),
      scheduledHeight: _uint(plan['scheduled_height'], _maximumUint32),
      targetHeight: _uint(plan['target_height'], _maximumUint32),
      approvedEffectHash: approvedEffectHash,
      approvedSighash: approvedSighash,
      allowedAnchorUpdates: List<DeferredAnchorUpdate>.unmodifiable(updates),
    ),
    approvalRecordDigest: approvalRecordDigest,
  );
}

DeferredAnchorUpdate _anchorUpdate(Object? value) {
  final map = _object(value);
  _requireKeys(map, const {'pool', 'action_index', 'nullifier'});
  final pool = _pool(map['pool']);
  if (pool != SpendPool.orchard && pool != SpendPool.ironwood) {
    throw const FormatException();
  }
  return DeferredAnchorUpdate._(
    pool: pool,
    actionIndex: _uint(map['action_index'], _maximumUint32),
    nullifier: _bytes(map['nullifier'], 32),
  );
}

void _validateTopology({
  required List<SpendInput> inputs,
  required List<SpendTransparentInput> transparentInputs,
  required List<SpendOutput> outputs,
  required List<SpendOpaqueZeroOutput> opaqueZeroOutputs,
  required List<SpendPoolBalance> poolBalances,
  required List<SpendSignatureLocation> requiredSignatures,
  required List<SpendActionCount> actionCounts,
  required SpendResourceUsage resourceUsage,
  required int transactionVersion,
  required int feeZat,
  required int externalPaymentZat,
  required int externalDebitZat,
  required SpendScope scope,
}) {
  final countByPool = <SpendPool, int>{};
  for (final count in actionCounts) {
    if (countByPool.containsKey(count.pool)) {
      throw const FormatException();
    }
    countByPool[count.pool] = count.actions;
  }
  final hasSapling = countByPool.containsKey(SpendPool.sapling);
  final requiredPools = <SpendPool>{
    ..._reviewPools,
    if (hasSapling) SpendPool.sapling,
  };
  if (countByPool.length != requiredPools.length ||
      !countByPool.keys.toSet().containsAll(requiredPools) ||
      (hasSapling && countByPool[SpendPool.sapling] == 0)) {
    throw const FormatException();
  }
  final totalActions = countByPool.values.fold(0, (sum, count) => sum + count);
  final saplingInputs = inputs
      .where((input) => input.pool == SpendPool.sapling)
      .length;
  final shieldedInputs =
      countByPool[SpendPool.orchard]! +
      countByPool[SpendPool.ironwood]! +
      saplingInputs;
  if (totalActions > _maximumTotalActions ||
      inputs.length != shieldedInputs ||
      (hasSapling && saplingInputs == 0) ||
      inputs.where((input) => input.pool == SpendPool.orchard).length !=
          countByPool[SpendPool.orchard] ||
      inputs.where((input) => input.pool == SpendPool.ironwood).length !=
          countByPool[SpendPool.ironwood] ||
      transparentInputs.length > countByPool[SpendPool.transparent]! ||
      resourceUsage.totalActions != totalActions) {
    throw const FormatException();
  }
  if (transactionVersion == 5 &&
      (scope is DependentSpendScope || countByPool[SpendPool.ironwood] != 0)) {
    throw const FormatException();
  }
  // Quantum-Safe outputs exist only in a version 7 payment, which spends
  // Ironwood notes alone and pays at least one Quantum-Safe output.
  final quantumSafeOutputs = outputs.where(
    (output) => output.receiverKind == SpendReceiverKind.quantumSafe,
  );
  if (transactionVersion == 7
      ? (hasSapling ||
            countByPool[SpendPool.orchard] != 0 ||
            transparentInputs.isNotEmpty ||
            quantumSafeOutputs.isEmpty ||
            outputs.any(
              (output) =>
                  output.pool == SpendPool.transparent &&
                  output.receiverKind != SpendReceiverKind.quantumSafe,
            ))
      : quantumSafeOutputs.isNotEmpty) {
    throw const FormatException();
  }

  final inputIdentities = <String>{};
  final inputNullifiers = <String>{};
  final requiredInputIdentities = <String>{};
  final requiredAnchorIdentities = <String>{};
  final inputTotals = {for (final pool in requiredPools) pool: 0};
  for (final input in inputs) {
    final count = countByPool[input.pool];
    final identity = _locationIdentity(input.pool, input.actionIndex);
    if (count == null ||
        input.actionIndex >= count ||
        !inputIdentities.add(identity) ||
        !inputNullifiers.add(
          '${input.pool.index}:${_hexBytes(input.nullifier)}',
        )) {
      throw const FormatException();
    }
    inputTotals[input.pool] = inputTotals[input.pool]! + input.valueZat;
    if (inputTotals[input.pool]! > _maximumMoney) {
      throw const FormatException();
    }
    if (input.authorization == SpendInputAuthorization.required) {
      requiredInputIdentities.add(identity);
      requiredAnchorIdentities.add(
        _anchorIdentity(input.pool, input.actionIndex, input.nullifier),
      );
    }
  }
  for (final input in transparentInputs) {
    final count = countByPool[SpendPool.transparent]!;
    final identity = _locationIdentity(
      SpendPool.transparent,
      input.actionIndex,
    );
    if (input.actionIndex >= count ||
        !inputIdentities.add(identity) ||
        input.valueZat == 0) {
      throw const FormatException();
    }
    inputTotals[SpendPool.transparent] =
        inputTotals[SpendPool.transparent]! + input.valueZat;
    if (inputTotals[SpendPool.transparent]! > _maximumMoney) {
      throw const FormatException();
    }
    requiredInputIdentities.add(identity);
  }

  final signatureIdentities = <String>{};
  for (final location in requiredSignatures) {
    final count = countByPool[location.pool];
    if (count == null ||
        location.actionIndex >= count ||
        !signatureIdentities.add(
          _locationIdentity(location.pool, location.actionIndex),
        )) {
      throw const FormatException();
    }
  }
  if (!_sameSet(signatureIdentities, requiredInputIdentities) ||
      resourceUsage.requiredSignatures != requiredSignatures.length) {
    throw const FormatException();
  }

  if (scope case DependentSpendScope scope) {
    final allowed = scope.allowedAnchorUpdates
        .map(
          (update) => _anchorIdentity(
            update.pool,
            update.actionIndex,
            update.nullifier,
          ),
        )
        .toSet();
    if (!_sameSet(allowed, requiredAnchorIdentities)) {
      throw const FormatException();
    }
  }

  final outputTotals = {for (final pool in requiredPools) pool: 0};
  final outputIdentities = <String>{};
  final outputCounts = {for (final pool in requiredPools) pool: 0};
  var computedExternalPayment = 0;
  var nonownedExternalPayment = 0;
  for (final output in outputs) {
    final actionCount = countByPool[output.pool];
    if (actionCount == null) throw const FormatException();
    final outputBound = actionCount;
    if (output.actionIndex >= outputBound ||
        !outputIdentities.add(
          _locationIdentity(output.pool, output.actionIndex),
        )) {
      throw const FormatException();
    }
    outputCounts[output.pool] = outputCounts[output.pool]! + 1;
    if (outputCounts[output.pool]! > outputBound) throw const FormatException();
    outputTotals[output.pool] = outputTotals[output.pool]! + output.amountZat;
    if (outputTotals[output.pool]! > _maximumMoney) {
      throw const FormatException();
    }
    if (output.role != SpendOutputRole.ownedInternal) {
      computedExternalPayment += output.amountZat;
    }
    if (output.role == SpendOutputRole.externalPayment ||
        output.role == SpendOutputRole.claimedOwnPayment) {
      nonownedExternalPayment += output.amountZat;
    }
  }
  for (final opaque in opaqueZeroOutputs) {
    final actionCount = countByPool[opaque.pool];
    if (actionCount == null ||
        outputCounts[opaque.pool]! + opaque.count > actionCount) {
      throw const FormatException();
    }
  }
  if (computedExternalPayment > _maximumMoney ||
      nonownedExternalPayment > _maximumMoney ||
      computedExternalPayment != externalPaymentZat ||
      nonownedExternalPayment + feeZat != externalDebitZat) {
    throw const FormatException();
  }

  if (hasSapling) {
    // This count bounds the projection only. Native verification establishes
    // each opaque counterpart's same-Action ownership and memo predicates.
    final positiveRequiredOrchardInputs = inputs
        .where(
          (input) =>
              input.pool == SpendPool.orchard &&
              input.valueZat > 0 &&
              input.authorization == SpendInputAuthorization.required,
        )
        .length;
    final saplingCount = countByPool[SpendPool.sapling]!;
    final saplingOutputs = outputCounts[SpendPool.sapling]!;
    final maxSapling = saplingInputs > saplingOutputs
        ? saplingInputs
        : saplingOutputs;
    for (var index = 0; index < saplingInputs; index++) {
      if (!inputIdentities.contains(
        _locationIdentity(SpendPool.sapling, index),
      )) {
        throw const FormatException();
      }
    }
    for (var index = 0; index < saplingOutputs; index++) {
      if (!outputIdentities.contains(
        _locationIdentity(SpendPool.sapling, index),
      )) {
        throw const FormatException();
      }
    }
    if (maxSapling != saplingCount ||
        inputTotals[SpendPool.sapling]! == 0 ||
        outputTotals[SpendPool.sapling]! > inputTotals[SpendPool.sapling]! ||
        opaqueZeroOutputs.any(
          (opaque) =>
              opaque.pool != SpendPool.orchard ||
              opaque.count > positiveRequiredOrchardInputs,
        ) ||
        outputs.any(
          (output) =>
              output.addressKind == SpendAddressKind.tex ||
              (output.role == SpendOutputRole.externalPayment &&
                  (output.pool == SpendPool.sapling ||
                      output.pool == SpendPool.orchard ||
                      (output.pool == SpendPool.ironwood &&
                          output.amountZat == 0))),
        )) {
      throw const FormatException();
    }
  }

  final balances = <SpendPool, SpendPoolBalance>{};
  for (final balance in poolBalances) {
    if (balances.containsKey(balance.pool) ||
        balance.inputZat != inputTotals[balance.pool] ||
        balance.outputZat != outputTotals[balance.pool] ||
        (balance.pool == SpendPool.orchard && balance.netZat < 0)) {
      throw const FormatException();
    }
    balances[balance.pool] = balance;
  }
  if (balances.length != requiredPools.length) {
    throw const FormatException();
  }
  final totalInput = balances.values.fold(
    0,
    (sum, item) => sum + item.inputZat,
  );
  final totalOutput = balances.values.fold(
    0,
    (sum, item) => sum + item.outputZat,
  );
  final totalNet = balances.values.fold(0, (sum, item) => sum + item.netZat);
  if (totalInput > _maximumMoney ||
      totalOutput > _maximumMoney ||
      totalInput != totalOutput + feeZat ||
      totalNet != feeZat) {
    throw const FormatException();
  }
}

Map<String, dynamic> _object(Object? value) {
  if (value is! Map || value.keys.any((key) => key is! String)) {
    throw const FormatException();
  }
  return Map<String, dynamic>.from(value);
}

void _requireKeys(Map<String, dynamic> value, Set<String> expected) {
  if (value.length != expected.length || !value.keys.every(expected.contains)) {
    throw const FormatException();
  }
}

List<dynamic> _boundedList(
  Object? value,
  int maximum, {
  bool nonEmpty = false,
}) {
  if (value is! List || value.length > maximum || (nonEmpty && value.isEmpty)) {
    throw const FormatException();
  }
  return value;
}

int _uint(Object? value, int maximum) {
  if (value is! int || value < 0 || value > maximum) {
    throw const FormatException();
  }
  return value;
}

int _signed(Object? value, int magnitude) {
  if (value is! int || value < -magnitude || value > magnitude) {
    throw const FormatException();
  }
  return value;
}

List<int> _bytes(Object? value, int length) {
  if (value is! List ||
      value.length != length ||
      value.any((byte) => byte is! int || byte < 0 || byte > 255)) {
    throw const FormatException();
  }
  return List<int>.unmodifiable(value.cast<int>());
}

List<int> _bytesOneOf(Object? value, Set<int> lengths) {
  if (value is! List ||
      !lengths.contains(value.length) ||
      value.any((byte) => byte is! int || byte < 0 || byte > 255)) {
    throw const FormatException();
  }
  return List<int>.unmodifiable(value.cast<int>());
}

SpendNetwork _network(Object? value) => switch (value) {
  'mainnet' => SpendNetwork.mainnet,
  'testnet' => SpendNetwork.testnet,
  _ => throw const FormatException(),
};

SpendPool _pool(Object? value) => switch (value) {
  'transparent' => SpendPool.transparent,
  'sapling' => SpendPool.sapling,
  'orchard' => SpendPool.orchard,
  'ironwood' => SpendPool.ironwood,
  _ => throw const FormatException(),
};

SpendInputAddressSource _inputAddressSource(Object? value) => switch (value) {
  'standard' => SpendInputAddressSource.standard,
  'one_time' => SpendInputAddressSource.oneTime,
  'refund' => SpendInputAddressSource.refund,
  _ => throw const FormatException(),
};

SpendInputAuthorization _inputAuthorization(Object? value) => switch (value) {
  'required' => SpendInputAuthorization.required,
  'preauthorized_dummy' => SpendInputAuthorization.preauthorizedDummy,
  _ => throw const FormatException(),
};

SpendOutputRole _outputRole(Object? value) => switch (value) {
  'external_payment' => SpendOutputRole.externalPayment,
  'owned_external_payment' => SpendOutputRole.ownedExternalPayment,
  'owned_internal' => SpendOutputRole.ownedInternal,
  'claimed_own_payment' => SpendOutputRole.claimedOwnPayment,
  _ => throw const FormatException(),
};

SpendAddressKind _addressKind(Object? value) => switch (value) {
  'unified' => SpendAddressKind.unified,
  'sapling' => SpendAddressKind.sapling,
  'transparent' => SpendAddressKind.transparent,
  'tex' => SpendAddressKind.tex,
  'quantum_safe' => SpendAddressKind.quantumSafe,
  _ => throw const FormatException(),
};

SpendReceiverKind _receiverKind(Object? value) => switch (value) {
  'transparent' => SpendReceiverKind.transparent,
  'sapling' => SpendReceiverKind.sapling,
  'orchard' => SpendReceiverKind.orchard,
  'quantum_safe' => SpendReceiverKind.quantumSafe,
  _ => throw const FormatException(),
};

String _locationIdentity(SpendPool pool, int actionIndex) =>
    '${pool.index}:$actionIndex';

String _anchorIdentity(SpendPool pool, int actionIndex, List<int> nullifier) =>
    '${_locationIdentity(pool, actionIndex)}:${_hexBytes(nullifier)}';

String _hexBytes(List<int> bytes) =>
    bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

bool _sameSet(Set<String> left, Set<String> right) =>
    left.length == right.length && left.containsAll(right);

bool _sameBytes(List<int> left, List<int> right) {
  if (left.length != right.length) return false;
  for (var index = 0; index < left.length; index++) {
    if (left[index] != right[index]) return false;
  }
  return true;
}
