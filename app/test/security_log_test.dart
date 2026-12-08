import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/settings/native/security_log_client.dart';
import 'package:vizor_vault/features/settings/native/security_log_signals.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';

class RecordingSecurityLog implements SecurityLogClient {
  final signals = <(String, SecurityEventKind)>[];
  List<SecurityLogEvent> events = [];
  Completer<List<SecurityLogEvent>>? pendingRead;
  bool fail = false;
  String? expectedSession;
  @override
  Future<List<SecurityLogEvent>> read(String session) async {
    if (expectedSession != null && expectedSession != session) {
      throw const NativeFailure('vault_inactive');
    }
    return pendingRead?.future ?? events;
  }

  @override
  Future<void> recordSignal(String session, SecurityEventKind kind) async {
    signals.add((session, kind));
    if (fail) throw const NativeFailure('vault_unavailable');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const session = '0100000000000000';
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(
    () => messenger.setMockMethodCallHandler(
      PlatformCapabilityClient.channel,
      null,
    ),
  );
  test('native reply admits only twenty exact kind/timestamp entries for the requested session', () async {
    Object? reply;
    messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
      call,
    ) async {
      expect(call.method, 'securityLogRead');
      expect(call.arguments, {'version': 1, 'session': session});
      return reply;
    });
    const client = PlatformSecurityLogClient();
    final event = {'kind': 3, 'timestamp': 100};
    reply = {
      'version': 1,
      'session': session,
      'events': List.generate(20, (_) => event),
    };
    expect(await client.read(session), hasLength(20));
    reply = {
      'version': 1,
      'session': session,
      'events': [
        {'kind': 3, 'timestamp': 100},
        {'kind': 10, 'timestamp': 100},
      ],
    };
    expect((await client.read(session)).map((event) => event.kind), [
      SecurityEventKind.signed,
      SecurityEventKind.sharedKeys,
    ]);
    for (final invalid in [
      {'version': true, 'session': session, 'events': []},
      {'version': 1, 'session': '0200000000000000', 'events': []},
      {
        'version': 1,
        'session': session,
        'events': List.generate(21, (_) => event),
      },
      for (final bad in [
        {'kind': true, 'timestamp': 100},
        {'kind': 11, 'timestamp': 100},
        {'kind': 3, 'timestamp': -1},
        {'kind': 3, 'timestamp': 8640000000000001},
        {'kind': 3, 'timestamp': 100, 'address': 'not-admitted'},
      ])
        {
          'version': 1,
          'session': session,
          'events': [bad],
        },
    ]) {
      reply = invalid;
      await expectLater(client.read(session), throwsA(isA<NativeFailure>()));
    }
  });
  test('Flutter can record only radio or ignored signals without a timestamp or private fields', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    const client = PlatformSecurityLogClient();
    for (final kind in SecurityEventKind.values) {
      if (kind.warning) {
        await client.recordSignal(session, kind);
        expect(calls.last.method, 'securityLogRecordSignal');
        expect(calls.last.arguments, {
          'version': 1,
          'session': session,
          'kind': kind.tag,
        });
      } else {
        await expectLater(
          client.recordSignal(session, kind),
          throwsA(isA<NativeFailure>()),
        );
      }
    }
    expect(calls, hasLength(5));
  });
  test('Home signal observations deduplicate, never infer iOS radios, and suppress hidden replay', () async {
    final client = RecordingSecurityLog();
    final signals = SecurityLogSignals(client);
    const wifi = ConnectionObservation.networkPath(
      NetworkConnectionStatus.detected,
      {ConnectionInterface.wifi},
    );
    signals.observe(wifi, session: session);
    signals.observe(wifi, session: session);
    signals.observe(
      const ConnectionObservation.networkPath(NetworkConnectionStatus.unknown),
      session: session,
    );
    signals.observe(
      const ConnectionObservation.networkPath(
        NetworkConnectionStatus.detected,
        {ConnectionInterface.cellular},
      ),
      session: session,
      hidden: true,
    );
    signals.observe(
      const ConnectionObservation.networkPath(
        NetworkConnectionStatus.detected,
        {ConnectionInterface.cellular},
      ),
      session: session,
    );
    await Future<void>.delayed(Duration.zero);
    expect(client.signals, [(session, SecurityEventKind.wifi)]);
    signals.observe(
      const ConnectionObservation.networkPath(
        NetworkConnectionStatus.notDetected,
      ),
      session: session,
    );
    signals.observe(wifi, session: session);
    signals.ignored(session);
    signals.ignored(null);
    await Future<void>.delayed(Duration.zero);
    expect(client.signals, [
      (session, SecurityEventKind.wifi),
      (session, SecurityEventKind.wifi),
      (session, SecurityEventKind.ignored),
    ]);
  });
  test('Settings observations wait for Home and an identical observation belongs to the new selection', () async {
    final client = RecordingSecurityLog();
    final signals = SecurityLogSignals(client);
    const wifi = ConnectionObservation.networkPath(
      NetworkConnectionStatus.detected,
      {ConnectionInterface.wifi},
    );
    signals.observe(wifi, session: session, eligible: false);
    signals.observe(wifi, session: session);
    signals.observe(wifi, session: '0200000000000000');
    await Future<void>.delayed(Duration.zero);
    expect(client.signals, [
      (session, SecurityEventKind.wifi),
      ('0200000000000000', SecurityEventKind.wifi),
    ]);
  });
  test('Android observations record only observed radios; failures never propagate to the action', () async {
    final client = RecordingSecurityLog()..fail = true;
    final signals = SecurityLogSignals(client);
    const observed = ConnectionObservation(
      support: ConnectionSupport.observed,
      airplaneMode: ConnectionSetting.off,
      wifi: ConnectionSetting.on,
      bluetooth: ConnectionSetting.on,
      locationServices: ConnectionSetting.on,
      usbDebugging: UsbDebuggingSetting.on,
    );
    expect(() => signals.observe(observed, session: session), returnsNormally);
    signals.ignored(session);
    await Future<void>.delayed(Duration.zero);
    expect(client.signals.map((e) => e.$2), [
      SecurityEventKind.wifi,
      SecurityEventKind.bluetooth,
      SecurityEventKind.ignored,
    ]);
  });
}
