import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/review/native_signing_round_review.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';

import 'support/independent_adapter_fixtures.dart';
import 'support/credential_terminal_fixture.dart';
import 'support/wallet_context_fixture.dart';

const _ownPayment = {'send', 'move_in', 'transparent_mixed_send'};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final corpus = independentAdapterCorpus('pq-review.json');
  final families = (corpus['families'] as List).cast<Map<String, dynamic>>();
  test('PQ corpus retains six actual public camera captures without normalization', () {
    expect(corpus['schema'], 'vault.pq-review-adapter-contract.v1');
    expect(corpus['public_fixture'], isTrue);
    expect(corpus['normalized_fields'], isEmpty);
    expect(families.map((family) => family['family']), [
      'send',
      'move_in',
      'move_out',
      'shielding',
      'transparent_send',
      'transparent_mixed_send',
    ]);
  });
  for (final family in families) {
    final name = family['family'] as String;
    final proof = family['binding_proof'] as Map<String, dynamic>;
    final cases = (family['cases'] as List).cast<Map<String, dynamic>>();
    final ids = {
      'valid',
      'wrong_schema',
      'wrong_binding',
      'unknown_content_field',
      'member_count',
      'obsolete_role',
      'unknown_output_field',
      'total_leaving_conflict',
      'headline_conflict',
      if (_ownPayment.contains(name)) 'own_role_conflict',
      'wrong_fee_type',
      'oversized_outputs',
      'oversized_geometry',
      'status_32',
      'status_33',
    };
    test('$name PQ capture retains original identity and Rust facts', () {
      expect(cases, hasLength(ids.length));
      expect(cases.map((value) => value['id']).toSet(), ids);
      final valid =
          cases.singleWhere((value) => value['id'] == 'valid')['review'] as Map;
      expect(valid['review_binding'], proof['review_binding']);
      expect(valid['operation_id'], proof['request_id']);
      expect(valid['schema_version'], 1);
      expect(valid['member_count'], 1);
      expect(valid['network'], 'testnet');
      expect(valid['request_digest'], proof['request_digest']);
      expect(valid.containsKey('manifest_digest'), isFalse);
      expect(valid.containsKey('projected_prefix_digest'), isFalse);
      expect(valid['purpose'], 'pq_transparent');
      expect(proof['review_hash_version'], 1);
      final content = valid['content'] as Map;
      for (final field in [
        'account_commitment',
        'outputs',
        'action',
        'input_zat',
        'headline_zat',
        'recipient_count',
        'kept_zat',
        'total_leaving_zat',
      ]) {
        expect(content[field], proof[field], reason: field);
      }
      if (name.startsWith('transparent_')) {
        // Transparent coins paying another wallet: a send whose external
        // Quantum-Safe output is a headline recipient, with the fee leaving.
        expect(content['action'], 'send');
        expect(content['input_kind'], 'transparent');
        expect(
          (content['outputs'] as List).where(
            (output) =>
                output['kind'] == 'pq_transparent' &&
                output['role'] == 'recipient' &&
                output['headline'] == true &&
                (output['address'] as String).startsWith('tutest1'),
          ),
          hasLength(1),
        );
        expect(
          content['total_leaving_zat'],
          (content['headline_zat'] as int) + (content['fee_zat'] as int),
        );
      }
      if (_ownPayment.contains(name)) {
        expect(
          (content['outputs'] as List).any(
            (output) =>
                output['role'] == 'own_address_payment' &&
                output['headline'] == true,
          ),
          isTrue,
        );
      }
    });
    test('$name PQ review requires exactly the captured content keys', () {
      final valid = cases.singleWhere((item) => item['id'] == 'valid');
      final review = valid['review'] as Map<String, dynamic>;
      final content = review['content'] as Map<String, dynamic>;
      NativeSigningRoundReview parse(Map<String, dynamic> fields) =>
          NativeSigningRoundReview.fromNative({
            ...review,
            'content': fields,
          }, expectedBinding: proof['review_binding'] as String);

      expect(content, hasLength(14));
      expect(parse(content).pqTransparent, isNotNull);
      for (final key in content.keys) {
        final changed = {...content}..remove(key);
        expect(
          () => parse(changed),
          throwsFormatException,
          reason: 'missing $key',
        );
        changed['unexpected_$key'] = content[key];
        expect(
          () => parse(changed),
          throwsFormatException,
          reason: 'renamed $key',
        );
        changed[key] = content[key];
        expect(
          () => parse(changed),
          throwsFormatException,
          reason: 'extra $key',
        );
      }
    });
    for (final id in ids.where((id) => !id.startsWith('status_'))) {
      test('$name PQ Dart projection: $id', () {
        final value = cases.singleWhere((value) => value['id'] == id);
        NativeSigningRoundReview parse() => NativeSigningRoundReview.fromNative(
          value['review'],
          expectedBinding: proof['review_binding'] as String,
        );
        if (const {
          'valid',
          'total_leaving_conflict',
          'headline_conflict',
          'own_role_conflict',
        }.contains(id)) {
          // Rust derives meaning; Dart decodes its immutable bounded projection.
          final parsed = parse().pqTransparent!;
          final content = (value['review'] as Map)['content'] as Map;
          expect(parsed.inputZat, content['input_zat']);
          expect(parsed.headlineZat, content['headline_zat']);
          expect(parsed.totalLeavingZat, content['total_leaving_zat']);
          expect(parsed.keptZat, content['kept_zat']);
          expect(parsed.recipientCount, content['recipient_count']);
          final outputs = content['outputs'] as List;
          expect(parsed.outputs, hasLength(outputs.length));
          for (var index = 0; index < outputs.length; index++) {
            final output = outputs[index] as Map;
            expect(
              parsed.outputs[index].role,
              {
                'recipient': PqOutputRole.recipient,
                'own_address_payment': PqOutputRole.ownAddressPayment,
                'verified_return': PqOutputRole.verifiedReturn,
              }[output['role']],
            );
            expect(parsed.outputs[index].address, output['address']);
            expect(parsed.outputs[index].amountZat, output['amount_zat']);
            expect(parsed.outputs[index].headline, output['headline']);
          }
        } else if (id == 'member_count') {
          // The Rust strict readback refuses this before native delivers JSON.
          expect(parse().pqTransparent, isNotNull);
        } else {
          expect(parse, throwsFormatException);
        }
      });
    }
    for (final status in [32, 33]) {
      for (final platform in ['Android', 'iOS']) {
        test(
          '$name PQ status $status preserves the existing $platform rejection',
          () async {
            final value = cases.singleWhere(
              (value) => value['id'] == 'status_$status',
            );
            expect(value['status'], status);
            final expectedCode = status == 33
                ? 'pq_transparent_not_owned'
                : 'native';
            const channel = MethodChannel('com.keplr.vizor.vault/native');
            final messenger = TestDefaultBinaryMessengerBinding
                .instance
                .defaultBinaryMessenger;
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
                throw PlatformException(
                  code: expectedCode == 'native'
                      ? 'vault_native'
                      : 'vault_$expectedCode',
                );
              }
              return {
                'version': 1,
                'kind': 'sharedSpend',
                'id': id,
                'phase': 'error',
                'result': {'code': expectedCode},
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
}
