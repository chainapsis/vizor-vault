import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';

Future<Object?> _invoke(String method, Object? arguments) {
  const codec = StandardMethodCodec();
  final reply = Completer<Object?>();
  unawaited(
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .handlePlatformMessage(
          'com.keplr.vizor.vault/native',
          codec.encodeMethodCall(MethodCall(method, arguments)),
          (value) => reply.complete(
            value == null ? null : codec.decodeEnvelope(value),
          ),
        ),
  );
  return reply.future;
}

Future<void> _flush() => Future<void>.delayed(Duration.zero);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Keep the sole incoming handler installed, as in wallet_selection_events_test.
  final client = PlatformPrivacyEventClient.instance;

  test('entry presentation accepts only a closed positive int64 epoch', () {
    for (final epoch in [1, 0x7fffffffffffffff]) {
      expect(
        WalletEntryPresentation.parse({'version': 1, 'epoch': epoch})?.epoch,
        epoch,
      );
    }
    for (final value in <Object?>[
      null,
      [],
      {},
      {'version': 1},
      {'epoch': 1},
      {'version': null, 'epoch': 1},
      {'version': true, 'epoch': 1},
      {'version': 1.0, 'epoch': 1},
      {'version': '1', 'epoch': 1},
      {'version': 2, 'epoch': 1},
      {'version': 1, 'epoch': null},
      {'version': 1, 'epoch': true},
      {'version': 1, 'epoch': 1.0},
      {'version': 1, 'epoch': '1'},
      {'version': 1, 'epoch': 0},
      {'version': 1, 'epoch': -1},
      {'version': 1, 'epoch': double.infinity},
      {'version': 1, 'epoch': BigInt.from(0x7fffffffffffffff) + BigInt.one},
      {'version': 1, 'epoch': 1, 'surface': 'home'},
      {'version': 1, 'epoch': 1, 2: 3},
    ]) {
      expect(WalletEntryPresentation.parse(value), isNull);
    }
  });

  for (final surface in <WalletEntrySurface?>[
    WalletEntrySurface.home,
    WalletEntrySurface.entryFailure,
    null,
  ]) {
    test('entry frame completion $surface is idempotent', () async {
      final event = WalletEntryPresentation(2);
      event.acknowledgeFrame(surface: surface);
      event.acknowledgeFrame(
        surface: surface == WalletEntrySurface.home
            ? WalletEntrySurface.entryFailure
            : WalletEntrySurface.home,
      );
      expect(await event.rendered, surface);
    });
    test('native reply waits for the exact $surface rendered event', () async {
      final events = <WalletEntryPresentation>[];
      final subscription = client.walletEntryPresentations.listen(events.add);
      addTearDown(subscription.cancel);
      var replied = false;
      final reply = _invoke('walletEntryPresentation', {
        'version': 1,
        'epoch': 3,
      })..then((_) => replied = true);
      await _flush();
      expect(events.single.epoch, 3);
      expect(replied, isFalse);
      events.single.acknowledgeFrame(surface: surface);
      expect(await reply, {'version': 1, 'epoch': 3, 'surface': surface?.name});
    });
  }

  test(
    'no entry listener immediately NACKs without waiting for a frame',
    () async {
      expect(
        await _invoke('walletEntryPresentation', {'version': 1, 'epoch': 4}),
        {'version': 1, 'epoch': 4, 'surface': null},
      );
    },
  );

  test('malformed entry events do not emit or hold a native reply', () async {
    final events = <WalletEntryPresentation>[];
    final subscription = client.walletEntryPresentations.listen(events.add);
    addTearDown(subscription.cancel);
    for (final value in <Object?>[
      null,
      {'version': 1, 'epoch': true},
      {'version': 1, 'epoch': 1.0},
      {'version': true, 'epoch': 1},
      {'version': 1, 'epoch': 0},
      {'version': 1, 'epoch': 1, 'extra': true},
    ]) {
      expect(await _invoke('walletEntryPresentation', value), isNull);
    }
    expect(events, isEmpty);
  });

  test(
    'pending entry replies remain independent and keep their own epochs',
    () async {
      final events = <WalletEntryPresentation>[];
      final subscription = client.walletEntryPresentations.listen(events.add);
      addTearDown(subscription.cancel);
      var firstReplied = false;
      final first = _invoke('walletEntryPresentation', {
        'version': 1,
        'epoch': 5,
      })..then((_) => firstReplied = true);
      final second = _invoke('walletEntryPresentation', {
        'version': 1,
        'epoch': 6,
      });
      await _flush();
      expect(events.map((event) => event.epoch), [5, 6]);
      events.last.acknowledgeFrame(surface: WalletEntrySurface.entryFailure);
      expect(await second, {
        'version': 1,
        'epoch': 6,
        'surface': 'entryFailure',
      });
      expect(firstReplied, isFalse);
      events.first.acknowledgeFrame(surface: WalletEntrySurface.home);
      expect(await first, {'version': 1, 'epoch': 5, 'surface': 'home'});
    },
  );

  test(
    'pending entry reply does not block any other incoming event family',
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
      var entryReplied = false;
      final reply = _invoke('walletEntryPresentation', {
        'version': 1,
        'epoch': 7,
      })..then((_) => entryReplied = true);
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
      expect(
        await _invoke('privacyRevoked', {
          'version': 1,
          'kind': 'account',
          'id': publicId,
        }),
        isNull,
      );
      client.beginCameraPermissionRequest();
      expect(await _invoke('cameraPermissionTicketArmed', {'version': 1}), {
        'version': 1,
        'accepted': true,
      });
      final retiredReply = _invoke('walletAdditionRetired', {
        'version': 1,
        'epoch': 9,
      });
      await _flush();
      expect(retirement.forAddition, isTrue);
      retirement.acknowledgeFrame(rendered: true);
      expect(await retiredReply, {'version': 1, 'epoch': 9, 'rendered': true});
      for (final events in [paths, shared, unified, selected]) {
        expect(events, [
          {'version': 1, 'epoch': 8},
        ]);
      }
      expect(revoked, [publicId]);
      expect(entryReplied, isFalse);
      entry.acknowledgeFrame(surface: null);
      expect(await reply, {'version': 1, 'epoch': 7, 'surface': null});
    },
  );
}
