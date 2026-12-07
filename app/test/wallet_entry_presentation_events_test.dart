import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';

const _codec = StandardMethodCodec();
Map<String, Object?> _packet(
  int epoch, {
  int revision = 1,
  String surface = 'home',
}) => {'version': 2, 'epoch': epoch, 'revision': revision, 'surface': surface};

Future<Object?> _invoke(String method, Object? arguments) {
  final reply = Completer<Object?>();
  unawaited(
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'com.keplr.vizor.vault/native',
          _codec.encodeMethodCall(MethodCall(method, arguments)),
          (value) => reply.complete(
            value == null ? null : _codec.decodeEnvelope(value),
          ),
        ),
  );
  return reply.future;
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final client = PlatformPrivacyEventClient.instance;

  test('public frames require the closed current version and positive int64 identity', () {
    for (final surface in WalletEntrySurface.values) {
      for (final identity in [1, 0x7fffffffffffffff]) {
        final frame = WalletEntryPresentation.parse(
          _packet(identity, revision: identity, surface: surface.name),
        );
        expect(frame?.epoch, identity);
        expect(frame?.revision, identity);
        expect(frame?.surface, surface);
      }
    }
    for (final value in <Object?>[
      null,
      [],
      {},
      {'version': 1, 'epoch': 1},
      {..._packet(1), 'extra': true},
      {..._packet(1), 'surface': 'unknown'},
      {..._packet(1), 'surface': null},
      for (final key in ['version', 'epoch', 'revision'])
        for (final invalid in [
          null,
          true,
          0,
          -1,
          1.0,
          '1',
          double.infinity,
          BigInt.from(0x7fffffffffffffff) + BigInt.one,
        ])
          {..._packet(1), key: invalid},
      {..._packet(1), 'version': 1},
    ]) {
      expect(WalletEntryPresentation.parse(value), isNull);
    }
  });

  for (final surface in WalletEntrySurface.values) {
    test(
      'native ${surface.name} reply waits for its exact rendered event',
      () async {
        final events = <WalletEntryPresentation>[];
        final sub = client.walletEntryPresentations.listen(events.add);
        addTearDown(sub.cancel);
        var replied = false;
        final reply = _invoke(
          'walletEntryPresentation',
          _packet(3, revision: 2, surface: surface.name),
        )..then((_) => replied = true);
        await _flush();
        expect(replied, isFalse);
        final event = events.single;
        event.acknowledgeFrame(surface: surface);
        event.acknowledgeFrame(surface: null);
        expect(await reply, {
          ..._packet(3, revision: 2, surface: surface.name),
          'rendered': true,
        });
      },
    );
  }

  test('wrong surface cannot acknowledge Home or waiting', () async {
    final event = WalletEntryPresentation(
      2,
      revision: 1,
      surface: WalletEntrySurface.waiting,
    );
    event.acknowledgeFrame(surface: WalletEntrySurface.home);
    event.acknowledgeFrame(surface: WalletEntrySurface.waiting);
    expect(await event.rendered, isNull);
  });

  test(
    'Welcome has no cross-surface substitution in either direction',
    () async {
      var actual = WalletEntrySurface.home;
      final subscription = client.walletEntryPresentations.listen((event) {
        event.acknowledgeFrame(surface: actual);
      });
      addTearDown(subscription.cancel);
      for (final other in WalletEntrySurface.values) {
        if (other == WalletEntrySurface.welcome) continue;
        for (final pair in [
          (WalletEntrySurface.welcome, other),
          (other, WalletEntrySurface.welcome),
        ]) {
          actual = pair.$2;
          final packet = _packet(19, surface: pair.$1.name);
          expect(await _invoke('walletEntryPresentation', packet), {
            ...packet,
            'rendered': false,
          });
        }
      }
    },
  );

  test(
    'Home may render only the closed actual entryFailure downgrade',
    () async {
      final subscription = client.walletEntryPresentations.listen((event) {
        event.acknowledgeFrame(surface: WalletEntrySurface.entryFailure);
      });
      addTearDown(subscription.cancel);
      expect(await _invoke('walletEntryPresentation', _packet(20)), {
        ..._packet(20, surface: 'entryFailure'),
        'rendered': true,
      });
      final failure = WalletEntryPresentation(
        21,
        revision: 1,
        surface: WalletEntrySurface.entryFailure,
      );
      failure.acknowledgeFrame(surface: WalletEntrySurface.home);
      expect(await failure.rendered, isNull);
      final home = WalletEntryPresentation(
        22,
        revision: 1,
        surface: WalletEntrySurface.home,
      );
      home.acknowledgeFrame(surface: WalletEntrySurface.waiting);
      expect(await home.rendered, isNull);
    },
  );

  test(
    'missing listener NACKs promptly with its own identity and surface',
    () async {
      expect(
        await _invoke(
          'walletEntryPresentation',
          _packet(4, surface: 'waiting'),
        ),
        {..._packet(4, surface: 'waiting'), 'rendered': false},
      );
    },
  );

  test('malformed and v1 events neither dispatch nor hold a reply', () async {
    final events = <WalletEntryPresentation>[];
    final sub = client.walletEntryPresentations.listen(events.add);
    addTearDown(sub.cancel);
    for (final value in <Object?>[
      null,
      {'version': 1, 'epoch': 1},
      {..._packet(1), 'epoch': true},
      {..._packet(1), 'revision': 1.0},
      {..._packet(1), 'surface': 'unknown'},
      {..._packet(1), 'extra': true},
    ]) {
      expect(await _invoke('walletEntryPresentation', value), isNull);
    }
    expect(events, isEmpty);
  });

  test('waiting and final revisions have independent replies', () async {
    final events = <WalletEntryPresentation>[];
    final sub = client.walletEntryPresentations.listen(events.add);
    addTearDown(sub.cancel);
    var firstReplied = false;
    final first = _invoke(
      'walletEntryPresentation',
      _packet(5, surface: 'waiting'),
    )..then((_) => firstReplied = true);
    final second = _invoke('walletEntryPresentation', _packet(5, revision: 2));
    await _flush();
    events.last.acknowledgeFrame(surface: WalletEntrySurface.home);
    expect(await second, {..._packet(5, revision: 2), 'rendered': true});
    expect(firstReplied, isFalse);
    events.first.acknowledgeFrame(surface: null);
    expect(await first, {..._packet(5, surface: 'waiting'), 'rendered': false});
  });

  test(
    'a pending public frame does not block other shared event families',
    () async {
      late WalletEntryPresentation entry;
      late WalletSelectionRetirement retirement;
      final paths = <Object?>[],
          shared = <Object?>[],
          unified = <Object?>[],
          selected = <Object?>[];
      final revoked = <String>[];
      final subscriptions = <StreamSubscription<dynamic>>[
        client.walletEntryPresentations.listen((event) => entry = event),
        client.walletSelectionsRetired.listen((event) => retirement = event),
        client.connectionPathChanges.listen(paths.add),
        client.sharedSpendEvents.listen(shared.add),
        client.unifiedScanEvents.listen(unified.add),
        client.selectedScanStateChanges.listen(selected.add),
        client.forOperation(PrivateOperation.account).listen(revoked.add),
      ];
      addTearDown(() async {
        client.endCameraPermissionRequest();
        for (final subscription in subscriptions) {
          await subscription.cancel();
        }
      });
      var replied = false;
      final reply = _invoke(
        'walletEntryPresentation',
        _packet(7, surface: 'waiting'),
      )..then((_) => replied = true);
      await _flush();
      for (final method in [
        'connectionPathChanged',
        'sharedSpendEvent',
        'unifiedScanEvent',
        'selectedScanStateChanged',
      ]) {
        expect(await _invoke(method, {'version': 1, 'epoch': 8}), isNull);
      }
      final publicId = '00' * 32;
      await _invoke('privacyRevoked', {
        'version': 1,
        'kind': 'account',
        'id': publicId,
      });
      client.beginCameraPermissionRequest();
      expect(await _invoke('cameraPermissionTicketArmed', {'version': 1}), {
        'version': 1,
        'accepted': true,
      });
      final retired = _invoke('walletAdditionRetired', {
        'version': 1,
        'epoch': 9,
      });
      await _flush();
      expect(retirement.forAddition, isTrue);
      retirement.acknowledgeFrame(rendered: true);
      expect(await retired, {'version': 1, 'epoch': 9, 'rendered': true});
      for (final list in [paths, shared, unified, selected]) {
        expect(list, [
          {'version': 1, 'epoch': 8},
        ]);
      }
      expect(revoked, [publicId]);
      expect(replied, isFalse);
      entry.acknowledgeFrame(surface: null);
      expect(await reply, {
        ..._packet(7, surface: 'waiting'),
        'rendered': false,
      });
    },
  );

  test('public attach uses the exact current readiness reply', () async {
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'attachPublicPresentationClient');
      expect(call.arguments, {'version': 2});
      return {'version': 2, 'attached': true};
    });
    await client.attachPublicPresentationClient();
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {'version': 2, 'attached': true, 'extra': true},
    );
    await expectLater(client.attachPublicPresentationClient(), throwsException);
  });
}
