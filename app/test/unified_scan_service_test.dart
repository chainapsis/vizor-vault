import 'support/wallet_context_fixture.dart';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';

const _id = '1111111111111111111111111111111111111111111111111111111111111111';
const _neutral =
    '2222222222222222222222222222222222222222222222222222222222222222';
const _selected =
    '3333333333333333333333333333333333333333333333333333333333333333';

Map<String, dynamic> _lifetime({required bool timed, int remaining = 900}) =>
    timed ? {'kind': 'timed', 'remainingMs': remaining} : {'kind': 'untimed'};

Map<String, dynamic> _start({bool timed = true}) => {
  'version': 1,
  'id': _id,
  'handle': _neutral,
  'generation': 7,
  'phase': 'scanning',
  'lifetime': _lifetime(timed: timed),
};

Map<String, dynamic> _selection({
  String kind = 'request',
  bool timed = true,
  int remaining = 800,
  String handle = _selected,
  String requestState = 'scanning',
  bool signingRound = true,
}) => {
  'version': 1,
  'id': _id,
  'handle': _neutral,
  'generation': 7,
  'selection': kind,
  'session': {
    'version': 1,
    'id': _id,
    'handle': handle,
    if (kind == 'request') ...{
      'phase': 'scanning',
      'lifetime': _lifetime(timed: timed, remaining: remaining),
      'stagedFinalCandidate': false,
      'signingRound': signingRound,
    } else
      'lifetime': _lifetime(timed: timed, remaining: remaining),
  },
  if (kind == 'request') 'requestState': requestState,
  if (kind == 'request')
    'progress': {'uniqueFragments': 1, 'expectedFragments': 9},
};

Map<String, dynamic> _selectedSnapshot({
  String phase = 'scanning',
  int revision = 11,
  bool consumed = false,
  int remaining = 700,
  String code = 'native',
}) => {
  'version': 1,
  'id': _id,
  'handle': _selected,
  'status': 'snapshot',
  'revision': revision,
  'phase': phase,
  'consumed': consumed,
  if (phase == 'scanning' || phase == 'scanReady') ...{
    'progress': {'uniqueFragments': 3, 'expectedFragments': 9},
    'lifetime': _lifetime(timed: true, remaining: remaining),
  } else
    'code': code,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'requires bounded actual adoption counters without inferred defaults',
    () {
      final neutral = UnifiedScanSession.fromReply(_start(), _id);
      for (final progress in <Object?>[
        null,
        {'uniqueFragments': 0, 'expectedFragments': 9},
        {'uniqueFragments': true, 'expectedFragments': 9},
        {'uniqueFragments': 513, 'expectedFragments': 9},
        {'uniqueFragments': 1, 'expectedFragments': 181},
        {'uniqueFragments': 1, 'expectedFragments': 0},
        {'uniqueFragments': 1, 'expectedFragments': 9, 'pixels': <int>[]},
      ]) {
        expect(
          () => UnifiedScanSelection.fromReply(
            {..._selection(), 'progress': progress},
            neutral,
            neutral.lifetime,
          ),
          throwsA(isA<NativeFailure>()),
        );
      }
      final parsed = UnifiedScanSelection.fromReply(
        {
          ..._selection(),
          'progress': {'uniqueFragments': 3, 'expectedFragments': 17},
        },
        neutral,
        neutral.lifetime,
      ) as UnifiedRequestSelection;
      expect(parsed.progress.uniqueFragments, 3);
      expect(parsed.progress.expectedFragments, 17);
    },
  );

  test('unified request selection accepts explicit signing-round sessions', () {
    final neutral = UnifiedScanSession.fromReply(_start(), _id);
    final selection = UnifiedScanSelection.fromReply(
      {
        ..._selection(signingRound: true),
        'progress': {'uniqueFragments': 1, 'expectedFragments': 180},
      },
      neutral,
      neutral.lifetime,
    ) as UnifiedRequestSelection;

    expect(selection.session.signingRound, isTrue);
    expect(selection.progress.expectedFragments, 180);
  });

  test('unified request selection requires an explicit session mode', () {
    final neutral = UnifiedScanSession.fromReply(_start(), _id);
    final reply = _selection();
    (reply['session'] as Map<String, dynamic>).remove('signingRound');

    expect(
      () => UnifiedScanSelection.fromReply(reply, neutral, neutral.lifetime),
      throwsA(isA<NativeFailure>()),
    );
  });

  test('selected mailbox accepts only exact phase-specific snapshots', () {
    final neutral = UnifiedScanSession.fromReply(_start(), _id);
    final selection = UnifiedScanSelection.fromReply(
      _selection(),
      neutral,
      neutral.lifetime,
    ) as UnifiedRequestSelection;

    for (final phase in ['scanning', 'scanReady']) {
      final parsed = SelectedScanState.fromReply(
        _selectedSnapshot(phase: phase),
        selection,
      );
      expect(parsed, isA<SelectedScanSnapshot>());
      final snapshot = parsed as SelectedScanSnapshot;
      expect(snapshot.phase.name, phase);
      expect(snapshot.revision, 11);
      expect(snapshot.consumed, isFalse);
      expect(snapshot.progress!.uniqueFragments, 3);
      expect(
        (snapshot.lifetime! as TimedQrLifetime).remaining,
        const Duration(milliseconds: 700),
      );
      expect(snapshot.code, isNull);
    }

    for (final phase in ['error', 'revoked']) {
      final parsed = SelectedScanState.fromReply(
        _selectedSnapshot(phase: phase, code: 'cancelled'),
        selection,
      ) as SelectedScanSnapshot;
      expect(parsed.phase.name, phase);
      expect(parsed.code, 'cancelled');
      expect(parsed.progress, isNull);
      expect(parsed.lifetime, isNull);
    }

    final refusal = SelectedScanState.fromReply(
      _selectedSnapshot(
        phase: 'error',
        code: 'one_time_address_verification_disabled',
      ),
      selection,
    ) as SelectedScanSnapshot;
    expect(refusal.code, 'one_time_address_verification_disabled');
    expect(refusal.progress, isNull);
    expect(refusal.lifetime, isNull);
    expect(
      () => SelectedScanState.fromReply(
        _selectedSnapshot(phase: 'error', code: 'vendor-secret-code'),
        selection,
      ),
      throwsA(isA<NativeFailure>()),
    );

    for (final status in ['retired', 'absent']) {
      expect(
        SelectedScanState.fromReply({
          'version': 1,
          'id': _id,
          'handle': _selected,
          'status': status,
        }, selection),
        isA<SelectedScanUnavailable>(),
      );
    }
  });

  test('selected mailbox preserves signing-round progress limits', () {
    final neutral = UnifiedScanSession.fromReply(_start(), _id);
    final selection = UnifiedScanSelection.fromReply(
      {
        ..._selection(signingRound: true),
        'progress': {'uniqueFragments': 1, 'expectedFragments': 180},
      },
      neutral,
      neutral.lifetime,
    ) as UnifiedRequestSelection;

    final parsed = SelectedScanState.fromReply({
      ..._selectedSnapshot(),
      'progress': {'uniqueFragments': 3, 'expectedFragments': 180},
    }, selection) as SelectedScanSnapshot;

    expect(parsed.progress?.expectedFragments, 180);
  });

  test(
    'selected ready retains multipart counters and rejects terminal ABI zeros',
    () {
      final neutral = UnifiedScanSession.fromReply(_start(), _id);
      final selection = UnifiedScanSelection.fromReply(
        _selection(),
        neutral,
        neutral.lifetime,
      ) as UnifiedRequestSelection;
      final ready = {
        ..._selectedSnapshot(phase: 'scanReady'),
        'progress': {'uniqueFragments': 2, 'expectedFragments': 5},
      };
      final parsed =
          SelectedScanState.fromReply(ready, selection) as SelectedScanSnapshot;
      expect(parsed.phase, SelectedScanPhase.scanReady);
      expect(parsed.progress!.uniqueFragments, 2);
      expect(parsed.progress!.expectedFragments, 5);
      for (final counters in [(0, 0), (0, 5), (2, 0), (513, 5), (2, 181)]) {
        expect(
          () => SelectedScanState.fromReply({
            ...ready,
            'progress': {
              'uniqueFragments': counters.$1,
              'expectedFragments': counters.$2,
            },
          }, selection),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  test(
    'selected mailbox rejects extra, stale, impossible, and extending state',
    () {
      final neutral = UnifiedScanSession.fromReply(_start(), _id);
      final selection = UnifiedScanSelection.fromReply(
        _selection(),
        neutral,
        neutral.lifetime,
      ) as UnifiedRequestSelection;
      for (final invalid in <Object?>[
        {..._selectedSnapshot(), 'extra': true},
        {..._selectedSnapshot(), 'id': 'a' * 64},
        {..._selectedSnapshot(), 'handle': _neutral},
        {..._selectedSnapshot(), 'revision': 0},
        {..._selectedSnapshot(), 'consumed': 1},
        {..._selectedSnapshot(), 'phase': 'ready'},
        {
          ..._selectedSnapshot(phase: 'error'),
          'progress': {'uniqueFragments': 3, 'expectedFragments': 9},
        },
        _selectedSnapshot(remaining: 801),
        {
          ..._selectedSnapshot(),
          'progress': {'uniqueFragments': 0, 'expectedFragments': 9},
        },
        {
          ..._selectedSnapshot(),
          'progress': {'uniqueFragments': 1, 'expectedFragments': 181},
        },
        {
          'version': 1,
          'id': _id,
          'handle': _selected,
          'status': 'absent',
          'revision': 1,
        },
      ]) {
        expect(
          () => SelectedScanState.fromReply(invalid, selection),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  test('selected state hints require exact nonzero identity and revision', () {
    final hint = SelectedScanStateHint.fromPlatform({
      'version': 1,
      'id': _id,
      'handle': _selected,
      'revision': 12,
    });
    expect(hint?.id, _id);
    expect(hint?.handle, _selected);
    expect(hint?.revision, 12);
    for (final invalid in [
      null,
      {'version': 1, 'id': _id, 'handle': _selected, 'revision': 0},
      {'version': 1, 'id': _id, 'handle': '0' * 64, 'revision': 1},
      {
        'version': 1,
        'id': _id,
        'handle': _selected,
        'revision': 1,
        'extra': true,
      },
    ]) {
      expect(SelectedScanStateHint.fromPlatform(invalid), isNull);
    }
  });

  test('platform routes only exact selected mailbox hints', () async {
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    const codec = StandardMethodCodec();
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    final observed = <SelectedScanStateHint>[];
    final subscription = PlatformUnifiedScanClient(
      selectedContext: fixtureWalletContext,
    ).selectedStateHints.listen(observed.add);
    addTearDown(subscription.cancel);

    Future<void> hint(Object? arguments) => messenger.handlePlatformMessage(
      channel.name,
      codec.encodeMethodCall(MethodCall('selectedScanStateChanged', arguments)),
      (_) {},
    );

    await hint({'version': 1, 'id': _id, 'handle': _selected, 'revision': 17});
    await hint({
      'version': 1,
      'id': _id,
      'handle': _selected,
      'revision': 18,
      'extra': true,
    });
    expect(observed, hasLength(1));
    expect(observed.single.revision, 17);
  });

  test(
    'presentation receipt binds the exact selected identity and absence',
    () async {
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Object? response;
      MethodCall? observed;
      mockWalletMethods(messenger, channel, (call) async {
        observed = call;
        return response;
      });
      addTearDown(() => mockWalletMethods(messenger, channel, null));
      final neutral = UnifiedScanSession.fromReply(_start(), _id);
      final selected = UnifiedScanSelection.fromReply(
        _selection(),
        neutral,
        neutral.lifetime,
      );
      final exact = <String, Object>{
        'version': 1,
        'id': _id,
        'handle': _selected,
        'selection': 'request',
        'status': 'hidden',
      };
      final service = PlatformUnifiedScanClient(
        selectedContext: fixtureWalletContext,
      );
      for (final invalid in [
        {...exact, 'id': 'a' * 64},
        {...exact, 'handle': _neutral},
        {...exact, 'selection': 'address'},
        {...exact, 'status': 'visible'},
        {...exact, 'pixels': <int>[]},
      ]) {
        response = invalid;
        await expectLater(
          service.acknowledgePresentation(selected),
          throwsA(isA<NativeFailure>()),
        );
      }
      response = exact;
      await service.acknowledgePresentation(selected);
      expect(observed!.method, 'acknowledgeScanPresentation');
      expect(observed!.arguments, {
        'version': 1,
        'id': _id,
        'handle': _selected,
        'selection': 'request',
      });
    },
  );

  test('parses only the exact neutral session identity and lifetime', () {
    final session = UnifiedScanSession.fromReply(_start(), _id);
    expect(session.id, _id);
    expect(session.handle, _neutral);
    expect(session.generation, 7);
    expect(
      (session.lifetime as TimedQrLifetime).remaining,
      const Duration(milliseconds: 900),
    );

    for (final invalid in [
      {
        ..._start(),
        'payload': <int>[1, 2, 3],
      },
      {..._start(), 'id': '4' * 64},
      {..._start(), 'id': '0' * 64},
      {..._start(), 'generation': 0},
      {..._start(), 'generation': 0x8000000000000000},
      {..._start(), 'phase': 'candidate'},
    ]) {
      expect(
        () => UnifiedScanSession.fromReply(invalid, _id),
        throwsA(isA<NativeFailure>()),
      );
    }
  });

  test(
    'platform event parsing scopes malformed traffic by strict identity',
    () {
      final malformedCurrent = UnifiedScanEvent.fromPlatform({
        'version': 1,
        'id': _id,
        'handle': _neutral,
        'generation': 7,
        'phase': 'candidate',
        'result': {'lifetime': _lifetime(timed: true)},
        'extra': true,
      });
      expect(malformedCurrent, isA<UnifiedScanInvalid>());
      expect(
        UnifiedScanEvent.fromPlatform({'phase': 'candidate', 'extra': true}),
        isNull,
      );
    },
  );

  test('parses exact unsupported, candidate, and stable error events', () {
    final unsupported = UnifiedScanEvent.fromNative({
      'version': 1,
      'id': _id,
      'handle': _neutral,
      'generation': 7,
      'phase': 'unsupported',
      'result': {'code': 'unsupported_qr', 'detectedNetwork': null},
    });
    expect(unsupported, isA<UnifiedScanUnsupported>());

    final candidate = UnifiedScanEvent.fromNative({
      'version': 1,
      'id': _id,
      'handle': _neutral,
      'generation': 7,
      'phase': 'candidate',
      'result': {'lifetime': _lifetime(timed: false)},
    });
    expect(
      (candidate as UnifiedScanCandidate).lifetime,
      isA<UntimedQrLifetime>(),
    );

    final error = UnifiedScanEvent.fromNative({
      'version': 1,
      'id': _id,
      'handle': _neutral,
      'generation': 7,
      'phase': 'error',
      'result': {'code': 'expired'},
    });
    expect((error as UnifiedScanError).failure.code, 'expired');

    for (final code in [
      'unsupported_qr',
      'unsupported_request',
      'unsupported_version',
      'round_continuation_unavailable',
      'orchard_inflow',
      'external_sapling_recipient',
      'sapling_new_funds',
      'mixed_purpose',
      'expiry_out_of_range',
      'one_time_address_verification_disabled',
      'pq_transparent_signing_disabled',
    ]) {
      final refusal = UnifiedScanEvent.fromNative({
        'version': 1,
        'id': _id,
        'handle': _neutral,
        'generation': 7,
        'phase': 'error',
        'result': {'code': code},
      });
      expect((refusal as UnifiedScanError).failure.code, code);
    }
  });

  test('guidance codes accept only their exact network shape', () {
    for (final (code, network) in [
      ('unsupported_qr', null),
      ('payment_link', null),
      ('address_malformed', null),
      ('address_too_long', 'testnet'),
      ('address_too_long_wrong_network', 'mainnet'),
      ('address_too_long_unavailable_network', 'regtest'),
    ]) {
      final event = UnifiedScanEvent.fromNative({
        'version': 1,
        'id': _id,
        'handle': _neutral,
        'generation': 7,
        'phase': 'unsupported',
        'result': {'code': code, 'detectedNetwork': network},
      });
      expect(event, isA<UnifiedScanUnsupported>());
    }
    for (final (code, network) in [
      ('unsupported_qr', 'mainnet'),
      ('payment_link', 'mainnet'),
      ('address_malformed', 'regtest'),
      ('address_too_long', null),
      ('address_too_long_wrong_network', 'regtest'),
      ('address_too_long_unavailable_network', 'testnet'),
    ]) {
      expect(
        () => UnifiedScanEvent.fromNative({
          'version': 1,
          'id': _id,
          'handle': _neutral,
          'generation': 7,
          'phase': 'unsupported',
          'result': {'code': code, 'detectedNetwork': network},
        }),
        throwsA(isA<NativeFailure>()),
      );
    }
  });

  test('event parser rejects raw data, extra fields, and unknown failures', () {
    for (final result in [
      {
        'lifetime': _lifetime(timed: true),
        'bytes': <int>[1],
      },
      {'code': 'not_frozen'},
    ]) {
      expect(
        () => UnifiedScanEvent.fromNative({
          'version': 1,
          'id': _id,
          'handle': _neutral,
          'generation': 7,
          'phase': result.containsKey('lifetime') ? 'candidate' : 'error',
          'result': result,
        }),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'code',
            'invalid_unified_scan_event',
          ),
        ),
      );
    }
  });

  for (final purpose in UnifiedScanPurpose.values) {
    test(
      'start input v2 explicitly binds ${purpose.name} with existing v1 reply',
      () async {
        const channel = MethodChannel('com.keplr.vizor.vault/native');
        final messenger =
            TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
        MethodCall? received;
        mockWalletMethods(messenger, channel, (call) async {
          received = call;
          return _start();
        });
        addTearDown(() => mockWalletMethods(messenger, channel, null));
        final session = await PlatformUnifiedScanClient(
          selectedContext: fixtureWalletContext,
        ).start(_id, purpose: purpose);
        expect(received!.method, 'startUnifiedScan');
        expect(received!.arguments, {
          'version': 2,
          'id': _id,
          'purpose': purpose.name,
        });
        expect(session.id, _id);
      },
    );
  }

  test(
    'platform failures preserve only admitted codes and normalize unknowns',
    () async {
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var platformCode = 'network_mismatch';
      Object? platformDetails = {
        'version': 1,
        'phase': 'signing-admission',
        'reason': 'inactive',
        'nativeStatus': 5,
      };
      mockWalletMethods(
        messenger,
        channel,
        (_) => throw PlatformException(
          code: platformCode,
          message: 'must not cross the boundary',
          details: platformDetails,
        ),
      );
      addTearDown(() => mockWalletMethods(messenger, channel, null));
      final service = PlatformUnifiedScanClient(
        selectedContext: fixtureWalletContext,
      );

      await expectLater(
        service.start(_id, purpose: UnifiedScanPurpose.any),
        throwsA(
          isA<NativeFailure>()
              .having((failure) => failure.code, 'code', 'network_mismatch')
              .having(
                (failure) => failure.diagnostic?.phase,
                'diagnostic phase',
                'signing-admission',
              )
              .having(
                (failure) => failure.diagnostic?.reason,
                'diagnostic reason',
                'inactive',
              )
              .having(
                (failure) => failure.diagnostic?.nativeStatus,
                'native status',
                5,
              ),
        ),
      );

      platformCode = 'vault_resource_limit';
      await expectLater(
        service.start(_id, purpose: UnifiedScanPurpose.any),
        throwsA(
          isA<NativeFailure>()
              .having((failure) => failure.code, 'code', 'resource_limit')
              .having(
                (failure) => failure.diagnostic?.phase,
                'diagnostic phase',
                'signing-admission',
              ),
        ),
      );

      for (final code in [
        'invalid_input',
        'binding_mismatch',
        'mixed_purpose',
        'signing_failed',
        'unsupported_address',
        'consensus_branch_expiry',
        'expiry_out_of_range',
        'unsupported_qr',
        'unsupported_request',
        'unsupported_version',
        'one_time_address_verification_disabled',
        'pq_transparent_signing_disabled',
      ]) {
        platformCode = 'vault_$code';
        await expectLater(
          service.start(_id, purpose: UnifiedScanPurpose.any),
          throwsA(
            isA<NativeFailure>().having(
              (failure) => failure.code,
              'code',
              code,
            ),
          ),
        );
      }

      platformCode = 'one_time_address_verification_disabled';
      await expectLater(
        service.start(_id, purpose: UnifiedScanPurpose.any),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'code',
            'one_time_address_verification_disabled',
          ),
        ),
      );

      platformCode = 'vendor-secret-code';
      await expectLater(
        service.start(_id, purpose: UnifiedScanPurpose.any),
        throwsA(
          isA<NativeFailure>()
              .having(
                (failure) => failure.code,
                'code',
                'unified_scan_unavailable',
              )
              .having(
                (failure) => failure.diagnostic?.phase,
                'diagnostic phase',
                'signing-admission',
              )
              .having(
                (failure) => failure.diagnostic?.nativeStatus,
                'native status',
                5,
              ),
        ),
      );

      platformCode = 'vault_vendor-secret-code';
      await expectLater(
        service.start(_id, purpose: UnifiedScanPurpose.any),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'code',
            'unified_scan_unavailable',
          ),
        ),
      );

      platformDetails = {'qr': 'must not cross the boundary'};
      await expectLater(
        service.start(_id, purpose: UnifiedScanPurpose.any),
        throwsA(
          isA<NativeFailure>()
              .having(
                (failure) => failure.code,
                'code',
                'unified_scan_unavailable',
              )
              .having((failure) => failure.diagnostic, 'diagnostic', isNull),
        ),
      );
    },
  );

  test(
    'parses fresh request and address selections without exposing input',
    () {
      final neutral = UnifiedScanSession.fromReply(_start(), _id);
      final request = UnifiedScanSelection.fromReply(
        _selection(requestState: 'scanReady'),
        neutral,
        neutral.lifetime,
      );
      expect(request, isA<UnifiedRequestSelection>());
      expect(
        (request as UnifiedRequestSelection).requestState,
        UnifiedRequestState.scanReady,
      );
      expect(request.session.handle, _selected);

      final address = UnifiedScanSelection.fromReply(
        _selection(kind: 'address'),
        neutral,
        neutral.lifetime,
      );
      expect(address, isA<UnifiedAddressSelection>());
      expect((address as UnifiedAddressSelection).session.handle, _selected);
    },
  );

  test(
    'selection rejects stale identity, reused handles, and lifetime extension',
    () {
      final neutral = UnifiedScanSession.fromReply(_start(), _id);
      for (final invalid in [
        {..._selection(), 'generation': 8},
        _selection(handle: _neutral),
        _selection(handle: '0' * 64),
        _selection(remaining: 901),
        {
          ..._selection(),
          'candidateBytes': <int>[1],
        },
        _selection(requestState: 'ready'),
      ]) {
        expect(
          () => UnifiedScanSelection.fromReply(
            invalid,
            neutral,
            neutral.lifetime,
          ),
          throwsA(isA<NativeFailure>()),
        );
      }
    },
  );

  test('untimed selection stays untimed and cannot cross lifetime kind', () {
    final untimed = UnifiedScanSession.fromReply(_start(timed: false), _id);
    expect(
      UnifiedScanSelection.fromReply(
        _selection(timed: false),
        untimed,
        untimed.lifetime,
      ),
      isA<UnifiedRequestSelection>(),
    );
    expect(
      () => UnifiedScanSelection.fromReply(
        _selection(timed: true),
        untimed,
        untimed.lifetime,
      ),
      throwsA(isA<NativeFailure>()),
    );

    final timed = UnifiedScanSession.fromReply(_start(), _id);
    expect(
      () => UnifiedScanSelection.fromReply(
        _selection(timed: false),
        timed,
        timed.lifetime,
      ),
      throwsA(isA<NativeFailure>()),
    );
  });

  test('request selection rejects staged-final adoption', () {
    final neutral = UnifiedScanSession.fromReply(_start(), _id);
    final invalid = _selection();
    (invalid['session'] as Map<String, dynamic>)['stagedFinalCandidate'] = true;
    expect(
      () => UnifiedScanSelection.fromReply(invalid, neutral, neutral.lifetime),
      throwsA(isA<NativeFailure>()),
    );
  });

  test(
    'platform service uses only the frozen methods and exact identities',
    () async {
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      mockWalletMethods(messenger, channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'startUnifiedScan' => _start(),
          'adoptUnifiedScan' => _selection(),
          'acknowledgeUnifiedScanSelection' => {
            'version': 1,
            'id': _id,
            'handle': _neutral,
            'generation': 7,
            'status': 'adopted',
          },
          'readSelectedScanState' => _selectedSnapshot(),
          'consumeSelectedScanState' => {
            'version': 1,
            'id': _id,
            'handle': _selected,
            'revision': 11,
            'status': 'consumed',
          },
          'cancelUnifiedScan' => {
            'version': 1,
            'id': _id,
            'handle': _neutral,
            'generation': 7,
            'status': 'revoked',
          },
          'acknowledgeUnifiedScanCancelledHidden' => {
            'version': 1,
            'id': _id,
            'handle': _neutral,
            'generation': 7,
            'status': 'closed',
          },
          _ => throw StateError('Unexpected method ${call.method}'),
        };
      });
      addTearDown(() => mockWalletMethods(messenger, channel, null));

      final service = PlatformUnifiedScanClient(
        selectedContext: fixtureWalletContext,
      );
      final session = await service.start(_id, purpose: UnifiedScanPurpose.any);
      final selection = await service.adopt(session, session.lifetime);
      final selectedRequest = selection as UnifiedRequestSelection;
      final state = await service.readSelectedState(selectedRequest);
      expect(state, isA<SelectedScanSnapshot>());
      expect(
        await service.consumeSelectedState(selectedRequest, 11),
        SelectedScanConsumeStatus.consumed,
      );
      await service.acknowledgeSelection(session, selection);
      await service.cancel(session);
      await service.acknowledgeCancelledHidden(session);

      expect(calls.map((call) => call.method), [
        'startUnifiedScan',
        'adoptUnifiedScan',
        'readSelectedScanState',
        'consumeSelectedScanState',
        'acknowledgeUnifiedScanSelection',
        'cancelUnifiedScan',
        'acknowledgeUnifiedScanCancelledHidden',
      ]);
      expect(calls.first.arguments, {
        'version': 2,
        'id': _id,
        'purpose': 'any',
      });
      final identity = {
        'version': 1,
        'id': _id,
        'handle': _neutral,
        'generation': 7,
      };
      expect(calls[1].arguments, identity);
      expect(calls[2].arguments, {
        'version': 1,
        'id': _id,
        'handle': _selected,
      });
      expect(calls[3].arguments, {
        'version': 1,
        'id': _id,
        'handle': _selected,
        'revision': 11,
      });
      expect(calls[4].arguments, {
        ...identity,
        'selection': 'request',
        'selectedHandle': _selected,
      });
      expect(calls[5].arguments, identity);
      expect(calls[6].arguments, identity);
    },
  );
}
