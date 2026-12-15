import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/wallet_context.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';

import 'support/credential_terminal_fixture.dart';

Iterable<(String, Map<String, dynamic>, String)> publicReviews() sync* {
  for (final name in ['ordinary-send', 'batch', 'voting', 'pq']) {
    final root = jsonDecode(
      File('../fixtures/hash-domains-v1/adapter-contracts/$name-review.json')
          .readAsStringSync(),
    ) as Map<String, dynamic>;
    if (root['public_fixture'] != true ||
        (root['normalized_fields'] as List).isNotEmpty) {
      throw StateError('Expected the immutable public adapter corpus');
    }
    final families = root['families'] as List? ?? [root];
    for (final value in families) {
      final family = value as Map<String, dynamic>;
      final valid = (family['cases'] as List)
          .cast<Map<String, dynamic>>()
          .singleWhere((value) => value['id'] == 'valid');
      yield (
        '$name/${family['family'] ?? 'single'}',
        valid['review'] as Map<String, dynamic>,
        (family['binding_proof'] as Map)['review_binding'] as String,
      );
    }
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  const original = WalletContextIdentity(WalletContextKind.base, '1');
  const successor = WalletContextIdentity(WalletContextKind.base, '2');
  final id = 'ab' * 32, handle = 'cd' * 32, reviewId = 'ef' * 32;

  for (final (name, review, binding) in publicReviews()) {
    for (final fault in [
      'none',
      'foreign reply id',
      'foreign context receipt',
      'context replaced while awaiting review',
      'binding differs from immutable review',
    ]) {
      test('$name hidden review authority: $fault', () async {
        var selected = original;
        final calls = <String>[];
        final reply = Completer<Object?>();
        final acknowledged = Completer<void>();
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          final fields = call.arguments as Map;
          expect(fields['contextKind'], 'base');
          expect(fields['contextGeneration'], '1');
          expect(fields['id'], id);
          if (call.method == 'startSigningScan') {
            return {
              'version': 1,
              'id': id,
              'handle': handle,
              'phase': 'scanning',
              'replacementCandidate': false,
              'signingRound': true,
              'context': original.fields,
            };
          }
          expect(call.method, 'acknowledgeSigningScanHidden');
          expect(fields['handle'], handle);
          acknowledged.complete();
          return reply.future;
        });
        addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
        final client = PlatformSigningRoundClient(
          selectedContext: () => selected,
          credentialOperations: const TerminalCredentialRunner(),
        );
        final session = await client.start(id);
        final pending = client.acknowledgeRoundScanHidden(id, session.handle);
        final expected = switch (fault) {
          'none' => null,
          'binding differs from immutable review' => throwsFormatException,
          'foreign reply id' => throwsA(
            isA<NativeFailure>().having(
              (failure) => failure.code,
              'code',
              'shared_spend_cleanup',
            ),
          ),
          _ => throwsA(
            isA<NativeFailure>().having(
              (failure) => failure.code,
              'code',
              'vault_context_changed',
            ),
          ),
        };
        // Register the failure observer before completing the held native reply.
        final rejected = expected == null
            ? null
            : expectLater(pending, expected);
        await acknowledged.future;
        if (fault == 'context replaced while awaiting review') {
          selected = successor;
        }
        reply.complete({
          'version': 1,
          'id': fault == 'foreign reply id' ? '12' * 32 : id,
          'ownerId': id,
          'outcome': 'reviewed',
          'phase': 'reviewing',
          'reviewId': reviewId,
          'binding': fault == 'binding differs from immutable review'
              ? '${binding[0] == '0' ? '1' : '0'}${binding.substring(1)}'
              : binding,
          'review': review,
          'context': fault == 'foreign context receipt'
              ? successor.fields
              : original.fields,
        });
        if (rejected != null) {
          await rejected;
        } else {
          final ready = ((await pending) as SharedRoundReviewed).ready;
          expect(ready.id, id);
          expect(ready.binding.reviewBinding, binding);
          expect(ready.review.reviewBinding, binding);
          expect(ready.review.operationId, review['operation_id']);
        }
        expect(calls, ['startSigningScan', 'acknowledgeSigningScanHidden']);
      });
    }
  }
}
