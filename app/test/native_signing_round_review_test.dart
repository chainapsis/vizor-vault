import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/qr/response_limits.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/core/review/signing_review_keys.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';
import 'package:vizor_vault/core/review/spend_review.dart';

import 'support/shared_spend_fixture_service.dart';
import 'support/signing_round_display_fixtures.dart';
import 'support/independent_adapter_fixtures.dart';

const _id = 'abababababababababababababababababababababababababababababababab';

// Historical native C ABI transparent continuation snapshot. Original signing
// bytes and hashes remain unchanged and establish refusal/provenance only.
final String _ownedTransparentReviewSource = File(
  '../fixtures/app/signing_round_owned_transparent_review.json',
).readAsStringSync();

Map<String, dynamic> _ownedTransparentReview() =>
    jsonDecode(_ownedTransparentReviewSource) as Map<String, dynamic>;

void _prepareRoundSession(RecordingSharedSpendService service) {
  service.prepareAdoptedSession(
    SharedSpendScanSession.fromUnifiedReply({
      'version': 1,
      'id': _id,
      'handle': sharedSpendFixtureHandle,
      'phase': 'scanning',

      'replacementCandidate': false,
      'signingRound': true,
    }, _id),
  );
}

// Bind these native projections to the coordinated current-wire producer output.
// Historical fee-only snapshots remain historical evidence, not current hashes.
Map<String, dynamic> _expectRustProjection(
  String filename, {
  required String expectedProjectionSha256,
}) {
  final path = '../fixtures/app/$filename';
  final metadata = jsonDecode(
    File('../fixtures/app/wire-compaction-provenance.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  expect(metadata['publicFixturesOnly'], isTrue);
  expect(metadata['factsEdited'], isFalse);
  final projection = (metadata['files'] as List).singleWhere(
    // The frozen publication records the fixture's original location.
    (row) => row['path'] == 'app/test/fixtures/$filename',
  ) as Map<String, dynamic>;
  final checksum = Process.runSync('python3', [
    '-c',
    'import hashlib, pathlib, sys; print(hashlib.sha256(pathlib.Path(sys.argv[1]).read_bytes()).hexdigest())',
    path,
  ]);
  expect(checksum.exitCode, 0, reason: checksum.stderr.toString());
  expect((checksum.stdout as String).trim(), expectedProjectionSha256);
  expect(projection['sha256'], expectedProjectionSha256);
  expect(File(path).lengthSync(), projection['bytes']);
  return projection;
}

void main() {
  test('payment review is bounded independently of the wire member limit', () {
    NativeSigningRoundReview parse(int count) {
      final source = independentReviewCapture('ordinary-send-review.json');
      final content = source['content'] as Map;
      final member = (content['members'] as List).single as Map;
      source['member_count'] = count;
      content['members'] = [
        for (var i = 0; i < count; i++) {...member, 'ordinal': i},
      ];
      content['fee_zat'] *= count;
      content['total_leaving_zat'] *= count;
      for (final pool in content['pools'] as List) {
        pool['input_zat'] *= count;
        pool['owned_output_zat'] *= count;
        pool['external_output_zat'] *= count;
        pool['net_zat'] = (int.parse(pool['net_zat']) * count).toString();
      }
      return NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      );
    }

    const limit = ResponseLimits.maximumMembers;
    expect(parse(47).members, hasLength(47));
    expect(() => parse(48), throwsFormatException);
    // The serialized review reaches its byte limit before the wire member cap.
    expect(() => parse(limit), throwsFormatException);
    expect(() => parse(limit + 1), throwsFormatException);
  });

  TestWidgetsFlutterBinding.ensureInitialized();
  test('historical mixed producer fixture keeps provenance and is refused unchanged', () {
    final bytes = File(
      '../fixtures/app/signing_round_one_time_mixed_review.json',
    ).readAsBytesSync();
    final provenance = jsonDecode(
      File(
        '../fixtures/app/signing_round_one_time_mixed_review.provenance.json',
      ).readAsStringSync(),
    ) as Map<String, dynamic>;
    final projection = _expectRustProjection(
      'signing_round_one_time_mixed_review.json',
      expectedProjectionSha256:
          '26eb8d3f120e934e53c986c4f95b82eb315092b51ec2e4538cf223aff6faf542',
    );
    expect(projection['sha256'], provenance['sha256']);
    expect(provenance['source'], 'wire-compaction-provenance.json');
    expect(provenance['publicFixturesOnly'], isTrue);
    final source = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
    final member =
        ((source['content'] as Map)['members'] as List).single['review'] as Map;
    expect((member['inputs'] as List).map((input) => input['address_source']), [
      'refund',
      'one_time',
      'standard',
    ]);
    expect((member['inputs'] as List).map((input) => input['value_zat']), [
      120000,
      100000,
      110000,
    ]);
    expect(member['external_payment_zat'], 250000);
    expect(member['fee_zat'], 15000);
    expect(member['external_debit_zat'], 265000);
    expect(
      () => NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: source['review_binding'] as String,
      ),
      throwsFormatException,
    );
    // Fresh mixed-source producer acceptance requires a new exporter. Do not
    // relabel these frozen schema-2 bytes as a current producer DTO.
  });

  test('round members preserve mixed sources and reject missing or unknown provenance', () {
    Map<String, dynamic> fixture() => jsonDecode(
      jsonEncode(
        repeatIndependentRoundMembers(
          RecordingSharedSpendService().defaultRoundReview(_id),
          count: 2,
        ),
      ),
    ) as Map<String, dynamic>;
    Map<String, dynamic> member(Map<String, dynamic> source, int index) =>
        ((source['content'] as Map)['members'] as List)[index]['review']
            as Map<String, dynamic>;
    final mixed = fixture();
    (member(mixed, 0)['inputs'] as List).singleWhere(
      (input) => input['authorization'] == 'required',
    )['address_source'] = 'one_time';
    (member(mixed, 1)['inputs'] as List).singleWhere(
      (input) => input['authorization'] == 'required',
    )['address_source'] = 'refund';
    final decoded = NativeSigningRoundReview.fromNative(
      mixed,
      expectedBinding: mixed['review_binding'] as String,
    );
    expect(
      decoded.members.map(
        (item) => item.review.review.inputs
            .singleWhere(
              (input) =>
                  input.authorization == SpendInputAuthorization.required,
            )
            .addressSource,
      ),
      [SpendInputAddressSource.oneTime, SpendInputAddressSource.refund],
    );
    for (final bad in [null, 'unknown']) {
      final source = fixture();
      final input = (member(source, 0)['inputs'] as List).singleWhere(
        (input) => input['authorization'] == 'required',
      ) as Map<String, dynamic>;
      if (bad == null) {
        input.remove('address_source');
      } else {
        input['address_source'] = bad;
      }
      expect(
        () => NativeSigningRoundReview.fromNative(
          source,
          expectedBinding: source['review_binding'] as String,
        ),
        throwsFormatException,
      );
    }
  });

  test(
    'refuses unchanged schema-2 producer JSON with its original provenance',
    () {
      final bytes = File('../fixtures/app/signing_round_schema2_review.json')
          .readAsBytesSync();
      final provenance = jsonDecode(
        File('../fixtures/app/signing_round_schema2_review.provenance.json')
            .readAsStringSync(),
      ) as Map<String, dynamic>;
      final projection = _expectRustProjection(
        'signing_round_schema2_review.json',
        expectedProjectionSha256:
            '21d2bf8efdc2ecb23bc43312eca1ed764189abda5e3be08409570d490695c55b',
      );
      expect(projection['sha256'], provenance['sha256']);
      final source = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
      expect(source['schema_version'], 2);
      expect(
        () => NativeSigningRoundReview.fromNative(
          source,
          expectedBinding: source['review_binding'] as String,
        ),
        throwsFormatException,
      );
    },
  );

  test('decodes exact current producer DTO and rejects missing or retired authority fields', () {
    final source = independentReviewCapture('ordinary-send-review.json');
    NativeSigningRoundReview parse(Map<String, dynamic> value) =>
        NativeSigningRoundReview.fromNative(
          value,
          expectedBinding: source['review_binding'] as String,
        );
    final review = parse(source);
    expect(source.length, 11);
    expect(source['schema_version'], 1);
    expect(source['profile'], 'signing_request');
    expect(review.memberCount, 1);
    expect(review.requestDigest, source['request_digest']);
    expect(review.projectedResponseFragments, 1);
    for (final field in source.keys) {
      expect(
        () => parse(Map<String, dynamic>.from(source)..remove(field)),
        throwsFormatException,
        reason: field,
      );
    }
    for (final field in [
      'manifest_digest',
      'round_index',
      'roundCount',
      'first_ordinal',
      'end_ordinal',
      'expected_prefix_digest',
      'projected_prefix_digest',
      'final_round',
    ]) {
      expect(
        () => parse({...source, field: null}),
        throwsFormatException,
        reason: field,
      );
    }
    for (final count in [0, -1, 1.0, true, ResponseLimits.maximumMembers + 1]) {
      expect(
        () => parse({...source, 'member_count': count}),
        throwsFormatException,
      );
    }
  });

  test('synthetic ordinary geometry enforces the primary fragment limit', () {
    final source = independentReviewCapture('ordinary-send-review.json');
    const limit = ResponseLimits.ordinaryResponseFrames;
    for (final count in [1, 12, 13, limit, limit + 1]) {
      NativeSigningRoundReview parse() => NativeSigningRoundReview.fromNative({
        ...source,
        'projected_response_geometry': {
          ...source['projected_response_geometry'] as Map<String, dynamic>,
          'fragment_count': count,
        },
      }, expectedBinding: source['review_binding'] as String);
      if (count <= limit) {
        expect(parse().projectedResponseFragments, count);
      } else {
        expect(parse, throwsFormatException);
      }
    }
  });

  test('unknown purpose has no response limits', () {
    for (final purpose in [
      null,
      1,
      '',
      'unknown',
      'pq_transparent ',
      'PQ_TRANSPARENT',
      'voting',
    ]) {
      expect(() => ResponseLimits.forReview(purpose), throwsFormatException);
    }
  });

  test('current purpose selects byte and primary-frame admission bounds', () {
    for (final (name, family, bytes, frames) in [
      (
        'ordinary-send-review.json',
        null,
        ResponseLimits.ordinaryResponseBytes,
        ResponseLimits.ordinaryResponseFrames,
      ),
      (
        'voting-review.json',
        'single',
        ResponseLimits.ordinaryResponseBytes,
        ResponseLimits.ordinaryResponseFrames,
      ),
      (
        'pq-review.json',
        'send',
        ResponseLimits.pqResponseBytes,
        ResponseLimits.pqResponseFrames,
      ),
    ]) {
      final source = independentReviewCapture(name, family: family);
      NativeSigningRoundReview parse(int byteCount, int frameCount) =>
          NativeSigningRoundReview.fromNative({
            ...source,
            'projected_response_geometry': {
              'canonical_bytes': byteCount,
              'fragment_count': frameCount,
              'max_qr_side': null,
              'qr_payload_bytes': null,
            },
          }, expectedBinding: source['review_binding'] as String);
      // Synthetic adapter cap controls, not a re-export or encoder proof.
      expect(parse(bytes, frames).projectedResponseBytes, bytes);
      expect(
        parse(
          bytes,
          (bytes + ResponseLimits.responseFragmentBytes - 1) ~/
              ResponseLimits.responseFragmentBytes,
        ).projectedResponseBytes,
        bytes,
      );
      for (final (byteCount, frameCount) in [
        (bytes + 1, frames),
        (bytes, frames + 1),
        (0, 1),
        (1, 0),
      ]) {
        expect(() => parse(byteCount, frameCount), throwsFormatException);
      }
    }
  });

  test(
    'retains already validated intermediate facts immutably for review details',
    () {
      final service = RecordingSharedSpendService(canonicalRound: true);
      final source = service.roundReview(_id);
      final content = Map<String, dynamic>.from(source['content'] as Map);
      content['verified_intermediates'] = [
        {
          'parent_ordinal': 0,
          'pool': 'ironwood',
          'action_index': 2,
          'value_zat': 990000,
        },
      ];
      source['content'] = content;
      final review = NativeSigningRoundReview.fromNative(
        source,
        expectedBinding: sharedSpendFixtureHandle,
      );
      expect(review.intermediates.single.parentOrdinal, 0);
      expect(review.intermediates.single.pool, SpendPool.ironwood);
      expect(review.intermediates.single.actionIndex, 2);
      expect(review.intermediates.single.valueZat, 990000);
      expect(() => review.intermediates.clear(), throwsUnsupportedError);
    },
  );

  test(
    'decodes the strict canonical round review and aggregate facts',
    () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      addTearDown(service.dispose);
      _prepareRoundSession(service);

      final outcome = await service.acknowledgeRoundScanHidden(
        _id,
        sharedSpendFixtureHandle,
      );

      expect(outcome, isA<SharedRoundReviewed>());
      final ready = (outcome as SharedRoundReviewed).ready;
      expect(ready, isA<SharedRoundReviewReady>());
      final review = ready.review;
      expect(review.operationId, _id);
      expect(review.members, hasLength(1));
      expect(review.members.single.review.review.schemaVersion, 1);
      expect(review.members.single.review.review.transparentInputs, isEmpty);
      expect(review.externalOutgoingZat, 200000);
      expect(review.feeZat, 10000);
      expect(review.totalLeavingZat, 210000);
      expect(review.projectedResponseFragments, 2);
    },
  );

  test(
    'uses only opaque app identifiers in the hidden acknowledgement',
    () async {
      final service = RecordingSharedSpendService(canonicalRound: true)
        ..installChannel();
      addTearDown(service.dispose);
      _prepareRoundSession(service);

      await service.acknowledgeRoundScanHidden(_id, sharedSpendFixtureHandle);

      final call = service.channelCalls.single;
      expect(call.method, 'acknowledgeSigningScanHidden');
      expect(call.arguments, {
        'version': 1,
        'id': _id,
        'handle': sharedSpendFixtureHandle,
      });
    },
  );

  test(
    'freezes ordered members and rejects fee, network and account drift',
    () {
      final source = repeatIndependentRoundMembers(
        RecordingSharedSpendService().defaultRoundReview(_id),
        count: 2,
      );
      final content = source['content'] as Map<String, dynamic>;
      final members = content['members'] as List;
      // Give the two fixture members independent mutable review maps.
      for (final item in members) {
        item['review'] = Map<String, dynamic>.of(
          item['review'] as Map<String, dynamic>,
        );
      }
      members.first['review']['fee_above_standard'] = true;
      content['fee_above_standard'] = true;
      NativeSigningRoundReview decode(Map<String, dynamic> value) =>
          NativeSigningRoundReview.fromNative(
            value,
            expectedBinding: value['review_binding'] as String,
          );

      final review = decode(source);
      expect(review.members.map((item) => item.ordinal), [0, 1]);
      expect(
        review.members.map((item) => item.review.review.feeAboveStandard),
        [true, false],
      );
      expect(review.feeAboveStandard, isTrue);
      expect(
        review.feeZat,
        review.members.fold(0, (sum, item) => sum + item.review.review.feeZat),
      );
      expect(() => review.members.removeLast(), throwsUnsupportedError);
      for (final mutate in <void Function(Map<String, dynamic>, List)>[
        (content, members) => content['fee_above_standard'] = false,
        (content, members) => content.remove('fee_above_standard'),
        (content, members) => content['fee_above_standard'] = 1,
        (content, members) =>
            members.first['review']['fee_above_standard'] = 'true',
        (content, members) => members.last['ordinal'] = 0,
        (content, members) => members.last['review']['network'] =
            members.first['review']['network'] == 'testnet'
            ? 'mainnet'
            : 'testnet',
        (content, members) =>
            members.last['review']['account_commitment'] = 'ff' * 32,
      ]) {
        final invalid = jsonDecode(jsonEncode(source)) as Map<String, dynamic>;
        final invalidContent = invalid['content'] as Map<String, dynamic>;
        mutate(invalidContent, invalidContent['members'] as List);
        expect(() => decode(invalid), throwsFormatException);
      }
    },
  );

  test('rejects mistyped fees and unknown wrapper fields', () async {
    final service = RecordingSharedSpendService();
    addTearDown(service.dispose);
    final review = service.roundReview(_id);

    expect(
      () => NativeSigningRoundReview.fromNative({
        ...review,
        'content': {
          ...review['content'] as Map<String, dynamic>,
          'fee_zat': '10001',
        },
      }, expectedBinding: sharedSpendFixtureHandle),
      throwsFormatException,
    );
    expect(
      () => NativeSigningRoundReview.fromNative({
        ...review,
        'native_handle': '00' * 32,
      }, expectedBinding: sharedSpendFixtureHandle),
      throwsFormatException,
    );
    expect(
      () => NativeSigningRoundReview.fromNative({
        ...review,
        'schema_version': 3,
      }, expectedBinding: sharedSpendFixtureHandle),
      throwsFormatException,
    );
  });

  test(
    'enforces family response bytes and refuses retired round authority',
    () {
      final service = RecordingSharedSpendService();
      final source = service.roundReview(_id);
      final geometry = Map<String, dynamic>.from(
        source['projected_response_geometry'] as Map,
      );

      final atResponseLimit = NativeSigningRoundReview.fromNative({
        ...source,
        'projected_response_geometry': {
          ...geometry,
          'canonical_bytes': ResponseLimits.ordinaryResponseBytes,
        },
      }, expectedBinding: sharedSpendFixtureHandle);
      expect(
        atResponseLimit.projectedResponseBytes,
        ResponseLimits.ordinaryResponseBytes,
      );
      expect(
        () => NativeSigningRoundReview.fromNative({
          ...source,
          'projected_response_geometry': {
            ...geometry,
            'canonical_bytes': ResponseLimits.ordinaryResponseBytes + 1,
          },
        }, expectedBinding: sharedSpendFixtureHandle),
        throwsFormatException,
      );
      expect(
        () => NativeSigningRoundReview.fromNative({
          ...source,
          'expected_prefix_digest': '90' * 32,
        }, expectedBinding: sharedSpendFixtureHandle),
        throwsFormatException,
      );
      expect(
        () => NativeSigningRoundReview.fromNative({
          ...source,
          'round_index': 1,
        }, expectedBinding: sharedSpendFixtureHandle),
        throwsFormatException,
      );
      expect(
        () => NativeSigningRoundReview.fromNative({
          ...source,
          'round_index': 1,
          'roundCount': 2,
          'final_round': true,
          'expected_prefix_digest': '90' * 32,
        }, expectedBinding: sharedSpendFixtureHandle),
        throwsFormatException,
      );
    },
  );

  test('voting review enforces the round member limit', () {
    final service = RecordingSharedSpendService();
    NativeSigningRoundReview parse(int count) =>
        NativeSigningRoundReview.fromNative(
          service.votingRoundReview(_id, memberCount: count),
          expectedBinding: sharedSpendFixtureHandle,
        );

    const limit = ResponseLimits.maximumMembers;
    expect(parse(limit).voting?.members, hasLength(limit));
    expect(() => parse(limit + 1), throwsFormatException);
  });

  test('decodes voting totals and rejects member or context drift', () {
    final service = RecordingSharedSpendService();
    final source = service.votingRoundReview(_id);
    final review = NativeSigningRoundReview.fromNative(
      source,
      expectedBinding: sharedSpendFixtureHandle,
    );

    expect(review.purpose, NativeSigningRoundPurpose.votingDelegation);
    expect(review.voting?.roundName, 'Community grants round 9');
    expect(review.voting?.rawAmountZat, 26000000);
    expect(review.voting?.delegatedAmountZat, 25000000);
    expect(review.voting?.ballotCount, 2);
    expect(review.voting?.members, hasLength(2));

    final content = Map<String, dynamic>.from(source['content'] as Map);
    final independentlyQuantizedMembers = (content['members'] as List).map((
      value,
    ) {
      final envelope = Map<String, dynamic>.from(value as Map);
      return {
        ...envelope,
        'review': {
          ...Map<String, dynamic>.from(envelope['review'] as Map),
          'raw_amount_zat': 24000000,
          'delegated_amount_zat': 12500000,
          'ballot_count': 1,
        },
      };
    }).toList();
    final independentlyQuantized = NativeSigningRoundReview.fromNative({
      ...source,
      'content': {
        ...content,
        'raw_amount_zat': 48000000,
        'delegated_amount_zat': 25000000,
        'ballot_count': 2,
        'members': independentlyQuantizedMembers,
      },
    }, expectedBinding: sharedSpendFixtureHandle);
    expect(independentlyQuantized.voting?.rawAmountZat, 48000000);
    expect(independentlyQuantized.voting?.delegatedAmountZat, 25000000);
    expect(independentlyQuantized.voting?.ballotCount, 2);
    // Synthetic post-export edits exercise projection only. Rust rejects the
    // inconsistent totals before the native owner can publish a review.
    final projected = NativeSigningRoundReview.fromNative({
      ...source,
      'content': {
        ...content,
        'raw_amount_zat': 48000001,
        'delegated_amount_zat': 25000001,
      },
    }, expectedBinding: sharedSpendFixtureHandle);
    expect(projected.voting?.rawAmountZat, 48000001);
    expect(projected.voting?.delegatedAmountZat, 25000001);
    final members = (content['members'] as List)
        .map((value) => Map<String, dynamic>.from(value as Map))
        .toList();
    final secondReview = Map<String, dynamic>.from(members[1]['review'] as Map)
      ..['hotkey_receiver'] = '46' * 43;
    members[1] = {...members[1], 'review': secondReview};
    expect(
      () => NativeSigningRoundReview.fromNative({
        ...source,
        'content': {...content, 'members': members},
      }, expectedBinding: sharedSpendFixtureHandle),
      throwsFormatException,
    );

    final branchMembers = (content['members'] as List)
        .map((value) => Map<String, dynamic>.from(value as Map))
        .toList();
    final secondBranchReview = Map<String, dynamic>.from(
      branchMembers[1]['review'] as Map,
    )..['consensus_branch_id'] = 0xc8e71056;
    branchMembers[1] = {...branchMembers[1], 'review': secondBranchReview};
    expect(
      () => NativeSigningRoundReview.fromNative({
        ...source,
        'content': {...content, 'members': branchMembers},
      }, expectedBinding: sharedSpendFixtureHandle),
      throwsFormatException,
    );
  });

  test('voting review rejects unknown fields and mistyped member amounts', () {
    final service = RecordingSharedSpendService();
    final source = service.votingRoundReview(_id, memberCount: 1);
    final content = Map<String, dynamic>.from(source['content'] as Map);
    final envelope = Map<String, dynamic>.from(
      (content['members'] as List).single as Map,
    );
    final member = Map<String, dynamic>.from(envelope['review'] as Map);

    expect(member['schema_version'], isA<int>().having((v) => v, 'version', 1));
    for (final invalid in <Object?>[0, 2, 3, 1.0, 2.0, '1', true, null]) {
      expect(
        () => NativeSigningRoundReview.fromNative({
          ...source,
          'content': {
            ...content,
            'members': [
              {
                ...envelope,
                'review': {...member, 'schema_version': invalid},
              },
            ],
          },
        }, expectedBinding: sharedSpendFixtureHandle),
        throwsFormatException,
        reason: 'schema_version = $invalid',
      );
    }
    expect(
      () => NativeSigningRoundReview.fromNative({
        ...source,
        'content': {...content, 'opening': '00'},
      }, expectedBinding: sharedSpendFixtureHandle),
      throwsFormatException,
    );
    expect(
      () => NativeSigningRoundReview.fromNative({
        ...source,
        'content': {
          ...content,
          'raw_amount_zat': 25000000,
          'members': [
            {
              ...envelope,
              'review': {...member, 'raw_amount_zat': 25000000.0},
            },
          ],
        },
      }, expectedBinding: sharedSpendFixtureHandle),
      throwsFormatException,
    );
  });

  test('review content and geometry require exactly the generated keys', () {
    for (final (name, family, contentKeys) in [
      ('ordinary-send-review.json', null, paymentReviewContentKeys),
      ('batch-review.json', null, paymentReviewContentKeys),
      ('voting-review.json', 'single', votingReviewContentKeys),
      ('voting-review.json', 'multi', votingReviewContentKeys),
    ]) {
      final source = independentReviewCapture(name, family: family);
      NativeSigningRoundReview parse(Map<String, dynamic> review) =>
          NativeSigningRoundReview.fromNative(
            review,
            expectedBinding: source['review_binding'] as String,
          );
      expect(parse(source).memberCount, source['member_count']);
      for (final (field, keys) in [
        ('content', contentKeys),
        ('projected_response_geometry', projectedResponseGeometryKeys),
      ]) {
        final original = source[field] as Map<String, dynamic>;
        expect(original.keys.toSet(), keys);
        for (final key in keys) {
          expect(
            () => parse({...source, field: Map.of(original)..remove(key)}),
            throwsFormatException,
            reason: '$name $family $field.$key',
          );
        }
        expect(
          () => parse({
            ...source,
            field: {...original, 'unexpected': null},
          }),
          throwsFormatException,
          reason: '$name $family $field',
        );
      }
    }
  });

  test('voting member requires exactly the generated Rust keys', () {
    final service = RecordingSharedSpendService();
    final source = service.votingRoundReview(_id, memberCount: 1);
    final content = Map<String, dynamic>.from(source['content'] as Map);
    final envelope = Map<String, dynamic>.from(
      (content['members'] as List).single as Map,
    );
    final member = Map<String, dynamic>.from(envelope['review'] as Map);
    NativeSigningRoundReview parse(Map<String, dynamic> review) =>
        NativeSigningRoundReview.fromNative({
          ...source,
          'content': {
            ...content,
            'members': [
              {...envelope, 'review': review},
            ],
          },
        }, expectedBinding: sharedSpendFixtureHandle);

    expect(source.keys.toSet(), signingReviewEnvelopeKeys);
    expect(member.keys.toSet(), votingMemberReviewKeys);
    expect(parse(member).memberCount, 1);
    for (final key in votingMemberReviewKeys) {
      expect(
        () => parse(Map<String, dynamic>.from(member)..remove(key)),
        throwsFormatException,
        reason: key,
      );
    }
    expect(() => parse({...member, 'pczt': 'private'}), throwsFormatException);
  });

  test('voting review rejects ballot counts above the native bound', () {
    final service = RecordingSharedSpendService();
    final source = service.votingRoundReview(_id, memberCount: 1);
    final content = Map<String, dynamic>.from(source['content'] as Map);
    final envelope = Map<String, dynamic>.from(
      (content['members'] as List).single as Map,
    );
    final member = Map<String, dynamic>.from(envelope['review'] as Map);
    const maximumBallots = ResponseLimits.maximumBallots;
    const maximumDelegated = ResponseLimits.maximumMoney;
    const overflowingBallots = 1475739525897;
    const wrappedDelegated = 2948384;

    final atLimit = NativeSigningRoundReview.fromNative({
      ...source,
      'content': {
        ...content,
        'raw_amount_zat': maximumDelegated,
        'delegated_amount_zat': maximumDelegated,
        'ballot_count': maximumBallots,
        'members': [
          {
            ...envelope,
            'review': {
              ...member,
              'raw_amount_zat': maximumDelegated,
              'delegated_amount_zat': maximumDelegated,
              'ballot_count': maximumBallots,
            },
          },
        ],
      },
    }, expectedBinding: sharedSpendFixtureHandle);
    expect(atLimit.voting?.ballotCount, maximumBallots);

    expect(
      () => NativeSigningRoundReview.fromNative({
        ...source,
        'content': {
          ...content,
          'raw_amount_zat': wrappedDelegated,
          'delegated_amount_zat': wrappedDelegated,
          'ballot_count': overflowingBallots,
          'members': [
            {
              ...envelope,
              'review': {
                ...member,
                'raw_amount_zat': wrappedDelegated,
                'delegated_amount_zat': wrappedDelegated,
                'ballot_count': overflowingBallots,
              },
            },
          ],
        },
      }, expectedBinding: sharedSpendFixtureHandle),
      throwsFormatException,
    );
  });

  test('voting review enforces round-name controls and address bytes', () {
    final service = RecordingSharedSpendService();
    final source = service.votingRoundReview(_id, memberCount: 1);
    final content = Map<String, dynamic>.from(source['content'] as Map);

    for (final rune in const [
      0x00,
      0x0a,
      0x0b,
      0x0c,
      0x0d,
      0x85,
      0x61c,
      1,
      0xad,
      0x200b,
      0x200c,
      0x200d,
      0x2060,
      0xfeff,
      0xffff,
      0xe000,
      0x200e,
      0x200f,
      0x2028,
      0x2029,
      0x202a,
      0x202b,
      0x202c,
      0x202d,
      0x202e,
      0x2066,
      0x2067,
      0x2068,
      0x2069,
    ]) {
      expect(
        () => NativeSigningRoundReview.fromNative({
          ...source,
          'content': {
            ...content,
            'round_name': 'Round${String.fromCharCode(rune)}name',
          },
        }, expectedBinding: sharedSpendFixtureHandle),
        throwsFormatException,
        reason: 'U+${rune.toRadixString(16).padLeft(4, '0')}',
      );
    }

    Map<String, dynamic> withAddress(String address) {
      final members = (content['members'] as List).map((value) {
        final envelope = Map<String, dynamic>.from(value as Map);
        return {
          ...envelope,
          'review': {
            ...Map<String, dynamic>.from(envelope['review'] as Map),
            'hotkey_address': address,
          },
        };
      }).toList();
      return {
        ...source,
        'content': {...content, 'hotkey_address': address, 'members': members},
      };
    }

    final atLimit = NativeSigningRoundReview.fromNative(
      withAddress('a' * 128),
      expectedBinding: sharedSpendFixtureHandle,
    );
    expect(utf8.encode(atLimit.voting!.hotkeyAddress), hasLength(128));
    expect(
      () => NativeSigningRoundReview.fromNative(
        withAddress('a' * 129),
        expectedBinding: sharedSpendFixtureHandle,
      ),
      throwsFormatException,
    );
  });

  test('refuses historical owned-transparent continuation without rewriting its facts', () {
    _expectRustProjection(
      'signing_round_owned_transparent_review.json',
      expectedProjectionSha256:
          '8b5d0e60033c5350d1185a6a08c89ee40bcd1a96e88044e67f075918ce63ff31',
    );
    final review = _ownedTransparentReview();
    final content = review['content'] as Map;
    final member = (content['members'] as List).single['review'] as Map;
    expect(member['transparent_inputs'], hasLength(1));
    expect(member['external_payment_zat'], 75000);
    expect(member['fee_zat'], 10000);
    expect(member['external_debit_zat'], 85000);
    expect(
      () => NativeSigningRoundReview.fromNative(
        review,
        expectedBinding: review['review_binding'] as String,
      ),
      throwsFormatException,
    );
  });

  test(
    'aggregates verified shielding and internal movement across members',
    () {
      final service = RecordingSharedSpendService(canonicalRound: true);
      addTearDown(service.dispose);
      for (final count in [1, 2, 3]) {
        final shieldingSource = shieldingRoundMembersForDisplay(
          service.defaultRoundReview(_id),
          count: count,
        );
        final shielding = NativeSigningRoundReview.fromNative(
          shieldingSource,
          expectedBinding: shieldingSource['review_binding'] as String,
        );

        expect(shielding.allMembersShielding, isTrue);
        expect(shielding.hasExternalPayment, isFalse);
        expect(shielding.shieldedValueIncreaseZat, count * 90000);
      }

      final moveSource = internalMoveRoundMembersForDisplay(
        service.defaultRoundReview(_id),
        count: 2,
      );
      final move = NativeSigningRoundReview.fromNative(
        moveSource,
        expectedBinding: moveSource['review_binding'] as String,
      );
      expect(move.allMembersShielding, isFalse);
      expect(move.allMembersInternalMove, isTrue);
      expect(move.internalOutputZat, 2 * 990000);
    },
  );

  test('classifies a zero-value external payment by its verified role', () {
    final service = RecordingSharedSpendService(canonicalRound: true);
    addTearDown(service.dispose);
    final source = zeroExternalPaymentRoundMembersForDisplay(
      service.defaultRoundReview(_id),
      count: 2,
    );
    final review = NativeSigningRoundReview.fromNative(
      source,
      expectedBinding: source['review_binding'] as String,
    );

    expect(review.externalOutgoingZat, 0);
    expect(review.hasExternalPayment, isTrue);
    expect(review.allMembersInternalMove, isFalse);
    expect(
      review.members.every(
        (member) =>
            member.review.review.payments.single.role ==
                SpendOutputRole.externalPayment &&
            member.review.review.payments.single.amountZat == 0,
      ),
      isTrue,
    );
  });

  test('keeps owned-external payment value in round payment totals', () {
    final historical = jsonDecode(
      File('../fixtures/app/output-roles/self-mainnet.native-review.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    expect(historical['schema_version'], 2);
    expect(
      () => NativeSigningRoundReview.fromNative(
        historical,
        expectedBinding: historical['review_binding'] as String,
      ),
      throwsFormatException,
    );

    // Current synthetic presentation facts, like spend_review_fixtures' self
    // case. This does not convert the historical producer DTO or prove signing.
    final service = RecordingSharedSpendService(canonicalRound: true);
    addTearDown(service.dispose);
    final source = service.defaultRoundReview(_id);
    final content = source['content'] as Map<String, dynamic>;
    final member =
        (content['members'] as List).single['review'] as Map<String, dynamic>;
    final payment = (member['outputs'] as List)
        .cast<Map<String, dynamic>>()
        .singleWhere((output) => output['role'] == 'external_payment');
    final amount = payment['amount_zat'] as int;
    payment['role'] = 'owned_external_payment';
    member['external_debit_zat'] = member['fee_zat'];
    content['total_leaving_zat'] = content['fee_zat'];
    final pool = (content['pools'] as List)
        .cast<Map<String, dynamic>>()
        .singleWhere((pool) => pool['pool'] == payment['pool']);
    pool['external_output_zat'] = (pool['external_output_zat'] as int) - amount;
    pool['owned_output_zat'] = (pool['owned_output_zat'] as int) + amount;
    pool['net_zat'] =
        ((pool['input_zat'] as int) - (pool['owned_output_zat'] as int))
            .toString();
    final single = NativeSigningRoundReview.fromNative(
      source,
      expectedBinding: source['review_binding'] as String,
    );
    final memberAmount = single.members.single.review.review.externalPaymentZat;

    expect(memberAmount, greaterThan(0));
    expect(memberAmount, amount);
    expect(single.memberCount, 1);
    expect(single.members.map((member) => member.ordinal), [0]);
    expect(single.externalOutgoingZat, 0);
    expect(single.paymentOutputZat, amount);

    final repeatedSource = repeatIndependentRoundMembers(source, count: 2);
    final repeated = NativeSigningRoundReview.fromNative(
      repeatedSource,
      expectedBinding: repeatedSource['review_binding'] as String,
    );
    expect(repeated.memberCount, 2);
    expect(repeated.members.map((member) => member.ordinal), [0, 1]);
    expect(repeated.externalOutgoingZat, 0);
    expect(repeated.paymentOutputZat, amount * 2);
  });
}
