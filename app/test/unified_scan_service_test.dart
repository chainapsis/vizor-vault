import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/qr_lifetime.dart';
import 'package:vault/data/unified_scan_service.dart';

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
    } else
      'lifetime': _lifetime(timed: timed, remaining: remaining),
  },
  if (kind == 'request') 'requestState': requestState,
  if (kind == 'request')
    'progress': {'uniqueFragments': 1, 'expectedFragments': 9},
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

  test(
    'presentation receipt binds the exact selected identity and absence',
    () async {
      const channel = MethodChannel('com.chainapsis.seal/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      Object? response;
      MethodCall? observed;
      messenger.setMockMethodCallHandler(channel, (call) async {
        observed = call;
        return response;
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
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
      final service = PlatformUnifiedScanService();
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
  });

  test('guidance codes accept only their exact network shape', () {
    for (final (code, network) in [
      ('unsupported_qr', null),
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

  test(
    'platform failures preserve only admitted codes and normalize unknowns',
    () async {
      const channel = MethodChannel('com.chainapsis.seal/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      var platformCode = 'network_mismatch';
      messenger.setMockMethodCallHandler(
        channel,
        (_) => throw PlatformException(
          code: platformCode,
          message: 'must not cross the boundary',
          details: {'qr': 'must not cross the boundary'},
        ),
      );
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      final service = PlatformUnifiedScanService();

      await expectLater(
        service.start(_id),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'code',
            'network_mismatch',
          ),
        ),
      );

      platformCode = 'vendor-secret-code';
      await expectLater(
        service.start(_id),
        throwsA(
          isA<NativeFailure>().having(
            (failure) => failure.code,
            'code',
            'unified_scan_unavailable',
          ),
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
      const channel = MethodChannel('com.chainapsis.seal/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return switch (call.method) {
          'startUnifiedScan' => _start(),
          'acknowledgeUnifiedScanHidden' => _selection(),
          'acknowledgeUnifiedScanSelection' => {
            'version': 1,
            'id': _id,
            'handle': _neutral,
            'generation': 7,
            'status': 'adopted',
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
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

      final service = PlatformUnifiedScanService();
      final session = await service.start(_id);
      final selection = await service.acknowledgeHidden(
        session,
        session.lifetime,
      );
      await service.acknowledgeSelection(session, selection);
      await service.cancel(session);
      await service.acknowledgeCancelledHidden(session);

      expect(calls.map((call) => call.method), [
        'startUnifiedScan',
        'acknowledgeUnifiedScanHidden',
        'acknowledgeUnifiedScanSelection',
        'cancelUnifiedScan',
        'acknowledgeUnifiedScanCancelledHidden',
      ]);
      expect(calls.first.arguments, {'version': 1, 'id': _id});
      final identity = {
        'version': 1,
        'id': _id,
        'handle': _neutral,
        'generation': 7,
      };
      expect(calls[1].arguments, identity);
      expect(calls[2].arguments, {
        ...identity,
        'selection': 'request',
        'selectedHandle': _selected,
      });
      expect(calls[3].arguments, identity);
      expect(calls[4].arguments, identity);
    },
  );
}
