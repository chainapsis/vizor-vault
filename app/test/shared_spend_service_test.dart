import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_service.dart';
import 'package:vault/data/custody_fault.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/review.dart';
import 'package:vault/data/shared_spend_service.dart';
import 'package:vault/data/spend_review.dart';

import 'support/independent_batch_fakes.dart';

final _review = jsonDecode(
  File('test/fixtures/spend_v2_review.json').readAsStringSync(),
) as Map<String, dynamic>;

const _id = 'abababababababababababababababababababababababababababababababab';
const _other =
    'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';
const _handle =
    'efefefefefefefefefefefefefefefefefefefefefefefefefefefefefefefef';
const _display =
    '1212121212121212121212121212121212121212121212121212121212121212';

Map<String, dynamic> _binding({String? accountCommitment}) => {
  'handle': _handle,
  'requestId': _review['request_id'],
  'requestDigest': _review['request_digest'],
  'accountCommitment': accountCommitment ?? _review['account_commitment'],
  'reviewHash': _review['review_hash'],
  'effectHash': _review['effect_hash'],
  'shieldedSighash': _review['shielded_sighash'],
};

Map<String, dynamic> _event(String phase, Map<String, dynamic> result) => {
  'version': 1,
  'kind': 'sharedSpend',
  'id': _id,
  'phase': phase,
  'result': result,
};

Matcher _failure(String code) => throwsA(
  isA<NativeFailure>().having((failure) => failure.code, 'code', code),
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<void> emit(String method, Object? arguments) =>
      messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(MethodCall(method, arguments)),
        (_) {},
      );

  test(
    'uses exact frozen method arguments and accepts exact replies',
    () async {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'startSigningScan' => {
            'version': 1,
            'id': _id,
            'handle': _handle,
            'phase': 'scanning',
            'stagedFinalCandidate': false,
            'signingRound': true,
            'lifetime': {'kind': 'timed', 'remainingMs': 119999},
          },
          'acknowledgeSigningScanHidden' => {
            'version': 1,
            'id': _id,
            'phase': 'reviewing',
          },
          'finishSharedSpend' => {
            'version': 1,
            'id': _id,
            'phase': 'response',
            'displayId': _display,
            'frameCount': 2,
            'lifetime': {'kind': 'timed', 'remainingMs': 120000},
          },
          'sharedSpendResponseFrame' => {
            'version': 1,
            'id': _id,
            'displayId': _display,
            'index': 1,
            'count': 2,
            'size': 21,
            'modules': '0' * (21 * 21),
          },
          'cancelSigningScan' => {'version': 1, 'id': _id, 'status': 'revoked'},
          'acknowledgeSharedSpendHidden' => {
            'version': 1,
            'id': _id,
            'status': 'closed',
          },
          _ => throw StateError('Unexpected method'),
        };
      });
      final service = PlatformSharedSpendService();
      final binding = SharedSpendBinding.fromNative(_binding());

      final session = await service.start(_id);
      expect(session.id, _id);
      expect(session.handle, _handle);
      expect(session.signingRound, isTrue);
      expect(session.lifetime.remaining!.inMilliseconds, 119999);
      final response = await service.finish(_id, binding);
      expect(response.displayId, _display);
      expect(response.frameCount, 2);
      final frame = await service.responseFrame(_id, response, 1);
      expect(frame.index, 1);
      expect(frame.count, 2);
      expect(frame.frame.size, 21);
      frame.close();
      expect(frame.frame.isDark(0, 0), isFalse);
      await service.cancel(_id);
      await service.acknowledgeHidden(_id);
      await service.acknowledgeHidden(_id, displayId: _display);

      expect(calls.map((call) => call.method), [
        'startSigningScan',
        'finishSharedSpend',
        'sharedSpendResponseFrame',
        'cancelSigningScan',
        'acknowledgeSharedSpendHidden',
        'acknowledgeSharedSpendHidden',
      ]);
      expect(calls[0].arguments, {'version': 1, 'id': _id});
      expect(calls[1].arguments, {
        'version': 1,
        'id': _id,
        'binding': _binding(),
      });
      expect(calls[2].arguments, {
        'version': 1,
        'id': _id,
        'displayId': _display,
        'index': 1,
      });
      expect(calls[4].arguments, {'version': 1, 'id': _id, 'displayId': null});
      expect(calls[5].arguments, {
        'version': 1,
        'id': _id,
        'displayId': _display,
      });
    },
  );

  test(
    'adopted ordinary request returns its typed review from hidden ack',
    () async {
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'acknowledgeSigningScanHidden');
        return {
          'version': 1,
          'kind': 'sharedSpend',
          'id': _id,
          'phase': 'review',
          'result': {
            'binding': _binding(),
            'review': _review,
            'lifetime': {'kind': 'timed', 'remainingMs': 120000},
          },
        };
      });
      final service = PlatformSharedSpendService();
      final session = SharedSpendScanSession.fromUnifiedReply({
        'version': 1,
        'id': _id,
        'handle': _handle,
        'phase': 'scanning',
        'stagedFinalCandidate': false,
        'signingRound': false,
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
      }, _id);
      service.prepareAdoptedSession(session);

      final outcome = await service.acknowledgeRoundScanHidden(_id, _handle);

      expect(session.signingRound, isFalse);
      expect(outcome, isA<SharedRoundReviewed>());
      final reviewed = outcome as SharedRoundReviewed;
      expect(reviewed.ready, isA<SharedSpendReviewReady>());
      expect(reviewed.ready.binding, isA<SharedSpendBinding>());
      expect(reviewed.ready.binding.handle, _handle);
    },
  );

  test(
    'adopted independent batch returns its typed review from hidden ack',
    () async {
      final envelope = independentBatchReview();
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'acknowledgeSigningScanHidden');
        return {
          'version': 1,
          'kind': 'sharedSpend',
          'id': _id,
          'phase': 'review',
          'result': {
            'profile': IndependentBatchReview.profileName,
            'binding': {
              'profile': IndependentBatchReview.profileName,
              'handle': _handle,
              'batchDigest': envelope['batchDigest'],
              'reviewHash': envelope['reviewHash'],
            },
            'review': envelope['review'],
            'lifetime': {'kind': 'timed', 'remainingMs': 120000},
          },
        };
      });
      final service = PlatformSharedSpendService();
      final session = SharedSpendScanSession.fromUnifiedReply({
        'version': 1,
        'id': _id,
        'handle': _handle,
        'phase': 'scanning',
        'stagedFinalCandidate': false,
        'signingRound': false,
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
      }, _id);
      service.prepareAdoptedSession(session);

      final outcome = await service.acknowledgeRoundScanHidden(_id, _handle);

      expect(outcome, isA<SharedRoundReviewed>());
      final reviewed = outcome as SharedRoundReviewed;
      expect(reviewed.ready, isA<SharedIndependentBatchReviewReady>());
      expect(reviewed.ready.binding, isA<SharedIndependentBatchBinding>());
      expect(reviewed.ready.binding.handle, _handle);
    },
  );

  test('rejects wrong owner and replay frame metadata', () async {
    var reply = <String, dynamic>{
      'version': 1,
      'id': _id,
      'phase': 'response',
      'displayId': _display,
      'frameCount': 2,
      'lifetime': {'kind': 'timed', 'remainingMs': 1},
    };
    var calls = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls++;
      if (call.method == 'finishSharedSpend') return reply;
      return <String, dynamic>{
        'version': 1,
        'id': _id,
        'displayId': _display,
        'index': 0,
        'count': 2,
        'size': 21,
        'modules': '0' * 441,
      };
    });
    final service = PlatformSharedSpendService();
    final binding = SharedSpendBinding.fromNative(_binding());
    final response = await service.finish(_id, binding);
    final before = calls;
    await expectLater(
      service.responseFrame(_other, response, 0),
      _failure('invalid_shared_spend_frame'),
    );
    await expectLater(
      service.responseFrame(_id, response, 2),
      _failure('invalid_shared_spend_frame'),
    );
    expect(calls, before);

    for (final mutation in <void Function(Map<String, dynamic>)>[
      (value) => value['id'] = _other,
      (value) => value['displayId'] = _other,
      (value) => value['index'] = 1,
      (value) => value['count'] = 1,
      (value) => value['extra'] = false,
    ]) {
      final frameReply = <String, dynamic>{
        'version': 1,
        'id': _id,
        'displayId': _display,
        'index': 0,
        'count': 2,
        'size': 21,
        'modules': '0' * 441,
      };
      mutation(frameReply);
      messenger.setMockMethodCallHandler(channel, (_) async => frameReply);
      await expectLater(
        service.responseFrame(_id, response, 0),
        _failure('invalid_shared_spend_frame'),
      );
    }

    reply = {...reply, 'id': _other};
    messenger.setMockMethodCallHandler(channel, (_) async => reply);
    await expectLater(
      service.finish(_id, binding),
      _failure('invalid_shared_spend_response'),
    );
  });

  test('preserves the response frame budget for an approved request', () async {
    final service = PlatformSharedSpendService();
    for (final count in [1, 12, 13, 24]) {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {
          'version': 1,
          'id': _id,
          'phase': 'response',
          'displayId': _display,
          'frameCount': count,
          'lifetime': {'kind': 'timed', 'remainingMs': 120000},
        },
      );
      final binding = SharedSpendBinding.fromNative(_binding());
      if (count <= 12) {
        expect((await service.finish(_id, binding)).frameCount, count);
      } else {
        await expectLater(
          service.finish(_id, binding),
          _failure('invalid_shared_spend_response'),
        );
      }
    }
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {
        'version': 1,
        'id': _id,
        'phase': 'response',
        'displayId': _display,
        'frameCount': 25,
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
      },
    );
    await expectLater(
      service.finish(_id, SharedSpendBinding.fromNative(_binding())),
      _failure('invalid_shared_spend_response'),
    );
  });

  test('preserves stable frame and closure error envelopes', () async {
    final service = PlatformSharedSpendService();
    final binding = SharedSpendBinding.fromNative(_binding());
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'finishSharedSpend') {
        return {
          'version': 1,
          'id': _id,
          'phase': 'response',
          'displayId': _display,
          'frameCount': 1,
          'lifetime': {'kind': 'timed', 'remainingMs': 1},
        };
      }
      if (call.method == 'sharedSpendResponseFrame') {
        return _event('error', {'code': 'expired'});
      }
      if (call.method == 'acknowledgeSharedSpendHidden') {
        return _event('error', {'code': 'storage'});
      }
      throw StateError('Unexpected method');
    });

    final response = await service.finish(_id, binding);
    await expectLater(
      service.responseFrame(_id, response, 0),
      _failure('expired'),
    );
    await expectLater(
      service.acknowledgeHidden(_id, displayId: _display),
      _failure('storage'),
    );
  });

  test('promotes only fixed custody error envelopes to typed faults', () async {
    final service = PlatformSharedSpendService();
    final binding = SharedSpendBinding.fromNative(_binding());
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'finishSharedSpend') {
        return _event('error', {'code': 'custody_corrupt'});
      }
      throw StateError('Unexpected method');
    });

    await expectLater(
      service.finish(_id, binding),
      throwsA(
        isA<CustodyFault>().having(
          (fault) => fault.kind,
          'kind',
          CustodyFaultKind.corrupt,
        ),
      ),
    );

    final storage = SharedSpendEvent.fromNative(
      _event('error', {'code': 'storage'}),
    ) as SharedSpendError;
    expect(storage.failure, isA<NativeFailure>());
    expect(storage.failure, isNot(isA<CustodyFault>()));
  });

  test(
    'preserves only a strict bounded signing diagnostic on errors',
    () async {
      final diagnostic = {
        'version': 1,
        'phase': 'signing-round-finish',
        'reason': 'native',
        'nativeStatus': 8,
      };
      final event = SharedSpendEvent.fromNative(
        _event('error', {'code': 'native', 'diagnostic': diagnostic}),
      ) as SharedSpendError;
      expect(event.failure.code, 'native');
      expect(event.failure.diagnostic?.phase, 'signing-round-finish');
      expect(event.failure.diagnostic?.reason, 'native');
      expect(event.failure.diagnostic?.nativeStatus, 8);

      final protectedAttribute = SharedSpendEvent.fromNative(
        _event('error', {
          'code': 'custody_corrupt',
          'diagnostic': {
            'version': 1,
            'phase': 'signing-admission',
            'reason': 'IOS-A03',
          },
        }),
      ) as SharedSpendError;
      expect(protectedAttribute.failure, isA<CustodyFault>());
      expect(
        (protectedAttribute.failure as CustodyFault).kind,
        CustodyFaultKind.corrupt,
      );
      expect(protectedAttribute.failure.diagnostic?.reason, 'IOS-A03');
      expect(protectedAttribute.failure.diagnostic?.nativeStatus, isNull);

      for (final invalid in <Object?>[
        _event('error', {
          'code': 'native',
          'diagnostic': {...diagnostic, 'requestId': _id},
        }),
        _event('error', {
          'code': 'native',
          'diagnostic': {
            'version': 1,
            'phase': 'signing-round-finish',
            'reason': 'native',
            'nativeStatus': '8',
          },
        }),
      ]) {
        expect(
          () => SharedSpendEvent.fromNative(invalid),
          _failure('invalid_shared_spend_event'),
        );
      }
    },
  );

  test(
    'multiplexes shared events without replacing privacy revocations',
    () async {
      final service = PlatformSharedSpendService();
      final events = <SharedSpendEvent>[];
      final accounts = <String>[];
      final subscriptions = [
        service.events.listen(events.add),
        PlatformAccountService().privacyRevocations.listen(accounts.add),
      ];

      await emit('privacyRevoked', {
        'version': 1,
        'kind': 'account',
        'id': _other,
      });
      await emit(
        'sharedSpendEvent',
        _event('scanProgress', {
          'uniqueFragments': 2,
          'expectedFragments': 3,
          'lifetime': {'kind': 'timed', 'remainingMs': 1000},
        }),
      );
      await emit(
        'sharedSpendEvent',
        _event('scanReady', {
          'handle': _handle,
          'lifetime': {'kind': 'timed', 'remainingMs': 300000},
        }),
      );

      expect(accounts, [_other]);
      expect(events, hasLength(2));
      expect(events.first, isA<SharedSpendScanProgress>());
      expect((events.first as SharedSpendScanProgress).uniqueFragments, 2);
      expect(events.last, isA<SharedSpendScanReady>());
      expect((events.last as SharedSpendScanReady).handle, _handle);
      for (final subscription in subscriptions) {
        await subscription.cancel();
      }
    },
  );

  test('decodes only exact review bindings and bounded review JSON', () {
    final ready = SharedSpendEvent.fromNative(
      _event('review', {
        'binding': _binding(),
        'review': _review,
        'lifetime': {'kind': 'timed', 'remainingMs': 299999},
      }),
    );
    expect(ready, isA<SharedSpendReviewReady>());
    final review = ready as SharedSpendReviewReady;
    expect(review.binding.handle, _handle);
    expect(review.review.review.externalDebitZat, 210000);
    expect(review.lifetime.remaining!.inMilliseconds, 299999);

    final foreignAccount = (_review['account_commitment'] as String)
        .replaceFirst(RegExp('^.'), '0');
    expect(
      () => SharedSpendEvent.fromNative(
        _event('review', {
          'binding': _binding(accountCommitment: foreignAccount),
          'review': _review,
          'lifetime': {'kind': 'timed', 'remainingMs': 1},
        }),
      ),
      _failure('invalid_shared_spend_event'),
    );
    expect(
      () => SharedSpendEvent.fromNative(
        _event('review', {
          'binding': _binding(),
          'review': {'padding': 'x' * (128 * 1024)},
          'lifetime': {'kind': 'timed', 'remainingMs': 1},
        }),
      ),
      _failure('invalid_shared_spend_event'),
    );
    for (final obsoleteProfile in [
      'linked_tex_v1',
      'transparent_operation_v1',
    ]) {
      expect(
        () => SharedSpendEvent.fromNative(
          _event('review', {
            'profile': obsoleteProfile,
            'binding': _binding(),
            'review': _review,
            'lifetime': {'kind': 'timed', 'remainingMs': 1},
          }),
        ),
        _failure('invalid_shared_spend_event'),
      );
    }
  });

  test('decodes the exact native independent batch profile and binding', () {
    final envelope = independentBatchReview();
    final ready = SharedSpendEvent.fromNative(
      _event('review', {
        'profile': IndependentBatchReview.profileName,
        'binding': {
          'profile': IndependentBatchReview.profileName,
          'handle': envelope['handle'],
          'batchDigest': envelope['batchDigest'],
          'reviewHash': envelope['reviewHash'],
        },
        'review': envelope['review'],
        'lifetime': {'kind': 'timed', 'remainingMs': 120000},
      }),
    ) as SharedIndependentBatchReviewReady;

    expect(ready.binding.handle, 'a' * 64);
    expect(ready.binding.batchDigest, '51' * 32);
    expect(ready.review.items, hasLength(3));
    expect(ready.review.totalDebitZat, 680000);
    expect(ready.network, SpendNetwork.testnet);

    for (final binding in [
      {
        'profile': 'ordinary_v1',
        'handle': envelope['handle'],
        'batchDigest': envelope['batchDigest'],
        'reviewHash': envelope['reviewHash'],
      },
      {
        'profile': IndependentBatchReview.profileName,
        'handle': envelope['handle'],
        'batchDigest': envelope['batchDigest'],
        'reviewHash': envelope['reviewHash'],
        'extra': true,
      },
    ]) {
      expect(
        () => SharedSpendEvent.fromNative(
          _event('review', {
            'profile': IndependentBatchReview.profileName,
            'binding': binding,
            'review': envelope['review'],
            'lifetime': {'kind': 'timed', 'remainingMs': 120000},
          }),
        ),
        _failure('invalid_shared_spend_event'),
      );
    }
  });

  test('request and signing-round progress keep distinct fragment limits', () {
    Object event(int expected) => _event('scanProgress', {
      'uniqueFragments': 1,
      'expectedFragments': expected,
      'lifetime': {'kind': 'timed', 'remainingMs': 1},
    });

    expect(
      SharedSpendEvent.fromNative(event(128)),
      isA<SharedSpendScanProgress>(),
    );
    expect(
      () => SharedSpendEvent.fromNative(event(129)),
      _failure('invalid_shared_spend_event'),
    );
    expect(
      SharedSpendEvent.fromNative(event(180), signingRound: true),
      isA<SharedSpendScanProgress>(),
    );
    expect(
      () => SharedSpendEvent.fromNative(event(181), signingRound: true),
      _failure('invalid_shared_spend_event'),
    );
  });

  test('rejects unknown event shapes and exposes only stable error codes', () {
    final revoked = SharedSpendEvent.fromNative(
      _event('revoked', <String, dynamic>{}),
    );
    expect(revoked, isA<SharedSpendRevoked>());
    expect(revoked.id, _id);

    final validError = SharedSpendEvent.fromNative(
      _event('error', {'code': 'expired'}),
    );
    expect(validError, isA<SharedSpendError>());
    final error = validError as SharedSpendError;
    expect(error.code, 'expired');
    expect(error.failure.code, 'expired');

    final limited = SharedSpendEvent.fromNative(
      _event('error', {'code': 'resource_limit'}),
    ) as SharedSpendError;
    expect(limited.failure.code, 'resource_limit');

    for (final code in [
      'invalid_input',
      'binding_mismatch',
      'signing_failed',
      'unsupported_request',
      'unsupported_version',
      'round_continuation_unavailable',
    ]) {
      final refusal = SharedSpendEvent.fromNative(
        _event('error', {'code': code}),
      ) as SharedSpendError;
      expect(refusal.failure.code, code);
    }

    final unsupported = SharedSpendEvent.fromNative(
      _event('error', {'code': 'unsupported_address'}),
    ) as SharedSpendError;
    expect(unsupported.failure.code, 'unsupported_address');

    final experimental = SharedSpendEvent.fromNative(
      _event('error', {'code': 'one_time_address_verification_disabled'}),
    ) as SharedSpendError;
    expect(experimental.failure.code, 'one_time_address_verification_disabled');

    final branchExpiry = SharedSpendEvent.fromNative(
      _event('error', {'code': 'consensus_branch_expiry'}),
    ) as SharedSpendError;
    expect(branchExpiry.failure.code, 'consensus_branch_expiry');

    for (final invalid in <Object?>[
      null,
      {
        ..._event('scanReady', {
          'handle': _handle,
          'lifetime': {'kind': 'timed', 'remainingMs': 1},
        }),
        'x': 0,
      },
      _event('scanReady', {
        'handle': _handle,
        'lifetime': {'kind': 'timed', 'remainingMs': 300001},
      }),
      _event('scanReady', {
        'handle': _handle,
        'lifetime': {'kind': 'timed', 'remainingMs': 0},
      }),
      _event('scanReady', {
        'handle': _handle.toUpperCase(),
        'lifetime': {'kind': 'timed', 'remainingMs': 1},
      }),
      _event('scanProgress', {
        'uniqueFragments': 1,
        'expectedFragments': 2,
        'lifetime': {'kind': 'timed', 'remainingMs': 1},
        'extra': false,
      }),
      _event('revoked', {'code': 'cancelled'}),
      _event('error', {'code': 'provider_message'}),
      _event('error', {'code': 'expired', 'detail': _review['outputs']}),
    ]) {
      expect(
        () => SharedSpendEvent.fromNative(invalid),
        _failure('invalid_shared_spend_event'),
      );
    }
  });

  test('validates every method reply field and bounded integer', () async {
    final service = PlatformSharedSpendService();
    final variants = <Map<String, dynamic>>[
      {
        'version': 1,
        'id': _other,
        'handle': _handle,
        'phase': 'scanning',
        'stagedFinalCandidate': false,
        'signingRound': true,
        'lifetime': {'kind': 'timed', 'remainingMs': 1},
      },
      {
        'version': 1,
        'id': _id,
        'handle': _handle.toUpperCase(),
        'phase': 'scanning',
        'stagedFinalCandidate': false,
        'signingRound': true,
        'lifetime': {'kind': 'timed', 'remainingMs': 1},
      },
      {
        'version': 1,
        'id': _id,
        'handle': _handle,
        'phase': 'scanning',
        'stagedFinalCandidate': false,
        'signingRound': false,
        'lifetime': {'kind': 'timed', 'remainingMs': 1},
      },
      {
        'version': 1,
        'id': _id,
        'handle': _handle,
        'phase': 'scanReady',
        'lifetime': {'kind': 'timed', 'remainingMs': 1},
      },
      {
        'version': 1,
        'id': _id,
        'handle': _handle,
        'phase': 'scanning',
        'stagedFinalCandidate': false,
        'signingRound': true,
        'lifetime': {'kind': 'timed', 'remainingMs': 300001},
      },
      {
        'version': 1,
        'id': _id,
        'handle': _handle,
        'phase': 'scanning',
        'stagedFinalCandidate': false,
        'signingRound': true,
        'lifetime': {'kind': 'timed', 'remainingMs': 1},
        'extra': false,
      },
    ];
    for (final reply in variants) {
      messenger.setMockMethodCallHandler(channel, (_) async => reply);
      await expectLater(
        service.start(_id),
        _failure('invalid_shared_spend_session'),
      );
    }
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => _event('error', {'code': 'camera_permission'}),
    );
    await expectLater(service.start(_id), _failure('camera_permission'));
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => _event('error', {'code': 'private-provider-detail'}),
    );
    await expectLater(
      service.start(_id),
      _failure('invalid_shared_spend_event'),
    );
  });

  test(
    'maps only native stable platform codes without provider details',
    () async {
      final service = PlatformSharedSpendService();
      for (final (native, expected) in const [
        ('vault_inactive', 'inactive'),
        ('vault_busy', 'busy'),
        ('vault_cancelled', 'cancelled'),
        ('vault_expired', 'expired'),
        ('vault_denied', 'denied'),
        ('vault_unavailable', 'unavailable'),
        ('vault_authentication_cancelled', 'authentication_cancelled'),
        ('vault_authentication_failed', 'authentication_failed'),
        ('vault_authentication_locked', 'authentication_locked'),
        ('vault_authentication_timeout', 'authentication_timeout'),
        ('vault_authentication_unavailable', 'authentication_unavailable'),
        ('vault_missing', 'missing'),
        ('vault_corrupt', 'corrupt'),
        ('vault_storage', 'storage'),
        ('vault_native', 'native'),
        ('vault_invalid_input', 'invalid_input'),
        ('vault_binding_mismatch', 'binding_mismatch'),
        ('vault_signing_failed', 'signing_failed'),
        ('vault_camera_permission', 'camera_permission'),
        ('vault_network_mismatch', 'network_mismatch'),
        (
          'one_time_address_verification_disabled',
          'one_time_address_verification_disabled',
        ),
        (
          'vault_one_time_address_verification_disabled',
          'one_time_address_verification_disabled',
        ),
        ('unsupported_request', 'unsupported_request'),
        ('unsupported_version', 'unsupported_version'),
        ('vault_unsupported_request', 'unsupported_request'),
        ('vault_unsupported_version', 'unsupported_version'),
        (
          'vault_round_continuation_unavailable',
          'round_continuation_unavailable',
        ),
        ('vault_consensus_branch_expiry', 'consensus_branch_expiry'),
      ]) {
        messenger.setMockMethodCallHandler(
          channel,
          (_) => throw PlatformException(
            code: native,
            message: 'private provider detail must not cross the adapter',
          ),
        );
        await expectLater(service.start(_id), _failure(expected));
        if (expected == 'one_time_address_verification_disabled') {
          await expectLater(
            service.acknowledgeRoundScanHidden(_id, _handle),
            _failure(expected),
          );
        }
      }

      for (final (native, kind) in const [
        ('vault_custody_missing', CustodyFaultKind.missing),
        ('vault_custody_corrupt', CustodyFaultKind.corrupt),
      ]) {
        messenger.setMockMethodCallHandler(
          channel,
          (_) => throw PlatformException(
            code: native,
            message: 'private provider detail must not cross the adapter',
          ),
        );
        await expectLater(
          service.start(_id),
          throwsA(
            isA<CustodyFault>().having((fault) => fault.kind, 'kind', kind),
          ),
        );
      }

      for (final unknown in ['invalid_argument', 'vault_provider_detail']) {
        messenger.setMockMethodCallHandler(
          channel,
          (_) => throw PlatformException(
            code: unknown,
            message: _review.toString(),
          ),
        );
        await expectLater(
          service.start(_id),
          _failure('shared_spend_unavailable'),
        );
      }
    },
  );
}
