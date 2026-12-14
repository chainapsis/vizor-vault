import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';

import 'support/credential_terminal_fixture.dart';
import 'support/wallet_context_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final corpus = jsonDecode(
    File('../fixtures/adapter-contracts/batch-review.json').readAsStringSync(),
  ) as Map<String, dynamic>;
  final proof = corpus['binding_proof'] as Map<String, dynamic>;
  final cases = (corpus['cases'] as List).cast<Map<String, dynamic>>();
  const ids = {
    'valid',
    'wrong_member_schema',
    'wrong_binding',
    'member_count',
    'member_order',
    'expected_prefix_mismatch',
    'projected_prefix_mismatch',
    'conflicting_fee_flag',
    'oversized_geometry',
    'status_26',
  };
  test(
    'batch corpus retains a real predecessor and two distinct current members',
    () {
      expect(corpus['public_fixture'], isTrue);
      expect(corpus['normalized_fields'], isEmpty);
      expect(cases, hasLength(10));
      expect(cases.map((value) => value['id']).toSet(), ids);
      final valid =
          cases.singleWhere((value) => value['id'] == 'valid')['review'] as Map;
      for (final field in [
        'review_binding',
        'operation_id',
        'manifest_digest',
        'round_index',
        'first_ordinal',
        'end_ordinal',
        'expected_prefix_digest',
        'projected_prefix_digest',
      ]) {
        expect(valid[field], proof[field], reason: field);
      }
      expect(valid['round_index'], 1);
      expect(valid['roundCount'], 2);
      expect(
        (corpus['predecessor_review'] as Map)['projected_prefix_digest'],
        proof['expected_prefix_digest'],
      );
      final members = (valid['content'] as Map)['members'] as List;
      expect(members, hasLength(2));
      expect(
        (members[0] as Map)['review']['request_digest'],
        isNot((members[1] as Map)['review']['request_digest']),
      );
      for (var index = 0; index < 2; index++) {
        final member = members[index] as Map;
        final bound = (proof['members'] as List)[index] as Map;
        expect(member['global_ordinal'], bound['global_ordinal']);
        for (final field in ['request_id', 'request_digest', 'review_hash']) {
          expect((member['review'] as Map)[field], bound[field], reason: field);
        }
      }
    },
  );
  for (final id in ids.where((id) => id != 'status_26')) {
    test('batch Dart projection: $id', () {
      final value = cases.singleWhere((value) => value['id'] == id);
      NativeSigningRoundReview parse() => NativeSigningRoundReview.fromNative(
        value['review'],
        expectedBinding: proof['review_binding'] as String,
      );
      if (const {
        'valid',
        'expected_prefix_mismatch',
        'projected_prefix_mismatch',
      }.contains(id)) {
        // Rust owns prefix meaning; Dart checks the shape of its already-validated projection.
        final parsed = parse();
        expect(parsed.members, hasLength(2));
        expect(parsed.roundIndex, 1);
        expect(
          parsed.projectedPrefixDigest,
          (value['review'] as Map)['projected_prefix_digest'],
        );
      } else {
        expect(parse, throwsFormatException);
      }
    });
  }
  for (final platform in ['Android', 'iOS']) {
    test(
      'batch status 26 preserves the existing $platform rejection',
      () async {
        final value = cases.singleWhere((value) => value['id'] == 'status_26');
        expect(value['status'], 26);
        final expectedCode = platform == 'Android'
            ? 'native'
            : 'round_continuation_unavailable';
        const channel = MethodChannel('com.keplr.vizor.vault/native');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final calls = <String>[];
        final id = 'ab' * 32, handle = 'cd' * 32;
        mockCredentialMethods(messenger, channel, (call) async {
          calls.add(call.method);
          if (call.method == 'startSigningScan') {
            return {
              'version': 1,
              'id': id,
              'handle': handle,
              'phase': 'scanning',
              'replacementCandidate': false,
              'signingRound': true,
            };
          }
          expect(call.method, 'acknowledgeSigningScanHidden');
          if (platform == 'Android') {
            throw PlatformException(code: 'vault_native');
          }
          return {
            'version': 1,
            'kind': 'sharedSpend',
            'id': id,
            'phase': 'error',
            'result': {'code': 'round_continuation_unavailable'},
          };
        });
        addTearDown(() => mockCredentialMethods(messenger, channel, null));
        final client = PlatformSigningRoundClient(
          selectedContext: fixtureWalletContext,
          credentialOperations: const TerminalCredentialRunner(),
        );
        final session = await client.start(id);
        await expectLater(
          client.acknowledgeRoundScanHidden(session.id, session.handle),
          throwsA(
            isA<NativeFailure>().having(
              (failure) => failure.code,
              'code',
              expectedCode,
            ),
          ),
        );
        expect(calls, ['startSigningScan', 'acknowledgeSigningScanHidden']);
      },
    );
  }
}
