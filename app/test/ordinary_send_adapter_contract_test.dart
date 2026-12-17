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
  final corpus = independentAdapterCorpus('ordinary-send-review.json');
  final proof = corpus['binding_proof'] as Map<String, dynamic>;
  final cases = (corpus['cases'] as List).cast<Map<String, dynamic>>();
  final expected = <String>{
    'valid',
    'wrong_member_schema',
    'wrong_binding',
    'missing_ownership_claim',
    'conflicting_fee_flag',
    'oversized_geometry',
    'status_33',
  };
  test(
    'ordinary-send corpus keeps every mutation and its live binding proof',
    () {
      expect(corpus['public_fixture'], isTrue);
      expect(corpus['normalized_fields'], isEmpty);
      expect(cases.map((value) => value['id']).toSet(), expected);
      final valid =
          cases.singleWhere((value) => value['id'] == 'valid')['review'] as Map;
      for (final field in [
        'review_binding',
        'operation_id',
        'request_digest',
        'account_commitment',
        'member_count',
      ]) {
        expect(valid[field], proof[field], reason: field);
      }
      final members = (valid['content'] as Map)['members'] as List;
      for (var index = 0; index < members.length; index++) {
        final member = members[index] as Map;
        final bound = (proof['members'] as List)[index] as Map;
        expect(member['ordinal'], bound['ordinal']);
        for (final field in ['request_id', 'request_digest', 'review_hash']) {
          expect((member['review'] as Map)[field], bound[field], reason: field);
        }
      }
    },
  );
  for (final id in expected.where((id) => id != 'status_33')) {
    test('ordinary-send Dart adapter: $id', () {
      final value = cases.singleWhere((value) => value['id'] == id);
      NativeSigningRoundReview parse() => NativeSigningRoundReview.fromNative(
        value['review'],
        expectedBinding: proof['review_binding'] as String,
      );
      if (id == 'valid') {
        final parsed = parse();
        expect(parsed.purpose, NativeSigningRoundPurpose.payment);
        expect(parsed.members, hasLength(1));
        expect(parsed.reviewBinding, proof['review_binding']);
      } else if (id == 'conflicting_fee_flag') {
        // The Rust strict readback refuses this before native delivers JSON.
        expect(parse().members, hasLength(1));
      } else {
        expect(parse, throwsFormatException);
      }
    });
  }
  for (final platform in ['Android', 'iOS']) {
    test(
      'ordinary-send Dart adapter: $platform status_33 retains refusal without a review',
      () async {
        final value = cases.singleWhere((value) => value['id'] == 'status_33');
        expect(value['status'], 33);
        NativeSigningRoundReview.fromNative(
          value['review'],
          expectedBinding: proof['review_binding'] as String,
        );
        const channel = MethodChannel('com.keplr.vizor.vault/native');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        final calls = <String>[];
        final id = 'ab' * 32;
        final handle = 'cd' * 32;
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
          expect((call.arguments as Map)['id'], id);
          expect((call.arguments as Map)['handle'], handle);
          if (platform == 'Android') {
            throw PlatformException(code: 'vault_pq_transparent_not_owned');
          }
          // NativeBridge.sharedSpendError returns this dictionary on iOS.
          return {
            'version': 1,
            'kind': 'sharedSpend',
            'id': id,
            'phase': 'error',
            'result': {'code': 'pq_transparent_not_owned'},
          };
        });
        addTearDown(() => mockCredentialMethods(messenger, channel, null));
        final client = PlatformSigningRoundClient(
          selectedContext: fixtureWalletContext,
          credentialOperations: const TerminalCredentialRunner(),
        );
        final session = await client.start(id);
        expect(session.handle, handle);
        await expectLater(
          client.acknowledgeRoundScanHidden(session.id, session.handle),
          throwsA(
            isA<NativeFailure>().having(
              (failure) => failure.code,
              'code',
              'pq_transparent_not_owned',
            ),
          ),
        );
        expect(calls, ['startSigningScan', 'acknowledgeSigningScanHidden']);
      },
    );
  }
}
