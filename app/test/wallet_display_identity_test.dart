import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/wallet_display_identity.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test('display projection has one bounded canonical shape without a selection kind', () async {
    Object? reply = {
      'version': 2,
      'shortId': '3BBB E910',
      'avatar': 15,
      'name': 'Calm Owl',
    };
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'selectedWalletDisplayIdentity');
      expect(call.arguments, {
        'version': 2,
        'session': '0100000000000000',
        'viewingGeneration': '9',
      });
      return reply;
    });
    final identity = await WalletDisplayIdentity.read(
      '0100000000000000',
      viewingGeneration: '9',
    );
    expect(identity.shortId, '3BBB E910');
    expect(identity.avatar, 15);
    expect(identity.name, 'Calm Owl');
    for (final invalid in [
      for (final name in [
        '',
        ' padded ',
        'x' * 129,
        'a' * 21,
        'a\n',
        'a\u202eb',
      ])
        {'version': 2, 'shortId': '3BBB E910', 'avatar': 15, 'name': name},
      {'version': 2, 'shortId': '3BBB E910', 'avatar': 15},
      null,
      <String, Object?>{},
      {'version': 1, 'shortId': '3BBB E910', 'avatar': 15, 'name': 'Calm Owl'},
      {'version': 2, 'shortId': '3bbb E910', 'avatar': 15, 'name': 'Calm Owl'},
      {
        'version': 2,
        'shortId': '3BBB E910\n',
        'avatar': 15,
        'name': 'Calm Owl',
      },
      {'version': 2, 'shortId': '3BBB E910', 'avatar': 0, 'name': 'Calm Owl'},
      {'version': 2, 'shortId': '3BBB E910', 'avatar': 16, 'name': 'Calm Owl'},
      {
        'version': 2,
        'shortId': '3BBB E910',
        'avatar': '15',
        'name': 'Calm Owl',
      },
      {
        'version': 2,
        'shortId': '3BBB E910',
        'avatar': 15,
        'hidden': true,
        'name': 'Calm Owl',
      },
    ]) {
      reply = invalid;
      await expectLater(
        WalletDisplayIdentity.read('0100000000000000', viewingGeneration: '9'),
        throwsA(isA<NativeFailure>()),
      );
    }
  });
}
