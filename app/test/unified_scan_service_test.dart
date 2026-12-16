import 'support/wallet_context_fixture.dart';

import 'package:flutter/services.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/qr/response_limits.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';

const _id = '1111111111111111111111111111111111111111111111111111111111111111';
const _neutral =
    '2222222222222222222222222222222222222222222222222222222222222222';
const _selected =
    '3333333333333333333333333333333333333333333333333333333333333333';

Map<String, dynamic> _start() => {
  'version': 1,
  'id': _id,
  'handle': _neutral,
  'generation': 7,
  'phase': 'scanning',
};

Map<String, dynamic> _selection({
  String kind = 'request',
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

      'replacementCandidate': false,
      'signingRound': signingRound,
    },
  },
  if (kind == 'request') 'requestState': requestState,
  if (kind == 'request')
    'progress': {'uniqueFragments': 1, 'expectedFragments': 9},
};

Map<String, dynamic> _selectedSnapshot({
  String phase = 'scanning',
  int revision = 11,
  bool consumed = false,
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
  } else
    'code': code,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    for (final (status, androidCode, iosCode) in [
      (1, 'invalid_input', 'native'),
      (11, 'network_mismatch', 'network_mismatch'),
      (26, 'round_continuation_unavailable', 'native'),
      (32, null, null),
      (33, null, 'native'),
    ]) {
      test(
        '$platform selected native status $status keeps its presentation and number',
        () {
          debugDefaultTargetPlatformOverride = platform;
          addTearDown(() => debugDefaultTargetPlatformOverride = null);
          final neutral = UnifiedScanSession.fromReply(_start(), _id);
          final selection = UnifiedScanSelection.fromReply(
            _selection(),
            neutral,
          ) as UnifiedRequestSelection;
          final reply = _selectedSnapshot(phase: 'error')..remove('code');
          reply['nativeStatus'] = status;
          final expected = platform == TargetPlatform.android
              ? androidCode
              : iosCode;
          if (expected == null) {
            expect(
              () => SelectedScanState.fromReply(reply, selection),
              throwsA(
                isA<NativeFailure>().having(
                  (failure) => failure.code,
                  'code',
                  'invalid_selected_scan_state',
                ),
              ),
            );
          } else {
            final parsed = SelectedScanState.fromReply(
              reply,
              selection,
            ) as SelectedScanSnapshot;
            expect(parsed.code, expected);
            expect(parsed.nativeStatus!.wireValue, status);
          }
        },
      );
    }
  }

  test(
    'requires bounded actual adoption counters without inferred defaults',
    () {
      final neutral = UnifiedScanSession.fromReply(_start(), _id);
      for (final progress in <Object?>[
        null,
        {'uniqueFragments': 0, 'expectedFragments': 9},
        {'uniqueFragments': true, 'expectedFragments': 9},
        {
          'uniqueFragments': ResponseLimits.requestUniqueFragments + 1,
          'expectedFragments': 9,
        },
        {
          'uniqueFragments': 1,
          'expectedFragments': ResponseLimits.requestSourceParts + 1,
        },
        {'uniqueFragments': 1, 'expectedFragments': 0},
        {'uniqueFragments': 1, 'expectedFragments': 9, 'pixels': <int>[]},
      ]) {
        expect(
          () => UnifiedScanSelection.fromReply({
            ..._selection(),
            'progress': progress,
          }, neutral),
          throwsA(isA<NativeFailure>()),
        );
      }
      final parsed = UnifiedScanSelection.fromReply({
        ..._selection(),
        'progress': {'uniqueFragments': 3, 'expectedFragments': 17},
      }, neutral) as UnifiedRequestSelection;
      expect(parsed.progress.uniqueFragments, 3);
      expect(parsed.progress.expectedFragments, 17);
    },
  );

  test('unified request selection accepts explicit signing-round sessions', () {
    final neutral = UnifiedScanSession.fromReply(_start(), _id);
    final selection = UnifiedScanSelection.fromReply({
      ..._selection(signingRound: true),
      'progress': {
        'uniqueFragments': 1,
        'expectedFragments': ResponseLimits.requestSourceParts,
      },
    }, neutral) as UnifiedRequestSelection;

    expect(selection.session.signingRound, isTrue);
    expect(
      selection.progress.expectedFragments,
      ResponseLimits.requestSourceParts,
    );
  });

  test('unified request selection requires an explicit session mode', () {
    final neutral = UnifiedScanSession.fromReply(_start(), _id);
    final reply = _selection();
    (reply['session'] as Map<String, dynamic>).remove('signingRound');

    expect(
      () => UnifiedScanSelection.fromReply(reply, neutral),
      throwsA(isA<NativeFailure>()),
    );
  });

  test('selected mailbox accepts only exact phase-specific snapshots', () {
    final neutral = UnifiedScanSession.fromReply(_start(), _id);
    final selection = UnifiedScanSelection.fromReply(
      _selection(),
      neutral,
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
    final selection = UnifiedScanSelection.fromReply({
      ..._selection(signingRound: true),
      'progress': {
        'uniqueFragments': 1,
        'expectedFragments': ResponseLimits.requestSourceParts,
      },
    }, neutral) as UnifiedRequestSelection;

    final parsed = SelectedScanState.fromReply({
      ..._selectedSnapshot(),
      'progress': {
        'uniqueFragments': 3,
        'expectedFragments': ResponseLimits.requestSourceParts,
      },
    }, selection) as SelectedScanSnapshot;

    expect(
      parsed.progress?.expectedFragments,
      ResponseLimits.requestSourceParts,
    );
  });

  test(
    'selected ready retains multipart counters and rejects terminal ABI zeros',
    () {
      final neutral = UnifiedScanSession.fromReply(_start(), _id);
      final selection = UnifiedScanSelection.fromReply(
        _selection(),
        neutral,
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
      for (final counters in [(0, 0), (0, 5), (2, 0), (513, 5), (2, 257)]) {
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

  test('selected mailbox rejects extra, stale, impossible, and retired display metadata', () {
    final neutral = UnifiedScanSession.fromReply(_start(), _id);
    final selection = UnifiedScanSelection.fromReply(
      _selection(),
      neutral,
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
      {
        ..._selectedSnapshot(),
        'lifetime': {'kind': 'untimed'},
      },
      {
        ..._selectedSnapshot(),
        'progress': {'uniqueFragments': 0, 'expectedFragments': 9},
      },
      {
        ..._selectedSnapshot(),
        'progress': {
          'uniqueFragments': 1,
          'expectedFragments': ResponseLimits.requestSourceParts + 1,
        },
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
  });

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
      final selected = UnifiedScanSelection.fromReply(_selection(), neutral);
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
        'result': {},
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
      'result': {},
    });
    expect(candidate, isA<UnifiedScanCandidate>());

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
        'bytes': <int>[1],
      },
      // Status 33 is a signing refusal, outside the unified scan vocabulary.
      {'code': 'pq_transparent_not_owned'},
      {'code': 'not_frozen'},
    ]) {
      expect(
        () => UnifiedScanEvent.fromNative({
          'version': 1,
          'id': _id,
          'handle': _neutral,
          'generation': 7,
          'phase': result.containsKey('bytes') ? 'candidate' : 'error',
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
      );
      expect(address, isA<UnifiedAddressSelection>());
      expect((address as UnifiedAddressSelection).session.handle, _selected);
    },
  );

  test('selection rejects stale identity, reused handles, and retired display metadata', () {
    final neutral = UnifiedScanSession.fromReply(_start(), _id);
    for (final invalid in [
      {..._selection(), 'generation': 8},
      _selection(handle: _neutral),
      _selection(handle: '0' * 64),
      {
        ..._selection(),
        'lifetime': {'kind': 'untimed'},
      },
      {
        ..._selection(),
        'candidateBytes': <int>[1],
      },
      _selection(requestState: 'ready'),
    ]) {
      expect(
        () => UnifiedScanSelection.fromReply(invalid, neutral),
        throwsA(isA<NativeFailure>()),
      );
    }
  });

  test('selection rejects retired presentation metadata', () {
    final neutral = UnifiedScanSession.fromReply(_start(), _id);
    final reply = _selection();
    (reply['session'] as Map<String, dynamic>)['lifetime'] = {
      'kind': 'untimed',
    };
    expect(
      () => UnifiedScanSelection.fromReply(reply, neutral),
      throwsA(isA<NativeFailure>()),
    );
  });

  test('request selection rejects staged-final adoption', () {
    final neutral = UnifiedScanSession.fromReply(_start(), _id);
    final invalid = _selection();
    (invalid['session'] as Map<String, dynamic>)['replacementCandidate'] = true;
    expect(
      () => UnifiedScanSelection.fromReply(invalid, neutral),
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
      final selection = await service.adopt(session);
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
