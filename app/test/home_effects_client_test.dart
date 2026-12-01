import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/home/native/home_presentation_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(
    () => messenger.setMockMethodCallHandler(
      PlatformHomePresentationClient.channel,
      null,
    ),
  );

  test(
    'seen banner retries failed persistence without showing it again',
    () async {
      var writes = 0;
      messenger.setMockMethodCallHandler(
        PlatformHomePresentationClient.channel,
        (call) async {
          expect(call.arguments, {'version': 1});
          if (call.method == 'bannerConsume') {
            if (++writes == 1) {
              throw PlatformException(code: 'disk_unavailable');
            }
            return {'version': 1, 'consumed': true};
          }
          return {'version': 1, 'consumed': false};
        },
      );
      final effects = PlatformHomePresentationClient();
      expect(await effects.connectBannerConsumed(), isFalse);
      await expectLater(
        effects.consumeConnectBanner(),
        throwsA(isA<PlatformException>()),
      );
      expect(await effects.connectBannerConsumed(), isTrue);
      expect(writes, 2);
      expect(await effects.connectBannerConsumed(), isTrue);
      expect(writes, 2);
    },
  );

  test(
    'effects replies reject floating versions and malformed samples',
    () async {
      messenger.setMockMethodCallHandler(
        PlatformHomePresentationClient.channel,
        (_) async => {'version': 1.0, 'gyroscope': true},
      );
      await expectLater(
        PlatformHomePresentationClient().prepare(),
        throwsFormatException,
      );
      expect(
        () => HomeRotation.parse({
          'version': 1,
          'x': 0,
          'y': double.nan,
          'z': 0,
          'timestamp': 1,
        }),
        throwsFormatException,
      );
      expect(
        () => HomeRotation.parse({
          'version': 1,
          'x': 0,
          'y': 0,
          'z': 0,
          'timestamp': 1,
          'wallet': 'forbidden',
        }),
        throwsFormatException,
      );
      final rotation = HomeRotation.parse({
        'version': 1,
        'x': .2,
        'y': -.3,
        'z': 0,
        'timestamp': 42.0,
      });
      expect(rotation.x, .2);
      expect(rotation.timestamp, 42);
    },
  );
  test('a late unread marker cannot undo actual visible consumption', () async {
    final read = Completer<Map<String, Object>>();
    messenger.setMockMethodCallHandler(PlatformHomePresentationClient.channel, (
      call,
    ) async {
      if (call.method == 'bannerRead') return read.future;
      return {'version': 1, 'consumed': true};
    });
    final effects = PlatformHomePresentationClient();
    final pending = effects.connectBannerConsumed();
    await effects.consumeConnectBanner();
    read.complete({'version': 1, 'consumed': false});
    expect(await pending, isTrue);
  });
}
