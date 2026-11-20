import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/native_service.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/wallet_selection_session.dart';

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
        () => WalletSelectionSession.parse(value),
        throwsA(isA<NativeFailure>()),
      );
    }
  });
  test(
    'a name editor never substitutes a successor session from another field',
    () async {
      WalletSelectionSession.observe('0100000000000000');
      final names = PlatformAccountDisplayNameStore(
        expectedNetwork: PresentationNetwork.mainnet,
      );
      final oldEditor = names.bindSelection();
      WalletSelectionSession.observe('0200000000000000');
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
    WalletSelectionSession.observe('0300000000000000');
    final avatars = PlatformAccountAvatarStore(
      expectedNetwork: PresentationNetwork.mainnet,
    );
    final oldEditor = avatars.bindSelection();
    WalletSelectionSession.observe('0400000000000000');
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
}
