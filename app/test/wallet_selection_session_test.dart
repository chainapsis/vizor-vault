import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test('session encoding is canonical and bounded', () {
    for (final value in [
      null,
      1,
      'a' * 15,
      'a' * 17,
      'A' * 16,
      '${'a' * 16}\n',
      'g' * 16,
    ]) {
      expect(
        () => WalletSelectionController.parse(value),
        throwsA(isA<NativeFailure>()),
      );
    }
  });
  test(
    'a name editor never substitutes a successor session from another field',
    () async {
      WalletSelectionController.observe('0100000000000000');
      final names = PlatformAccountDisplayNameClient(
        expectedNetwork: PresentationNetwork.mainnet,
      );
      final oldEditor = names.bindSelection();
      WalletSelectionController.observe('0200000000000000');
      messenger.setMockMethodCallHandler(channel, (call) async {
        expect(call.method, 'vaultPresentationWrite');
        expect((call.arguments as Map)['version'], 2);
        expect((call.arguments as Map)['session'], '0100000000000000');
        throw PlatformException(code: 'vault_inactive');
      });
      await expectLater(
        oldEditor.save(AccountDisplayName.fromLocalInput('Old')),
        throwsA(
          isA<NativeFailure>().having((e) => e.code, 'code', 'vault_inactive'),
        ),
      );
    },
  );
  test('a new avatar edit adopts the acknowledged successor; its predecessor stays frozen', () async {
    WalletSelectionController.observe('0300000000000000');
    final avatars = PlatformAccountAvatarClient(
      expectedNetwork: PresentationNetwork.mainnet,
    );
    final oldEditor = avatars.bindSelection();
    WalletSelectionController.observe('0400000000000000');
    final nextEditor = avatars.bindSelection();
    final sessions = <Object?>[];
    messenger.setMockMethodCallHandler(channel, (call) async {
      final args = call.arguments as Map;
      sessions.add(args['session']);
      return {
        'version': 2,
        'network': 0,
        'avatar': args['avatar'],
        'session': args['session'],
      };
    });
    await oldEditor.save(AccountAvatar.profile03);
    await nextEditor.save(AccountAvatar.profile04);
    expect(sessions, ['0300000000000000', '0400000000000000']);
  });

  test('a bound name read rejects a different or absent session', () async {
    const original = '0500000000000000';
    WalletSelectionController.observe(original);
    final names = PlatformAccountDisplayNameClient(
      expectedNetwork: PresentationNetwork.mainnet,
    ).bindSelection();
    String? nativeSession = original;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'vaultPresentationRead');
      expect(call.arguments, {'version': 2});
      return {
        'version': 2,
        'network': 0,
        'accountName': 'Wallet',
        'session': nativeSession,
      };
    });

    expect((await names.load())!.customLabel, 'Wallet');
    for (final session in ['0600000000000000', null]) {
      nativeSession = session;
      await expectLater(
        names.load(),
        throwsA(
          isA<NativeFailure>().having((e) => e.code, 'code', 'vault_inactive'),
        ),
      );
      expect(WalletSelectionController.latest, original);
    }
  });
}
