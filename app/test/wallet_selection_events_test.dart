import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/privacy_events.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test(
    'selection retirement accepts only the exact nonsecret process epoch',
    () {
      expect(
        WalletSelectionRetirement.parse({'version': 1, 'epoch': 1})?.epoch,
        1,
      );
      for (final value in <Object?>[
        null,
        {},
        {'version': 1, 'epoch': 0},
        {'version': 1, 'epoch': -1},
        {'version': 1, 'epoch': 1.0},
        {'version': true, 'epoch': 1},
        {'version': 2, 'epoch': 1},
        {'version': 1, 'epoch': 1, 'wallet': 'other'},
      ]) {
        expect(WalletSelectionRetirement.parse(value), isNull);
      }
    },
  );

  test(
    'native channel publishes valid retirement without exposing a wallet',
    () async {
      final events = <WalletSelectionRetirement>[];
      final subscription = PlatformPrivacyEvents
          .instance
          .walletSelectionsRetired
          .listen(events.add);
      const codec = StandardMethodCodec();
      Future<void> send(Object arguments) async {
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              'com.chainapsis.seal/native',
              codec.encodeMethodCall(
                MethodCall('walletSelectionRetired', arguments),
              ),
              (_) {},
            );
      }

      await send({'version': 1, 'epoch': 2});
      await send({'version': 1, 'epoch': 3, 'wallet': 'unexpected'});
      expect(events.map((event) => event.epoch), [2]);
      await subscription.cancel();
    },
  );
}
