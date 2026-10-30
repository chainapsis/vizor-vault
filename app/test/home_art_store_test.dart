import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/home_art.dart';
import 'package:vault/data/home_art_store.dart';
import 'package:vault/ui/home_art_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'read and write use the exact app-level contract for all six IDs',
    () async {
      final store = PlatformHomeArtStore();
      var saved = HomeArt.letter;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'vaultHomeImageRead') {
          expect(call.arguments, {'version': 1});
        } else {
          expect(call.method, 'vaultHomeImageWrite');
          final arguments = call.arguments as Map;
          expect(arguments.keys.toSet(), {'version', 'homeImage'});
          expect(arguments['version'], 1);
          saved = HomeArt.values.singleWhere(
            (v) => v.name == arguments['homeImage'],
          );
        }
        return {'version': 1, 'homeImage': saved.name};
      });
      expect(await store.read(), HomeArt.letter);
      for (final art in HomeArt.values) {
        await store.write(art);
        expect(await store.read(), art);
      }
    },
  );

  test('unknown values and wallet-bound or malformed replies fail without a default fallback', () async {
    for (final reply in [
      null,
      {'version': 1},
      {'version': true, 'homeImage': 'letter'},
      {'version': 1.0, 'homeImage': 'letter'},
      {'version': 2, 'homeImage': 'letter'},
      {'version': 1, 'homeImage': null},
      {'version': 1, 'homeImage': 'future'},
      {'version': 1, 'homeImage': '../letter'},
      {'version': 1, 'homeImage': 'letter', 'network': 0},
    ]) {
      messenger.setMockMethodCallHandler(channel, (_) async => reply);
      await expectLater(PlatformHomeArtStore().read(), throwsFormatException);
    }
  });

  test(
    'mismatched or failed native writes cannot acknowledge a selection',
    () async {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'version': 1, 'homeImage': 'letter'},
      );
      await expectLater(
        PlatformHomeArtStore().write(HomeArt.ronin),
        throwsFormatException,
      );
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => throw PlatformException(code: 'home_image_unavailable'),
      );
      final controller = HomeArtController(PlatformHomeArtStore());
      addTearDown(controller.dispose);
      expect(await controller.select(HomeArt.ronin), isFalse);
      expect(controller.loaded, isFalse);
      expect(controller.value, HomeArt.letter);
    },
  );

  test(
    'the visible selection changes once after the confirmed native ACK',
    () async {
      final ack = Completer<Object?>();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'vaultHomeImageRead') {
          return {'version': 1, 'homeImage': 'letter'};
        }
        expect(call.method, 'vaultHomeImageWrite');
        return await ack.future;
      });
      final controller = HomeArtController(PlatformHomeArtStore());
      addTearDown(controller.dispose);
      await controller.load();
      final values = <HomeArt>[];
      var previous = controller.value;
      controller.addListener(() {
        if (controller.value != previous) values.add(controller.value);
        previous = controller.value;
      });
      final saving = controller.select(HomeArt.seer);
      expect(controller.value, HomeArt.letter);
      expect(values, isEmpty);
      ack.complete({'version': 1, 'homeImage': 'seer'});
      expect(await saving, isTrue);
      expect(values, [HomeArt.seer]);
    },
  );
}
