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
  test('native reply admits only twenty exact kind/day/count rows for the requested session', () async {
    Object? reply;
    messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
      call,
    ) async {
      expect(call.method, 'securityLogRead');
      expect(call.arguments, {'version': 1, 'session': session});
      return reply;
    });
    const client = PlatformSecurityLogClient();
    final event = {'kind': 3, 'day': 20000, 'count': 1};
    reply = {
      'version': 1,
      'session': session,
      'events': List.generate(20, (_) => event),
    };
    final events = await client.read(session);
    expect(events, hasLength(20));
    expect(events.first.kind, SecurityEventKind.signed);
    expect(events.first.date, DateTime.utc(2024, 10, 4));
    reply = {
      'version': 1,
      'session': session,
      'events': [
        {'kind': 8, 'day': 2932896, 'count': 255},
      ],
    };
    final saturated = (await client.read(session)).single;
    expect(saturated.kind, SecurityEventKind.failedUnlock);
    expect(saturated.count, 255);
    for (final invalid in [
      {'version': true, 'session': session, 'events': []},
      {'version': 2, 'session': session, 'events': []},
      {'version': 1, 'session': '0200000000000000', 'events': []},
      {
        'version': 1,
        'session': session,
        'events': List.generate(21, (_) => event),
      },
      for (final bad in [
        {'kind': true, 'day': 1, 'count': 1},
        {'kind': 0, 'day': 1, 'count': 1},
        {'kind': 9, 'day': 1, 'count': 1},
        {'kind': 3, 'day': -1, 'count': 1},
        {'kind': 3, 'day': 2932897, 'count': 1},
        {'kind': 3, 'day': 1, 'count': 0},
        {'kind': 3, 'day': 1, 'count': 256},
        {'kind': 3, 'timestamp': 100, 'count': 1},
        {'kind': 3, 'day': 1, 'count': 1, 'address': 'not-admitted'},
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
  test('labels and warning colours follow the eight kinds', () {
    expect(SecurityEventKind.values.map((k) => k.tag), [
      1,
      2,
      3,
      4,
      5,
      6,
      7,
      8,
    ]);
    expect(SecurityEventKind.network.label, 'Network detected');
    expect(SecurityEventKind.settings.label, 'Security settings changed');
    expect(SecurityEventKind.phraseViewed.label, 'Recovery phrase viewed');
    expect(
      SecurityEventKind.failedUnlock.label,
      'Wrong PIN or password entered',
    );
    expect(SecurityEventKind.values.where((k) => k.warning), [
      SecurityEventKind.network,
      SecurityEventKind.ignored,
      SecurityEventKind.failedUnlock,
    ]);
  });
  test('Flutter can record only network or ignored signals without a day or private fields', () async {
    final calls = <MethodCall>[];
    messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
      call,
    ) async {
      calls.add(call);
      return null;
    });
    const client = PlatformSecurityLogClient();
    for (final kind in SecurityEventKind.values) {
      if (kind.signal) {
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
    expect(calls, hasLength(2));
  });
  test(
    'Home observations record one network event each time a network appears',
    () async {
      final client = RecordingSecurityLog();
      final signals = SecurityLogSignals(client);
      const wifi = ConnectionObservation.networkPath(
        NetworkConnectionStatus.detected,
        {ConnectionInterface.wifi},
      );
      signals.observe(wifi, session: session);
      signals.observe(wifi, session: session);
      signals.observe(
        const ConnectionObservation.networkPath(
          NetworkConnectionStatus.unknown,
        ),
        session: session,
      );
      signals.observe(
        const ConnectionObservation.networkPath(
          NetworkConnectionStatus.detected,
          {ConnectionInterface.cellular},
        ),
        session: session,
      );
      await Future<void>.delayed(Duration.zero);
      expect(client.signals, [
        (session, SecurityEventKind.network),
        (session, SecurityEventKind.network),
      ]);
      signals.observe(
        const ConnectionObservation.networkPath(
          NetworkConnectionStatus.detected,
          {ConnectionInterface.wifi, ConnectionInterface.cellular},
        ),
        session: session,
      );
      signals.ignored(session);
      signals.ignored(null);
      await Future<void>.delayed(Duration.zero);
      expect(client.signals, [
        (session, SecurityEventKind.network),
        (session, SecurityEventKind.network),
        (session, SecurityEventKind.ignored),
      ]);
    },
  );
  test('the passphrase-account vault records its own network events through the same request', () async {
    final client = RecordingSecurityLog();
    final signals = SecurityLogSignals(client);
    const wifi = ConnectionObservation.networkPath(
      NetworkConnectionStatus.detected,
      {ConnectionInterface.wifi},
    );
    signals.observe(wifi, session: session);
    // Opening the passphrase-account vault starts its own log, so a network already present is recorded there too.
    signals.observe(wifi, session: session, hidden: true);
    signals.observe(wifi, session: session, hidden: true);
    // Back in the standard vault with the same network: nothing new appeared there.
    signals.observe(wifi, session: session);
    signals.observe(
      const ConnectionObservation.networkPath(
        NetworkConnectionStatus.detected,
        {ConnectionInterface.cellular},
      ),
      session: session,
    );
    signals.ignored(session);
    await Future<void>.delayed(Duration.zero);
    expect(client.signals, [
      (session, SecurityEventKind.network),
      (session, SecurityEventKind.network),
      (session, SecurityEventKind.ignored),
    ]);
  });
  test('a network that appears while the passphrase-account vault is open is recorded in the standard log on return', () async {
    final client = RecordingSecurityLog();
    final signals = SecurityLogSignals(client);
    const offline = ConnectionObservation.networkPath(
      NetworkConnectionStatus.notDetected,
    );
    const wifi = ConnectionObservation.networkPath(
      NetworkConnectionStatus.detected,
      {ConnectionInterface.wifi},
    );
    signals.observe(offline, session: session);
    signals.observe(wifi, session: session, hidden: true);
    signals.observe(wifi, session: session);
    await Future<void>.delayed(Duration.zero);
    // Once in the passphrase-account vault's log and once in the standard log.
    expect(client.signals, [
      (session, SecurityEventKind.network),
      (session, SecurityEventKind.network),
    ]);
  });
  test('a network that goes away and comes back while the passphrase-account vault is open is recorded in the standard log once', () async {
    final client = RecordingSecurityLog();
    final signals = SecurityLogSignals(client);
    const offline = ConnectionObservation.networkPath(
      NetworkConnectionStatus.notDetected,
    );
    const wifi = ConnectionObservation.networkPath(
      NetworkConnectionStatus.detected,
      {ConnectionInterface.wifi},
    );
    const cellular = ConnectionObservation.networkPath(
      NetworkConnectionStatus.detected,
      {ConnectionInterface.cellular},
    );
    signals.observe(wifi, session: session);
    signals.observe(wifi, session: session, hidden: true);
    signals.observe(offline, session: session, hidden: true);
    signals.observe(cellular, session: session, hidden: true);
    // Back outside Home first: the standard vault records it at its next Home observation.
    signals.observe(cellular, session: session, eligible: false);
    signals.observe(cellular, session: session);
    signals.observe(cellular, session: session);
    await Future<void>.delayed(Duration.zero);
    // Standard, then twice in the passphrase-account vault, then once more in the standard log.
    expect(
      client.signals,
      List.filled(4, (session, SecurityEventKind.network)),
    );
  });
  test('a network that goes away while the passphrase-account vault is open is not recorded on return', () async {
    final client = RecordingSecurityLog();
    final signals = SecurityLogSignals(client);
    const offline = ConnectionObservation.networkPath(
      NetworkConnectionStatus.notDetected,
    );
    const wifi = ConnectionObservation.networkPath(
      NetworkConnectionStatus.detected,
      {ConnectionInterface.wifi},
    );
    signals.observe(wifi, session: session);
    signals.observe(wifi, session: session, hidden: true);
    signals.observe(offline, session: session, hidden: true);
    signals.observe(offline, session: session);
    await Future<void>.delayed(Duration.zero);
    expect(
      client.signals,
      List.filled(2, (session, SecurityEventKind.network)),
    );
  });
  test(
    'a new selection after the passphrase-account vault starts from nothing',
    () async {
      final client = RecordingSecurityLog();
      final signals = SecurityLogSignals(client);
      const offline = ConnectionObservation.networkPath(
        NetworkConnectionStatus.notDetected,
      );
      const wifi = ConnectionObservation.networkPath(
        NetworkConnectionStatus.detected,
        {ConnectionInterface.wifi},
      );
      signals.observe(wifi, session: session);
      signals.observe(wifi, session: session, hidden: true);
      // Lock, then a new standard selection with the network still on.
      signals.observe(wifi, session: '0200000000000000');
      // A network that appeared in the passphrase-account vault is dropped with its session.
      signals.observe(offline, session: '0300000000000000');
      signals.observe(wifi, session: '0300000000000000', hidden: true);
      signals.observe(wifi, session: '0400000000000000');
      await Future<void>.delayed(Duration.zero);
      expect(client.signals, [
        (session, SecurityEventKind.network),
        (session, SecurityEventKind.network),
        ('0200000000000000', SecurityEventKind.network),
        ('0300000000000000', SecurityEventKind.network),
        ('0400000000000000', SecurityEventKind.network),
      ]);
    },
  );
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
      (session, SecurityEventKind.network),
      ('0200000000000000', SecurityEventKind.network),
    ]);
  });
  test('Android observations record one network event; failures never propagate to the action', () async {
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
      SecurityEventKind.network,
      SecurityEventKind.ignored,
    ]);
  });
}
