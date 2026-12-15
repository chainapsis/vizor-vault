import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/qr/response_limits.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';

import 'support/independent_adapter_fixtures.dart';
import 'support/wallet_context_fixture.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final id = 'ab' * 32;
  final alias = 'cd' * 32;
  late PlatformSigningRoundClient client;
  late Map<String, Object?> session;
  late Map<String, Object?> reply;

  setUp(() {
    client = PlatformSigningRoundClient(selectedContext: fixtureWalletContext);
    session = {
      'version': 1,
      'id': id,
      'handle': alias,
      'phase': 'scanning',
      'signingRound': true,
      'replacementCandidate': false,
    };
    mockWalletMethods(messenger, channel, (call) async {
      final args = call.arguments as Map;
      expect(args['id'], id);
      if (call.method == 'startSigningScan') return session;
      if (call.method == 'redisplaySharedSpendResponse') return reply;
      expect(
        call.method,
        anyOf('acknowledgeSigningScanHidden', 'cancelSigningScan'),
      );
      expect(args['handle'], alias);
      return reply;
    });
  });
  tearDown(() => mockWalletMethods(messenger, channel, null));

  final metadata = independentAdapterCorpus('response-metadata.json');
  final rows = (metadata['cases'] as List).cast<Map<String, dynamic>>();
  for (final row in rows) {
    test('Rust response metadata ${row['family']} ${row['id']}', () async {
      final facts = row['metadata'] as Map;
      // Native retains the binding and canonical bytes. Only the schedule
      // crosses the channel alongside opaque presentation aliases.
      reply = {
        'version': facts['protocolVersion'],
        'id': id,
        'phase': 'response',
        'displayId': alias,
        'frameCount': facts['frameCount'],
        'coarserFrameCounts': facts['coarserFrameCounts'],
        'repairFrameCount': facts['repairFrameCount'],
      };
      final result = client.redisplayResponse(id, signingRound: true);
      if (row['accepted'] == true) {
        final response = await result;
        expect(response.frameCount, facts['frameCount']);
        expect(response.coarserFrameCounts, facts['coarserFrameCounts']);
        expect(response.repairFrameCount, facts['repairFrameCount']);
      } else {
        await expectLater(
          result,
          throwsA(
            isA<NativeFailure>().having(
              (error) => error.code,
              'code',
              'invalid_shared_spend_response',
            ),
          ),
        );
      }
    });
  }

  // The same unmodified Rust exports are resources of the iOS adapter tests.
  for (final file in ['ordinary-send', 'batch', 'voting', 'pq']) {
    final corpus = independentAdapterCorpus('$file-review.json');
    final families = (corpus['families'] as List?) ?? [corpus];
    for (final family in families.cast<Map>()) {
      final proof = family['binding_proof'] as Map;
      final cases = (family['cases'] as List).cast<Map>();
      final review =
          cases.singleWhere((c) => c['id'] == 'valid')['review'] as Map;
      for (final replaced in [false, true]) {
        test(
          '$file ${family["family"] ?? "request"} via ${replaced ? "direct replacement" : "unified scan"}',
          () async {
            expect(corpus['public_fixture'], isTrue);
            expect(corpus['normalized_fields'], isEmpty);
            if (replaced) {
              session['replacementCandidate'] = true;
              expect((await client.start(id)).replacementCandidate, isTrue);
            } else {
              final adopted = SharedSpendScanSession.fromUnifiedReply(
                session,
                id,
              );
              client.prepareAdoptedSession(adopted);
            }
            final owner = replaced ? 'ef' * 32 : id;
            reply = {
              'version': 1,
              'id': id,
              'phase': 'reviewing',
              'outcome': replaced ? 'replaced' : 'reviewed',
              'ownerId': owner,
              'reviewId': '12' * 32,
              'binding': proof['review_binding'],
              'review': review,
            };
            final outcome = await client.acknowledgeRoundScanHidden(
              id,
              alias,
            ) as SharedRoundReviewed;
            expect(outcome.replaced, replaced);
            expect(outcome.ready.id, owner);
            final decoded = outcome.ready.review;
            expect(decoded.requestDigest, proof['request_digest']);
            expect(decoded.reviewBinding, proof['review_binding']);
            expect(
              decoded.memberCount,
              file == 'pq' ? 1 : proof['member_count'],
            );
            expect(
              decoded.projectedResponseFragments,
              (decoded.projectedResponseBytes +
                      ResponseLimits.responseFragmentBytes -
                      1) ~/
                  ResponseLimits.responseFragmentBytes,
            );
            expect(
              () => SharedRoundReviewReady.fromNativeReply({
                ...reply,
                'review': {
                  ...review,
                  'schema_version': 2,
                  'profile': 'signing_round_v1',
                },
              }, id),
              throwsFormatException,
            );
          },
        );
      }
    }
  }

  for (final status in ['revoked', 'absent']) {
    for (final retained in [true, false]) {
      test('cancel $status preserves retained=$retained', () async {
        final scan = await client.start(id);
        reply = {
          'version': 1,
          'id': id,
          'status': status,
          'retained': retained,
        };
        final result = await client.cancel(id, handle: scan.handle);
        expect(result.status.name, status);
        expect(result.retained, retained);
      });
    }
  }

  test('retired session and cancellation shapes fail closed', () async {
    session['stagedFinalCandidate'] = session.remove('replacementCandidate');
    expect(
      () => SharedSpendScanSession.fromUnifiedReply(session, id),
      throwsA(isA<NativeFailure>()),
    );
    await expectLater(client.start(id), throwsA(isA<NativeFailure>()));
    reply = {'version': 1, 'id': id, 'status': 'absent'};
    await expectLater(
      client.cancel(id, handle: alias),
      throwsA(isA<NativeFailure>()),
    );
  });
}
