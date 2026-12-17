import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';

import 'support/credential_terminal_fixture.dart';
import 'support/wallet_context_fixture.dart';
import 'support/independent_adapter_fixtures.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final corpus = independentAdapterCorpus('batch-review.json');
  final proof = corpus['binding_proof'] as Map<String, dynamic>;
  final cases = (corpus['cases'] as List).cast<Map<String, dynamic>>();
  const ids = {
    'valid',
    'wrong_member_schema',
    'wrong_binding',
    'member_count',
    'member_order',
    'request_digest_mismatch',
    'account_commitment_mismatch',
    'conflicting_fee_flag',
    'oversized_geometry',
  };
  test(
    'batch corpus retains a real predecessor and two distinct current members',
    () {
      expect(corpus['public_fixture'], isTrue);
      expect(corpus['normalized_fields'], isEmpty);
      expect(cases, hasLength(9));
      expect(cases.map((value) => value['id']).toSet(), ids);
      final valid =
          cases.singleWhere((value) => value['id'] == 'valid')['review'] as Map;
      for (final field in [
        'review_binding',
        'operation_id',
        'request_digest',
        'network',
        'account_commitment',
        'member_count',
      ]) {
        expect(valid[field], proof[field], reason: field);
      }
      expect(valid['schema_version'], 1);
      expect(valid['profile'], 'signing_request');
      expect(valid['member_count'], 2);
      expect(
        (corpus['predecessor_review'] as Map)['operation_id'],
        isNot(valid['operation_id']),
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
        expect(member['ordinal'], bound['ordinal']);
        for (final field in ['request_id', 'request_digest', 'review_hash']) {
          expect((member['review'] as Map)[field], bound[field], reason: field);
        }
      }
    },
  );
  for (final id in ids) {
    test('batch Dart projection: $id', () {
      final value = cases.singleWhere((value) => value['id'] == id);
      NativeSigningRoundReview parse() => NativeSigningRoundReview.fromNative(
        value['review'],
        expectedBinding: proof['review_binding'] as String,
      );
      if (const {'valid', 'request_digest_mismatch'}.contains(id)) {
        // Rust owns Hreq meaning; Dart preserves its bounded immutable projection.
        final parsed = parse();
        expect(parsed.members, hasLength(2));
        expect(parsed.memberCount, 2);
        expect(
          parsed.requestDigest,
          (value['review'] as Map)['request_digest'],
        );
      } else if (const {
        'member_count',
        'member_order',
        'conflicting_fee_flag',
      }.contains(id)) {
        // The Rust strict readback refuses these before native delivers JSON.
        expect(parse().purpose, NativeSigningRoundPurpose.payment);
      } else {
        expect(parse, throwsFormatException);
      }
    });
  }
  for (final platform in ['Android', 'iOS']) {
    test(
      'batch status 26 preserves the existing $platform rejection',
      () async {
        // Transport-only refusal control. The current independent producer no
        // longer exports this continuation case; status retirement is separate.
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
