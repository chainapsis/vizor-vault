import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/home_art.dart';
import 'package:vault/data/home_art_store.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/signer_network.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.chainapsis.seal/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  Matcher failure(String code) =>
      throwsA(isA<NativeFailure>().having((e) => e.code, 'code', code));
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test(
    'native generation store supplies the default and confirms all six IDs',
    () async {
      for (final network in PresentationNetwork.values) {
        final store = PlatformHomeArtStore(expectedNetwork: network);
        var selected = HomeArt.letter;
        messenger.setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'vaultHomeImageRead') {
            expect(call.arguments, {'version': 1});
          } else {
            expect(call.method, 'vaultHomeImageWrite');
            final args = call.arguments as Map;
            expect(args.keys.toSet(), {'version', 'homeImage'});
            selected = HomeArt.values.singleWhere(
              (a) => a.name == args['homeImage'],
            );
          }
          return {
            'version': 1,
            'network': network.wireValue,
            'homeImage': selected.name,
          };
        });
        expect(await store.read(), HomeArt.letter);
        for (final art in HomeArt.values) {
          await store.write(art);
          expect(await store.read(), art);
        }
      }
    },
  );

  test(
    'malformed or unknown replies never become an acknowledged default',
    () async {
      final store = PlatformHomeArtStore(
        expectedNetwork: PresentationNetwork.mainnet,
      );
      for (final reply in [
        null,
        {'version': 1, 'network': 0},
        {'version': true, 'network': 0, 'homeImage': 'letter'},
        {'version': 1, 'network': '0', 'homeImage': 'letter'},
        {'version': 1, 'network': 2, 'homeImage': 'letter'},
        {'version': 1, 'network': 0, 'homeImage': null},
        {'version': 1, 'network': 0, 'homeImage': '../letter'},
        {'version': 1, 'network': 0, 'homeImage': 'future'},
        {'version': 1, 'network': 0, 'homeImage': 'letter', 'extra': 1},
      ]) {
        messenger.setMockMethodCallHandler(channel, (_) async => reply);
        await expectLater(store.read(), failure('invalid_home_image_response'));
      }
      messenger.setMockMethodCallHandler(
        channel,
        (_) async => {'version': 1, 'network': 1, 'homeImage': 'letter'},
      );
      await expectLater(store.read(), failure('vault_network_mismatch'));
    },
  );

  test('write requires a matching acknowledgement and preserves native storage failures', () async {
    final store = PlatformHomeArtStore(
      expectedNetwork: PresentationNetwork.mainnet,
    );
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {'version': 1, 'network': 0, 'homeImage': 'letter'},
    );
    await expectLater(
      store.write(HomeArt.ronin),
      failure('invalid_home_image_response'),
    );
    for (final code in [
      'vault_storage',
      'vault_busy',
      'vault_inactive',
      'vault_unavailable',
    ]) {
      messenger.setMockMethodCallHandler(
        channel,
        (_) async =>
            throw PlatformException(code: code, message: 'Private detail'),
      );
      await expectLater(store.write(HomeArt.ronin), failure(code));
    }
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(
        code: 'private_detail',
        message: 'Private detail',
      ),
    );
    await expectLater(
      store.write(HomeArt.ronin),
      failure('home_image_unavailable'),
    );
  });

  test('native reply cannot cross a selected-network epoch change', () async {
    final pending = Completer<Object?>();
    final original = signerNetworkState;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'networkState') {
        return {
          'version': 1,
          'network': original.network,
          'epoch': original.epoch + 1,
        };
      }
      return pending.future;
    });
    final read = PlatformHomeArtStore().read();
    await Future<void>.delayed(Duration.zero);
    await verifyNativeSignerNetwork();
    pending.complete({
      'version': 1,
      'network': original.network - 1,
      'homeImage': 'letter',
    });
    await expectLater(read, failure('vault_network_mismatch'));
  });
}
