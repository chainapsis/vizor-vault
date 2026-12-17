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
  final corpus = independentAdapterCorpus('voting-review.json');
  final families = (corpus['families'] as List).cast<Map<String, dynamic>>();
  test(
    'voting corpus retains both public camera captures without normalization',
    () {
      expect(corpus['schema'], 'vault.voting-review-adapter-contract.v1');
      expect(corpus['public_fixture'], isTrue);
      expect(corpus['normalized_fields'], isEmpty);
      expect(families.map((family) => family['family']), ['single', 'multi']);
    },
  );
  for (final family in families) {
    final name = family['family'] as String;
    final proof = family['binding_proof'] as Map<String, dynamic>;
    final cases = (family['cases'] as List).cast<Map<String, dynamic>>();
    final ids = {
      'valid',
      'wrong_member_schema',
      'wrong_binding',
      'member_count',
      if (name == 'multi') 'member_order',
      'round_context_conflict',
      'snapshot_conflict',
      'hotkey_conflict',
      'raw_total_conflict',
      'delegated_total_conflict',
      'oversized_geometry',
      'status_30',
    };
    test(
      '$name voting capture retains live identity and member commitments',
      () {
        expect(cases, hasLength(ids.length));
        expect(cases.map((value) => value['id']).toSet(), ids);
        final valid =
            cases.singleWhere((value) => value['id'] == 'valid')['review']
                as Map;
        for (final field in [
          'review_binding',
          'operation_id',
          'request_digest',
          'member_count',
        ]) {
          expect(valid[field], proof[field], reason: field);
        }
        expect(valid['purpose'], 'voting_delegation');
        expect(valid['schema_version'], 1);
        expect(valid['profile'], 'signing_request');
        expect(valid['member_count'], name == 'single' ? 1 : 2);
        expect(valid.containsKey('expected_prefix_digest'), isFalse);
        final members = (valid['content'] as Map)['members'] as List;
        expect(members, hasLength(name == 'single' ? 1 : 2));
        if (name == 'multi') {
          expect(
            (members[0] as Map)['review']['request_digest'],
            isNot((members[1] as Map)['review']['request_digest']),
          );
        }
        for (var index = 0; index < members.length; index++) {
          final member = members[index] as Map;
          final bound = (proof['members'] as List)[index] as Map;
          expect(member['ordinal'], bound['ordinal']);
          for (final field in ['request_id', 'request_digest', 'review_hash']) {
            expect(
              (member['review'] as Map)[field],
              bound[field],
              reason: field,
            );
          }
        }
      },
    );
    for (final id in ids.where((id) => id != 'status_30')) {
      test('$name voting Dart projection: $id', () {
        final value = cases.singleWhere((value) => value['id'] == id);
        NativeSigningRoundReview parse() => NativeSigningRoundReview.fromNative(
          value['review'],
          expectedBinding: proof['review_binding'] as String,
        );
        // Rust rejects total conflicts before export (producer_row_23_voting_totals).
        if (const {
          'valid',
          'raw_total_conflict',
          'delegated_total_conflict',
        }.contains(id)) {
          final parsed = parse();
          expect(parsed.isVoting, isTrue);
          expect(parsed.voting!.members, hasLength(name == 'single' ? 1 : 2));
          expect(
            parsed.voting!.rawAmountZat,
            (value['review'] as Map)['content']['raw_amount_zat'],
          );
          expect(
            parsed.voting!.delegatedAmountZat,
            (value['review'] as Map)['content']['delegated_amount_zat'],
          );
        } else if ((name == 'multi' &&
                const {'member_count', 'member_order'}.contains(id)) ||
            const {
              'round_context_conflict',
              'snapshot_conflict',
              'hotkey_conflict',
            }.contains(id)) {
          // The Rust strict readback refuses these before native delivers JSON.
          expect(parse().isVoting, isTrue);
        } else {
          expect(parse, throwsFormatException);
        }
      });
    }
    for (final platform in ['Android', 'iOS']) {
      test(
        '$name voting status 30 preserves the existing $platform rejection',
        () async {
          final value = cases.singleWhere(
            (value) => value['id'] == 'status_30',
          );
          expect(value['status'], 30);
          final expectedCode = platform == 'Android'
              ? 'native'
              : 'mixed_purpose';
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
              'result': {'code': 'mixed_purpose'},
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
}
