import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/core/wallet/wallet_display_lookup_client.dart';

import 'support/wallet_display_lookup_fake.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));
  test(
    'platform lookup preserves the exact native method and generation shape',
    () async {
      const client = PlatformWalletDisplayLookupClient();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'walletSelectionSession') {
          expect(call.arguments, {'version': 1});
          return {'version': 1, 'session': '0100000000000000'};
        }
        expect(call.method, 'selectedWalletDisplayIdentity');
        expect(call.arguments, {
          'version': 2,
          'session': '0100000000000000',
          'viewingGeneration': '9',
        });
        return const DisplayProjectionFixture.namedBase().wire;
      });
      final session = await client.captureSelection();
      expect(client.latestSelection, session);
      final display = await client.readIdentity(
        session,
        viewingGeneration: '9',
      );
      expect(display.name, 'Moonlit Envoy');
      expect(display.shortId, '3BBB E910');
      expect(display.avatar, 2);
    },
  );
}
