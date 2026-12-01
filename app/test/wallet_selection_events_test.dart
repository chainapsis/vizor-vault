import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/privacy_event_client.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final client = PlatformPrivacyEventClient.instance;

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
      final subscription = client.walletSelectionsRetired.listen(events.add);
      addTearDown(subscription.cancel);
      const codec = StandardMethodCodec();
      Future<void> send(Object arguments, void Function(Object?) reply) async {
        await TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              'com.keplr.vizor.vault/native',
              codec.encodeMethodCall(
                MethodCall('walletSelectionRetired', arguments),
              ),
              (value) =>
                  reply(value == null ? null : codec.decodeEnvelope(value)),
            );
      }

      final replies = <Object?>[];
      unawaited(send({'version': 1, 'epoch': 2}, replies.add));
      await Future<void>.delayed(Duration.zero);
      expect(replies, isEmpty);
      events.single.acknowledgeFrame(rendered: true);
      await Future<void>.delayed(Duration.zero);
      expect(replies, [
        {'version': 1, 'epoch': 2, 'rendered': true},
      ]);
      await send({'version': 1, 'epoch': 3, 'wallet': 'unexpected'}, (_) {});
      expect(events.map((event) => event.epoch), [2]);
      unawaited(
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .handlePlatformMessage(
              'com.keplr.vizor.vault/native',
              codec.encodeMethodCall(
                const MethodCall('walletAdditionRetired', {
                  'version': 1,
                  'epoch': 4,
                }),
              ),
              (value) => replies.add(
                value == null ? null : codec.decodeEnvelope(value),
              ),
            ),
      );
      await Future<void>.delayed(Duration.zero);
      expect(events.last.forAddition, isTrue);
      expect(events.last.epoch, 4);
      events.last.acknowledgeFrame(rendered: true);
      await Future<void>.delayed(Duration.zero);
      expect(replies.last, {'version': 1, 'epoch': 4, 'rendered': true});
    },
  );

  for (final method in ['walletSelectionRetired', 'walletAdditionRetired']) {
    test(
      '$method rejects an unrendered retirement without a listener',
      () async {
        const codec = StandardMethodCodec();
        final replies = <Object?>[];
        unawaited(
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .handlePlatformMessage(
                'com.keplr.vizor.vault/native',
                codec.encodeMethodCall(
                  MethodCall(method, {'version': 1, 'epoch': 5}),
                ),
                (value) => replies.add(
                  value == null ? null : codec.decodeEnvelope(value),
                ),
              ),
        );
        await Future<void>.delayed(Duration.zero);
        expect(replies, [
          {'version': 1, 'epoch': 5, 'rendered': false},
        ]);
      },
    );
  }
}
