import 'support/response_schedule.dart';
import 'support/packed_qr.dart';

import 'package:vizor_vault/core/qr/response_limits.dart';

import 'support/wallet_context_fixture.dart';
import 'support/credential_terminal_fixture.dart';

import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/custody_fault.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/signing/native/signing_round_client.dart';

final _review = jsonDecode(
  File('../fixtures/app/spend_v2_review.json').readAsStringSync(),
) as Map<String, dynamic>;

const _id = 'abababababababababababababababababababababababababababababababab';
const _other =
    'cdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcdcd';
const _handle =
    'efefefefefefefefefefefefefefefefefefefefefefefefefefefefefefefef';
const _display =
    '1212121212121212121212121212121212121212121212121212121212121212';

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
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  const codec = StandardMethodCodec();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  tearDown(() => mockCredentialMethods(messenger, channel, null));

  Future<void> emit(String method, Object? arguments) =>
      messenger.handlePlatformMessage(
        channel.name,
        codec.encodeMethodCall(MethodCall(method, arguments)),
        (_) {},
      );

  test('presentation schema: owner phase needs no display lifetime', () async {
    final calls = <String>[];
    mockCredentialMethods(messenger, channel, (call) async {
      calls.add(call.method);
      return switch (call.method) {
        'startSigningScan' => {
          'version': 1,
          'id': _id,
          'handle': _handle,
          'phase': 'scanning',
          'replacementCandidate': false,
          'signingRound': true,
        },
        'cancelSigningScan' => {
          'version': 1,
          'id': _id,
          'status': 'revoked',
          'retained': false,
        },
        _ => throw StateError('Unexpected method'),
      };
    });
    final service = PlatformSigningRoundClient(
      selectedContext: fixtureWalletContext,
      credentialOperations: const TerminalCredentialRunner(),
    );
    final session = await service.start(_id);
    expect(session.id, _id);
    expect(session.handle, _handle);
    expect(session.signingRound, isTrue);
    await service.cancel(_id);
    expect(calls, ['startSigningScan', 'cancelSigningScan']);
  });

  test('presentation schema: rejects retired display lifetime field', () async {
    mockCredentialMethods(
      messenger,
      channel,
      (call) async => {
        'version': 1,
        'id': _id,
        'handle': _handle,
        'phase': 'scanning',
        'replacementCandidate': false,
        'signingRound': true,
        'lifetime': {'kind': 'untimed'},
      },
    );
    final service = PlatformSigningRoundClient(
      selectedContext: fixtureWalletContext,
      credentialOperations: const TerminalCredentialRunner(),
    );
    await expectLater(
      service.start(_id),
      _failure('invalid_shared_spend_session'),
    );
  });

  test(
    'uses exact frozen method arguments and accepts exact replies',
    () async {
      final calls = <MethodCall>[];
      mockCredentialMethods(messenger, channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'startSigningScan' => {
            'version': 1,
            'id': _id,
            'handle': _handle,
            'phase': 'scanning',
            'replacementCandidate': false,
            'signingRound': true,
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
            ...responseSchedule(2),
          },
          'sharedSpendResponseFrame' => {
            'version': 1,
            'id': _id,
            'displayId': _display,
            'index': 1,
            'count': 2,
            'size': 21,
            'modules': packedQr(('0' * (21 * 21))),
          },
          'cancelSigningScan' => {
            'version': 1,
            'id': _id,
            'status': 'revoked',
            'retained': false,
          },
          'acknowledgeSharedSpendHidden' => {
            'version': 1,
            'id': _id,
            'status': 'closed',
          },
          _ => throw StateError('Unexpected method'),
        };
      });
      final service = PlatformSigningRoundClient(
        selectedContext: fixtureWalletContext,
        credentialOperations: const TerminalCredentialRunner(),
      );
      final binding = SharedRoundBinding.fromNative({
        'reviewId': _handle,
        'binding': _handle,
      });

      final session = await service.start(_id);
      expect(session.id, _id);
      expect(session.handle, _handle);
      expect(session.signingRound, isTrue);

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

      expect(calls.map((call) => call.method), [
        'startSigningScan',
        'finishSharedSpend',
        'sharedSpendResponseFrame',
        'cancelSigningScan',
      ]);
      expect(calls[0].arguments, {'version': 1, 'id': _id});
      expect(calls[1].arguments, {
        'version': 1,
        'id': _id,
        'reviewId': _handle,
        'binding': _handle,
      });
      expect(calls[2].arguments, {
        'version': 1,
        'id': _id,
        'displayId': _display,
        'index': 1,
      });
    },
  );

  test('rejects wrong owner and replay frame metadata', () async {
    var reply = <String, dynamic>{
      'version': 1,
      'id': _id,
      'phase': 'response',
      'displayId': _display,
      ...responseSchedule(2),
    };
    var calls = 0;
    mockCredentialMethods(messenger, channel, (call) async {
      calls++;
      if (call.method == 'finishSharedSpend') return reply;
      return <String, dynamic>{
        'version': 1,
        'id': _id,
        'displayId': _display,
        'index': 0,
        'count': 2,
        'size': 21,
        'modules': packedQr(('0' * 441)),
      };
    });
    final service = PlatformSigningRoundClient(
      selectedContext: fixtureWalletContext,
      credentialOperations: const TerminalCredentialRunner(),
    );
    final binding = SharedRoundBinding.fromNative({
      'reviewId': _handle,
      'binding': _handle,
    });
    final response = await service.finish(_id, binding);
    final before = calls;
    await expectLater(
      service.responseFrame(_other, response, 0),
      _failure('invalid_shared_spend_frame'),
    );
    await expectLater(
      service.responseFrame(
        _id,
        response,
        response.primarySlots + 2 * response.coarserFrameCounts.single,
      ),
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
        'modules': packedQr(('0' * 441)),
      };
      mutation(frameReply);
      mockCredentialMethods(messenger, channel, (_) async => frameReply);
      await expectLater(
        service.responseFrame(_id, response, 0),
        _failure('invalid_shared_spend_frame'),
      );
    }

    reply = {...reply, 'id': _other};
    mockCredentialMethods(messenger, channel, (_) async => reply);
    await expectLater(
      service.finish(_id, binding),
      _failure('invalid_shared_spend_response'),
    );
  });

  test('preserves the response frame budget for an approved request', () async {
    final service = PlatformSigningRoundClient(
      selectedContext: fixtureWalletContext,
      credentialOperations: const TerminalCredentialRunner(),
    );
    for (final count in [1, 40, 41, 64, 65, 149, 150, 219]) {
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => {
          'version': 1,
          'id': _id,
          'phase': 'response',
          'displayId': _display,
          ...responseSchedule(count),
        },
      );
      final binding = SharedRoundBinding.fromNative({
        'reviewId': _handle,
        'binding': _handle,
      });
      if (count <= ResponseLimits.maximumFrames) {
        expect((await service.finish(_id, binding)).frameCount, count);
      } else {
        await expectLater(
          service.finish(_id, binding),
          _failure('invalid_shared_spend_response'),
        );
      }
    }
    mockCredentialMethods(
      messenger,
      channel,
      (_) async => {
        'version': 1,
        'id': _id,
        'phase': 'response',
        'displayId': _display,
        ...responseSchedule(256),
      },
    );
    await expectLater(
      service.finish(
        _id,
        SharedRoundBinding.fromNative({
          'reviewId': _handle,
          'binding': _handle,
        }),
      ),
      _failure('invalid_shared_spend_response'),
    );
  });

  test(
    'takes the slot schedule that native code passes on from Rust',
    () async {
      final service = PlatformSigningRoundClient(
        selectedContext: fixtureWalletContext,
        credentialOperations: const TerminalCredentialRunner(),
      );
      final binding = SharedRoundBinding.fromNative({
        'reviewId': _handle,
        'binding': _handle,
      });
      final fixture = jsonDecode(
        File('../fixtures/mobile/response-schedules.json').readAsStringSync(),
      ) as Map<String, dynamic>;
      final cases = (fixture['cases'] as List).cast<Map<String, dynamic>>();
      expect(cases, isNotEmpty);
      for (final shape in cases) {
        mockCredentialMethods(
          messenger,
          channel,
          (_) async => {
            'version': 1,
            'id': _id,
            'phase': 'response',
            'displayId': _display,
            'canonicalBytes': shape['canonicalBytes'],
            'frameCount': shape['frameCount'],
            'coarserFrameCounts': shape['coarserFrameCounts'],
            'repairFrameCount': shape['repairFrameCount'],
          },
        );
        final response = await service.finish(_id, binding);
        final bytes = shape['canonicalBytes'];
        expect(response.repairFrameCount, shape['repairFrameCount']);
        final starts = (shape['starts'] as List).cast<List<dynamic>>();
        final slots = shape['slotCount'] as int;
        for (var part = 0; part < starts.length; part++) {
          final end = part + 1 < starts.length
              ? starts[part + 1][0] as int
              : slots;
          for (final index in [starts[part][0] as int, end - 1]) {
            expect(
              response.countForSlot(index),
              starts[part][1],
              reason: '$bytes bytes, slot $index',
            );
          }
        }
        expect(response.countForSlot(slots), isNull);
      }
    },
  );

  test('refuses a slot schedule outside the transport limits', () async {
    final service = PlatformSigningRoundClient(
      selectedContext: fixtureWalletContext,
      credentialOperations: const TerminalCredentialRunner(),
    );
    final binding = SharedRoundBinding.fromNative({
      'reviewId': _handle,
      'binding': _handle,
    });
    // The three cycles use 72 of the 512 playback slots.
    final limit = <String, Object?>{
      'version': 1,
      'id': _id,
      'phase': 'response',
      'displayId': _display,
      'canonicalBytes': 10000,
      'frameCount': 12,
      'coarserFrameCounts': [24],
      'repairFrameCount': 12,
    };
    mockCredentialMethods(messenger, channel, (_) async => limit);
    expect((await service.finish(_id, binding)).repairFrameCount, 12);
    for (final (key, bad) in <(String, Object?)>[
      ('canonicalBytes', 0),
      ('canonicalBytes', 131073),
      ('coarserFrameCounts', [12]),
      ('coarserFrameCounts', [40, 20]),
      ('coarserFrameCounts', [20, 129]),
      ('coarserFrameCounts', [20, 40, 80]),
      ('coarserFrameCounts', [127, 128]),
      ('coarserFrameCounts', ['20']),
      ('repairFrameCount', -1),
      ('repairFrameCount', 11),
      ('repairFrameCount', 13),
      ('repairFrameCount', '0'),
    ]) {
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => {...limit, key: bad},
      );
      await expectLater(
        service.finish(_id, binding),
        _failure('invalid_shared_spend_response'),
        reason: '$key: $bad',
      );
    }
    // Exactly one coarser cycle fits and its length must be doubled.
    for (final coarser in [
      [80],
      [120],
      [65, 128],
      [64, 128],
    ]) {
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => {
          ...limit,
          'frameCount': 40,
          'coarserFrameCounts': coarser,
          'repairFrameCount': 40,
        },
      );
      await expectLater(
        service.finish(_id, binding),
        coarser.length != 1 || coarser.single != 80
            ? _failure('invalid_shared_spend_response')
            : completion(isA<SharedSpendResponse>()),
        reason: '$coarser',
      );
    }
    for (final key in [
      'canonicalBytes',
      'coarserFrameCounts',
      'repairFrameCount',
    ]) {
      mockCredentialMethods(
        messenger,
        channel,
        (_) async => Map<String, Object?>.of(limit)..remove(key),
      );
      await expectLater(
        service.finish(_id, binding),
        _failure('invalid_shared_spend_response'),
        reason: 'without $key',
      );
    }
  });

  test('preserves stable frame and closure error envelopes', () async {
    final service = PlatformSigningRoundClient(
      selectedContext: fixtureWalletContext,
      credentialOperations: const TerminalCredentialRunner(),
    );
    final binding = SharedRoundBinding.fromNative({
      'reviewId': _handle,
      'binding': _handle,
    });
    mockCredentialMethods(messenger, channel, (call) async {
      if (call.method == 'finishSharedSpend') {
        return {
          'version': 1,
          'id': _id,
          'phase': 'response',
          'displayId': _display,
          ...responseSchedule(1),
        };
      }
      if (call.method == 'sharedSpendResponseFrame') {
        return _event('error', {'code': 'expired'});
      }
      if (call.method == 'terminateSigningOperation') {
        return _event('error', {'code': 'storage'});
      }
      throw StateError('Unexpected method');
    });

    final response = await service.finish(_id, binding);
    await expectLater(
      service.responseFrame(_id, response, 0),
      _failure('expired'),
    );
    await expectLater(service.terminate(_id), _failure('storage'));
  });

  test('promotes only fixed custody error envelopes to typed faults', () async {
    final service = PlatformSigningRoundClient(
      selectedContext: fixtureWalletContext,
      credentialOperations: const TerminalCredentialRunner(),
    );
    final binding = SharedRoundBinding.fromNative({
      'reviewId': _handle,
      'binding': _handle,
    });
    mockCredentialMethods(messenger, channel, (call) async {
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
      final service = PlatformSigningRoundClient(
        selectedContext: fixtureWalletContext,
        credentialOperations: const TerminalCredentialRunner(),
      );
      final events = <SharedSpendEvent>[];
      final accounts = <String>[];
      final subscriptions = [
        service.events.listen(events.add),
        PlatformAccountClient(
          selectedContext: fixtureWalletContext,
          credentialOperations: const TerminalCredentialRunner(),
        ).privacyRevocations.listen(accounts.add),
      ];

      await emit('privacyRevoked', {
        'version': 1,
        'kind': 'account',
        'id': _other,
      });
      await emit(
        'sharedSpendEvent',
        _event('scanProgress', {'uniqueFragments': 2, 'expectedFragments': 3}),
      );
      await emit('sharedSpendEvent', _event('scanReady', {'handle': _handle}));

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

  test(
    'all round progress uses the current fragment limits without a flat mode',
    () {
      Object event(int expected) => _event('scanProgress', {
        'uniqueFragments': 1,
        'expectedFragments': expected,
      });

      expect(
        SharedSpendEvent.fromNative(event(128)),
        isA<SharedSpendScanProgress>(),
      );
      expect(
        SharedSpendEvent.fromNative(event(129)),
        isA<SharedSpendScanProgress>(),
      );
      expect(
        SharedSpendEvent.fromNative(event(256)),
        isA<SharedSpendScanProgress>(),
      );
      expect(
        () => SharedSpendEvent.fromNative(event(257)),
        _failure('invalid_shared_spend_event'),
      );
    },
  );

  test('rejects unknown event shapes and exposes only stable error codes', () {
    final revoked = SharedSpendEvent.fromNative(
      _event('revoked', <String, dynamic>{}),
    );
    expect(revoked, isA<SharedSpendRevoked>());
    expect(revoked.id, _id);
    expect(
      (revoked as SharedSpendRevoked).cause,
      SharedSpendRevocationCause.other,
    );
    for (final cause in SharedSpendRevocationCause.values) {
      final event = SharedSpendEvent.fromNative(
        _event('revoked', {'cause': cause.name}),
      );
      expect((event as SharedSpendRevoked).cause, cause);
    }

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
      'mixed_purpose',
      'signing_failed',
      'unsupported_request',
      'unsupported_version',
      'round_continuation_unavailable',
      'orchard_inflow',
      'external_sapling_recipient',
      'sapling_new_funds',
      'expiry_out_of_range',
      'unreviewable_memo',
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
        ..._event('scanReady', {'handle': _handle}),
        'x': 0,
      },
      _event('scanReady', {
        'handle': _handle,
        'lifetime': {'kind': 'untimed'},
      }),
      _event('scanReady', {'handle': 1}),
      _event('scanReady', {'handle': _handle.toUpperCase()}),
      _event('scanProgress', {
        'uniqueFragments': 1,
        'expectedFragments': 2,

        'extra': false,
      }),
      _event('revoked', {'code': 'cancelled'}),
      _event('revoked', {'cause': null}),
      _event('revoked', {'cause': 'unknown'}),
      _event('revoked', {'cause': 'capture', 'extra': true}),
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
    final service = PlatformSigningRoundClient(
      selectedContext: fixtureWalletContext,
      credentialOperations: const TerminalCredentialRunner(),
    );
    final variants = <Map<String, dynamic>>[
      {
        'version': 1,
        'id': _other,
        'handle': _handle,
        'phase': 'scanning',
        'replacementCandidate': false,
        'signingRound': true,
      },
      {
        'version': 1,
        'id': _id,
        'handle': _handle.toUpperCase(),
        'phase': 'scanning',
        'replacementCandidate': false,
        'signingRound': true,
      },
      {
        'version': 1,
        'id': _id,
        'handle': _handle,
        'phase': 'scanning',
        'replacementCandidate': false,
        'signingRound': false,
      },
      {'version': 1, 'id': _id, 'handle': _handle, 'phase': 'scanReady'},
      {
        'version': 1,
        'id': _id,
        'handle': _handle,
        'phase': 'scanning',
        'replacementCandidate': false,
        'signingRound': true,
        'lifetime': {'kind': 'untimed'},
      },
      {
        'version': 1,
        'id': _id,
        'handle': _handle,
        'phase': 'scanning',
        'replacementCandidate': false,
        'signingRound': true,

        'extra': false,
      },
    ];
    for (final reply in variants) {
      mockCredentialMethods(messenger, channel, (_) async => reply);
      await expectLater(
        service.start(_id),
        _failure('invalid_shared_spend_session'),
      );
    }
    mockCredentialMethods(
      messenger,
      channel,
      (_) async => _event('error', {'code': 'camera_permission'}),
    );
    await expectLater(service.start(_id), _failure('camera_permission'));
    mockCredentialMethods(
      messenger,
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
      final service = PlatformSigningRoundClient(
        selectedContext: fixtureWalletContext,
        credentialOperations: const TerminalCredentialRunner(),
      );
      for (final (native, expected) in const [
        ('vault_inactive', 'inactive'),
        ('vault_busy', 'busy'),
        ('vault_cancelled', 'cancelled'),
        ('vault_expired', 'expired'),
        ('vault_denied', 'denied'),
        (
          'vault_biometric_policy_changed_face_id',
          'biometric_policy_changed_face_id',
        ),
        (
          'vault_biometric_policy_changed_touch_id',
          'biometric_policy_changed_touch_id',
        ),
        (
          'vault_biometric_policy_changed_optic_id',
          'biometric_policy_changed_optic_id',
        ),
        (
          'vault_biometric_policy_changed_fingerprint',
          'biometric_policy_changed_fingerprint',
        ),
        (
          'vault_biometric_policy_changed_biometrics',
          'biometric_policy_changed_biometrics',
        ),
        ('vault_unavailable', 'unavailable'),
        ('vault_missing', 'missing'),
        ('vault_corrupt', 'corrupt'),
        ('vault_storage', 'storage'),
        ('vault_native', 'native'),
        ('vault_invalid_input', 'invalid_input'),
        ('vault_binding_mismatch', 'binding_mismatch'),
        ('vault_mixed_purpose', 'mixed_purpose'),
        ('mixed_purpose', 'shared_spend_unavailable'),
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
        ('vault_pq_transparent_not_owned', 'pq_transparent_not_owned'),
        ('unsupported_request', 'unsupported_request'),
        ('unsupported_version', 'unsupported_version'),
        ('vault_unsupported_request', 'unsupported_request'),
        ('vault_unsupported_version', 'unsupported_version'),
        (
          'vault_round_continuation_unavailable',
          'round_continuation_unavailable',
        ),
        ('vault_orchard_inflow', 'orchard_inflow'),
        ('vault_external_sapling_recipient', 'external_sapling_recipient'),
        ('vault_sapling_new_funds', 'sapling_new_funds'),
        ('vault_consensus_branch_expiry', 'consensus_branch_expiry'),
        ('vault_unreviewable_memo', 'unreviewable_memo'),
        ('vault_expiry_out_of_range', 'expiry_out_of_range'),
      ]) {
        mockCredentialMethods(
          messenger,
          channel,
          (_) => throw PlatformException(
            code: native,
            message: 'private provider detail must not cross the adapter',
          ),
        );
        await expectLater(service.start(_id), _failure(expected));
        if (expected.startsWith('biometric_policy_changed_')) {
          await expectLater(
            service.finish(
              _id,
              SharedRoundBinding.fromNative({
                'reviewId': _handle,
                'binding': _handle,
              }),
            ),
            _failure(expected),
          );
        }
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
        mockCredentialMethods(
          messenger,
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
        mockCredentialMethods(
          messenger,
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
