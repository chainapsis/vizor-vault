import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/spend_review.dart';

import 'support/independent_adapter_fixtures.dart';

// Derive one-field mutations from the immutable public captures. Their
// parent case ids stay explicit: these are not replacement golden captures.
typedef Mutation = (String, List<Object>, Object?);

void main() {
  final exported = <Map<String, Object?>>[];
  final exportPath = Platform.environment['VAULT_SEMANTIC_MUTATION_OUTPUT'];
  void record(String id, Map<String, dynamic> review, String binding) {
    if (exportPath == null) return;
    var rejected = false;
    try {
      NativeSigningRoundReview.fromNative(review, expectedBinding: binding);
    } on FormatException {
      rejected = true;
    }
    exported.add({
      'id': id,
      'review': review,
      'binding': binding,
      'dartRejected': rejected,
    });
  }

  tearDownAll(() {
    if (exportPath != null) {
      File(exportPath).writeAsStringSync(
        jsonEncode({'publicFixture': true, 'cases': exported}),
      );
    }
  });
  Map<String, dynamic> corpus(String name) =>
      independentAdapterCorpus('$name-review.json');
  Map<String, dynamic> valid(Map<String, dynamic> family) =>
      (family['cases'] as List).cast<Map<String, dynamic>>().singleWhere(
            (value) => value['id'] == 'valid',
          )['review']
          as Map<String, dynamic>;
  for (final name in ['ordinary-send', 'batch', 'voting', 'pq']) {
    final historical = jsonDecode(
      File('../fixtures/adapter-contracts/$name-review.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    for (final family
        in (historical['families'] as List? ?? [historical])
            .cast<Map<String, dynamic>>()) {
      test(
        'historical $name/${family['family'] ?? 'single'} schema 2 is refused',
        () {
          final review = valid(family);
          expect(review['schema_version'], 2);
          expect(
            () => NativeSigningRoundReview.fromNative(
              review,
              expectedBinding: review['review_binding'] as String,
            ),
            throwsFormatException,
          );
        },
      );
    }
    final root = corpus(name);
    if (root['public_fixture'] != true ||
        (root['normalized_fields'] as List).isNotEmpty) {
      throw StateError('Expected the immutable public corpus');
    }
    for (final family
        in (root['families'] as List? ?? [root]).cast<Map<String, dynamic>>()) {
      test(
        'current $name/${family['family'] ?? 'single'} unmodified capture parses',
        () {
          final review = valid(family);
          expect(review['schema_version'], 1);
          NativeSigningRoundReview.fromNative(
            review,
            expectedBinding: review['review_binding'] as String,
          );
        },
      );
      for (final entry
          in (family['cases'] as List).cast<Map<String, dynamic>>()) {
        record(
          '$name/${family['family'] ?? 'single'}/${entry['id']}',
          entry['review'] as Map<String, dynamic>,
          (family['binding_proof'] as Map)['review_binding'] as String,
        );
      }
    }
  }
  final ordinary = valid(corpus('ordinary-send'));
  final batch = valid(corpus('batch'));
  final voting = valid(
    (corpus('voting')['families'] as List)
        .cast<Map<String, dynamic>>()
        .singleWhere((family) => family['family'] == 'multi'),
  );
  final pq = valid(
    (corpus('pq')['families'] as List).cast<Map<String, dynamic>>().singleWhere(
      (family) => family['family'] == 'send',
    ),
  );
  final member = <Object>['content', 'members', 0, 'review'];
  final second = <Object>['content', 'members', 1, 'review'];
  final envelope = <Object>['content', 'members', 0];
  final common = <Mutation>[
    ('outer schema', ['schema_version'], 2),
    ('former outer schema', ['schema_version'], 3),
    ('outer profile', ['profile'], 'signing_round_v1'),
    ('outer unknown network', ['network'], 'unknown'),
    ('outer account digest', ['account_commitment'], '11'),
    ('outer operation digest', ['operation_id'], '11'),
    ('outer request digest', ['request_digest'], '11'),
    ('outer binding digest', ['review_binding'], '11'),
    (
      'geometry zero bytes',
      ['projected_response_geometry', 'canonical_bytes'],
      0,
    ),
    (
      'geometry zero frames',
      ['projected_response_geometry', 'fragment_count'],
      0,
    ),
    for (final key in [
      'roundCount',
      'final_round',
      'expected_prefix_digest',
      'first_ordinal',
      'end_ordinal',
    ])
      ('retired outer field $key', [key], 0),
  ];
  final payment = <Mutation>[
    ('content unknown field', ['content', 'unexpected'], true),
    ('member envelope unknown field', [...envelope, 'unexpected'], true),
    ('member review unknown field', [...member, 'unexpected'], true),
    ('member schema', [...member, 'schema_version'], 2),
    ('former member schema', [...member, 'schema_version'], 3),
    ('member count', ['content', 'members'], <Object>[]),
    ('member change flag type', [...envelope, 'change_index_unusual'], 1),
    ('member fee flag type', [...member, 'fee_above_standard'], 1),
    ('member change type', [...member, 'change_index_unusual'], 1),
    ('member unknown network', [...member, 'network'], 'unknown'),
    ('aggregate fee flag type', ['content', 'fee_above_standard'], 1),
    ('aggregate change flag type', ['content', 'change_index_unusual'], 1),
    ('aggregate fee negative', ['content', 'fee_zat'], -1),
    ('aggregate fee string', ['content', 'fee_zat'], '20000'),
    ('aggregate fee upper bound', ['content', 'fee_zat'], 2100000000000001),
    ('aggregate leaving negative', ['content', 'total_leaving_zat'], -1),
    (
      'aggregate leaving upper bound',
      ['content', 'total_leaving_zat'],
      2100000000000001,
    ),
    ('input unknown pool', [...member, 'inputs', 0, 'pool'], 'unknown'),
    (
      'input unknown source',
      [...member, 'inputs', 0, 'address_source'],
      'unknown',
    ),
    (
      'input unknown authorization',
      [...member, 'inputs', 0, 'authorization'],
      'unknown',
    ),
    ('input unknown field', [...member, 'inputs', 0, 'unexpected'], true),
    ('input action index type', [...member, 'inputs', 0, 'action_index'], '0'),
    ('input amount negative', [...member, 'inputs', 0, 'value_zat'], -1),
    ('input nullifier digest', [...member, 'inputs', 0, 'nullifier'], '11'),
    (
      'input randomized key digest',
      [...member, 'inputs', 0, 'randomized_key'],
      '11',
    ),
    (
      'opaque unknown pool',
      [...member, 'opaque_zero_outputs', 0, 'pool'],
      'unknown',
    ),
    (
      'opaque duplicate pool',
      [...member, 'opaque_zero_outputs', 1, 'pool'],
      'orchard',
    ),
    ('opaque zero count', [...member, 'opaque_zero_outputs', 0, 'count'], 0),
    (
      'opaque count above uint32',
      [...member, 'opaque_zero_outputs', 0, 'count'],
      4294967296,
    ),
    ('opaque count type', [...member, 'opaque_zero_outputs', 0, 'count'], '1'),
    (
      'opaque unknown field',
      [...member, 'opaque_zero_outputs', 0, 'unexpected'],
      true,
    ),
    ('pool unknown name', ['content', 'pools', 0, 'pool'], 'unknown'),
    ('pool input type', ['content', 'pools', 0, 'input_zat'], '0'),
    ('pool owned type', ['content', 'pools', 0, 'owned_output_zat'], '0'),
    ('pool external type', ['content', 'pools', 0, 'external_output_zat'], '0'),
    ('pool net invalid decimal', ['content', 'pools', 0, 'net_zat'], 'invalid'),
    ('pool unknown field', ['content', 'pools', 0, 'unexpected'], true),
    for (final (name, value) in <(String, Object?)>[
      ('parent_ordinal', '0'),
      ('pool', 'unknown'),
      ('action_index', '0'),
      ('value_zat', '1'),
      ('unexpected', true),
    ])
      (
        'intermediate $name schema',
        ['content', 'verified_intermediates'],
        [
          {
            'parent_ordinal': 0,
            'pool': 'orchard',
            'action_index': 0,
            'value_zat': 1,
            name: value,
          },
        ],
      ),
  ];
  final vote = <Mutation>[
    ('voting name empty', ['content', 'round_name'], ''),
    ('voting name too long', ['content', 'round_name'], 'x' * 385),
    ('voting round id digest', ['content', 'round_id'], '11'),
    (
      'voting snapshot above uint32',
      ['content', 'snapshot_height'],
      4294967296,
    ),
    ('voting hotkey empty', ['content', 'hotkey_address'], ''),
    ('voting hotkey too long', ['content', 'hotkey_address'], 'x' * 129),
    ('voting receiver shape', ['content', 'hotkey_receiver'], '11'),
    (
      'voting raw amount above money',
      ['content', 'raw_amount_zat'],
      2100000000000001,
    ),
    ('voting ballots zero', ['content', 'ballot_count'], 0),
    ('voting ballots above cap', ['content', 'ballot_count'], 168000001),
    ('voting content unknown field', ['content', 'unexpected'], true),
    ('voting member count', ['content', 'members'], <Object>[]),
    ('voting member schema', [...member, 'schema_version'], 2),
    ('voting member unknown field', [...member, 'unexpected'], true),
    for (final key in [
      'request_id',
      'request_digest',
      'review_hash',
      'account_commitment',
      'round_id',
      'effect_hash',
      'shielded_sighash',
      'context_digest',
    ])
      ('voting member $key digest', [...member, key], '11'),
    ('voting member unknown network', [...member, 'network'], 'unknown'),
    (
      'voting member branch above uint32',
      [...member, 'consensus_branch_id'],
      4294967296,
    ),
    ('voting member ballots zero', [...member, 'ballot_count'], 0),
    ('voting member ballots above cap', [...member, 'ballot_count'], 168000001),
    (
      'voting member total overflow',
      [...member, 'raw_amount_zat'],
      9223372036854775807,
    ),
  ];

  Map<String, dynamic> derive(
    String parent,
    Map<String, dynamic> review,
    Mutation mutation,
  ) {
    final (name, path, value) = mutation;
    final binding = review['review_binding'] as String;
    // Prove the unmodified parent still parses before changing one field.
    NativeSigningRoundReview.fromNative(review, expectedBinding: binding);
    final copy = jsonDecode(jsonEncode(review)) as Map<String, dynamic>;
    dynamic target = copy;
    for (final key in path.take(path.length - 1)) {
      target = target[key];
    }
    target[path.last] = value;
    expect(
      copy,
      isNot(equals(review)),
      reason: 'Mutation must change its parent',
    );
    record('$parent/derived:$name', copy, binding);
    return copy;
  }

  void rejects(
    String parent,
    Map<String, dynamic> review,
    List<Mutation> mutations,
  ) {
    final binding = review['review_binding'] as String;
    test('$parent unmodified capture parses', () {
      expect(review['schema_version'], 1);
      final parsed = NativeSigningRoundReview.fromNative(
        review,
        expectedBinding: binding,
      );
      expect(parsed.reviewBinding, binding);
      final foreign =
          (binding.startsWith('0') ? '1' : '0') + binding.substring(1);
      expect(
        () => NativeSigningRoundReview.fromNative(
          review,
          expectedBinding: foreign,
        ),
        throwsFormatException,
      );
    });
    for (final mutation in mutations) {
      test('$parent derived mutation: ${mutation.$1}', () {
        final copy = derive(parent, review, mutation);
        expect(
          () => NativeSigningRoundReview.fromNative(
            copy,
            expectedBinding: binding,
          ),
          throwsFormatException,
          reason: 'Dart must reject this malformed display projection',
        );
      });
    }
  }

  // Rust rejects these edits before export, and Dart no longer re-decides
  // them (34172d38b): crates/vault-mobile/src/round_api/producer_proof_tests.rs
  // rows 01 (member count), 03 (ordinals), 04 (PQ member count), 06 (member
  // network), 07 (input sources and dummies), 09 (fee warning), 13 (pool set),
  // 15 (title scalars), 19–20 (member identity), 21–23 (voting amounts and
  // signatures). Inject them after export to verify exactly what Dart projects.
  void projects(
    String parent,
    Map<String, dynamic> review,
    Mutation mutation,
    void Function(NativeSigningRoundReview) verify,
  ) {
    test('$parent derived mutation: ${mutation.$1}', () {
      final copy = derive(parent, review, mutation);
      final binding = review['review_binding'] as String;
      final parsed = NativeSigningRoundReview.fromNative(
        copy,
        expectedBinding: binding,
      );
      expect(parsed.reviewBinding, binding);
      verify(parsed);
    });
  }

  projects('ordinary-send/valid', ordinary, (
    'pool Sapling without input',
    ['content', 'pools', 0, 'pool'],
    'sapling',
  ), (round) => expect(round.pools.first.pool, SpendPool.sapling));
  const voteParent = 'voting/multi/valid';
  void retainsFirstVotingMember(NativeSigningRoundReview round) {
    final original = voting['content']['members'][0]['review'] as Map;
    final first = round.voting!.members.first;
    expect(first.reviewHashHex, original['review_hash']);
    expect(first.delegatedAmountZat, original['delegated_amount_zat']);
  }

  projects(voteParent, voting, (
    'voting delegated contradiction',
    ['content', 'delegated_amount_zat'],
    1,
  ), (round) => expect(round.voting!.delegatedAmountZat, 1));
  projects(voteParent, voting, (
    'voting member raw quantization',
    [...member, 'raw_amount_zat'],
    1,
  ), (round) => expect(round.voting!.members.first.rawAmountZat, 1));
  projects(voteParent, voting, (
    'voting member delegated quantization',
    [...member, 'delegated_amount_zat'],
    1,
  ), (round) => expect(round.voting!.members.first.delegatedAmountZat, 1));
  // Dart retains the displayed member and does not project signatures.
  // Rust verifies the single Ironwood signature at action 0 (row 22).
  for (final (name, key, value) in <(String, String, Object)>[
    ('pool', 'pool', 'orchard'),
    ('action', 'action_index', 1),
    ('keys', 'unexpected', true),
  ]) {
    projects(voteParent, voting, (
      'voting member signature $name',
      [...member, 'required_signatures', 0, key],
      value,
    ), (round) => retainsFirstVotingMember(round));
  }
  projects(voteParent, voting, (
    'voting member no signature',
    [...member, 'required_signatures'],
    <Object>[],
  ), (round) => retainsFirstVotingMember(round));
  for (final (parent, review) in [
    ('ordinary-send/valid', ordinary),
    ('batch/valid', batch),
    (voteParent, voting),
    ('pq/send/valid', pq),
  ]) {
    projects(parent, review, (
      'outer member count zero',
      ['member_count'],
      0,
    ), (round) => expect(round.memberCount, 0));
  }
  SpendReview ordinaryMember(NativeSigningRoundReview round) =>
      round.members.first.review.review;
  projects('ordinary-send/valid', ordinary, (
    'member ordinal',
    [...envelope, 'ordinal'],
    1,
  ), (round) => expect(round.members.first.ordinal, 1));
  projects(
    'ordinary-send/valid',
    ordinary,
    ('aggregate fee flag conflict', ['content', 'fee_above_standard'], true),
    (round) {
      expect(round.feeAboveStandard, isTrue);
      expect(ordinaryMember(round).feeAboveStandard, isFalse);
    },
  );
  projects(
    'ordinary-send/valid',
    ordinary,
    (
      'input source requires Ironwood',
      [...member, 'inputs', 0, 'address_source'],
      'refund',
    ),
    (round) {
      final input = ordinaryMember(round).inputs[0];
      expect(input.pool, isNot(SpendPool.ironwood));
      expect(input.addressSource, SpendInputAddressSource.refund);
    },
  );
  projects('ordinary-send/valid', ordinary, (
    'input dummy nonzero',
    [...member, 'inputs', 2, 'value_zat'],
    1,
  ), (round) => expect(ordinaryMember(round).inputs[2].valueZat, 1));
  projects(
    'ordinary-send/valid',
    ordinary,
    (
      'input dummy nonstandard source',
      [...member, 'inputs', 2, 'address_source'],
      'refund',
    ),
    (round) {
      final input = ordinaryMember(round).inputs[2];
      expect(input.authorization, SpendInputAuthorization.preauthorizedDummy);
      expect(input.addressSource, SpendInputAddressSource.refund);
    },
  );
  projects('batch/valid', batch, (
    'member order',
    ['content', 'members', 0, 'ordinal'],
    2,
  ), (round) => expect(round.members.first.ordinal, 2));
  projects(
    'batch/valid',
    batch,
    ('mixed payment network', [...second, 'network'], 'testnet'),
    (round) {
      expect(round.network, SpendNetwork.mainnet);
      expect(round.members[1].review.review.network, SpendNetwork.testnet);
    },
  );
  projects(voteParent, voting, (
    'voting name forbidden control',
    ['content', 'round_name'],
    'a\nb',
  ), (round) => expect(round.voting!.roundName, 'a\nb'));
  projects(voteParent, voting, (
    'voting member ordinal',
    [...envelope, 'ordinal'],
    1,
  ), (round) => expect(round.voting!.members.first.ordinal, 1));
  projects(
    voteParent,
    voting,
    (
      'voting member mixed account',
      [...second, 'account_commitment'],
      '11' * 32,
    ),
    (round) {
      expect(round.voting!.members[1].accountCommitmentHex, '11' * 32);
    },
  );
  projects(voteParent, voting, (
    'voting member mixed branch',
    [...second, 'consensus_branch_id'],
    0,
  ), (round) => expect(round.voting!.members[1].consensusBranchId, 0));
  projects(voteParent, voting, (
    'voting member conflicting round',
    [...member, 'round_id'],
    '11' * 32,
  ), (round) => expect(round.voting!.members.first.roundIdHex, '11' * 32));
  projects(voteParent, voting, (
    'voting member conflicting name',
    [...member, 'round_name'],
    'different',
  ), (round) => expect(round.voting!.members.first.roundName, 'different'));
  projects(voteParent, voting, (
    'voting member conflicting snapshot',
    [...member, 'snapshot_height'],
    0,
  ), (round) => expect(round.voting!.members.first.snapshotHeight, 0));
  projects(voteParent, voting, (
    'voting member conflicting hotkey',
    [...member, 'hotkey_address'],
    'different',
  ), (round) => expect(round.voting!.members.first.hotkeyAddress, 'different'));
  projects(
    voteParent,
    voting,
    (
      'voting member conflicting receiver',
      [...member, 'hotkey_receiver'],
      '11' * 43,
    ),
    (round) {
      expect(round.voting!.members.first.hotkeyReceiverHex, '11' * 43);
    },
  );

  rejects('ordinary-send/valid', ordinary, [...common, ...payment]);
  rejects('batch/valid', batch, common);
  rejects(voteParent, voting, [...common, ...vote]);
  rejects('pq/send/valid', pq, [
    ...common,
    ('content unknown field', ['content', 'unexpected'], true),
    ('fee string', ['content', 'fee_zat'], '0'),
    ('total above money', ['content', 'total_leaving_zat'], 2100000000000001),
  ]);
}
