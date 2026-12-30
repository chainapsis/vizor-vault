import 'dart:async';

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/app_privacy_host.dart';
import 'package:vizor_vault/app/privacy_cover_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/keyboard_toolbar.dart';
import 'package:vizor_vault/core/native/credential_operation_client.dart';
import 'package:vizor_vault/core/native/credential_operation_contract.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/secret_payload.dart';
import 'package:vizor_vault/features/settings/state/vault_keyboard_preference.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_account_contract.dart';
import 'package:vizor_vault/features/wallet/screens/passphrase_account_screen.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_name_screen.dart';
import 'package:vizor_vault/features/wallet/state/passphrase_account_route_controller.dart';
import 'package:vizor_vault/features/wallet/widgets/vault_keyboard_presence.dart';

// Simulator-only entry point for KoreanKeyboardTests. No wallet or submission.
class _Input implements PassphraseAccountInputClient {
  @override
  Future<PassphraseAccountInput> begin(String id) async =>
      PassphraseAccountInput(
        CredentialToken.parse(Uint8List.fromList(List.filled(32, 1)))!,
        PassphraseAccountFeedback.none,
      );
  @override
  Future<PassphraseAccountInput?> submit(
    String id,
    CredentialToken token,
    PassphraseAccountPayload payload,
  ) => throw UnsupportedError('No submission');
  @override
  Future<bool> awaitOpened(String id) => Completer<bool>().future;
  @override
  Future<void> cancelInput(String id) async {}
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final pref = VaultKeyboardPreference();
  final client = PlatformCredentialOperationClient();
  final privacy = PrivacyCoverController(client, clearInput: () {});
  runApp(
    MaterialApp(
      theme: buildAppTheme(Brightness.light),
      builder: (_, child) => AppPrivacyHost(
        privacy: privacy,
        lockFailure: false,
        child: VaultKeyboardHost(
          preference: pref,
          child: VaultKeyboardToolbar(child: child!),
        ),
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextButton(
                  onPressed: () {
                    final app = AppController(
                      VaultController(PlatformCapabilityClient()),
                    );
                    Navigator.of(context).push(
                      MaterialPageRoute<void>(
                        builder: (_) => WalletNamePage(controller: app),
                      ),
                    );
                  },
                  child: const Text('Name fixture'),
                ),
                for (final builtIn in [true, false])
                  TextButton(
                    onPressed: () async {
                      await pref.set(builtIn);
                      if (!context.mounted || pref.enabled != builtIn) return;
                      final route = PassphraseAccountRouteController();
                      unawaited(route.run('synthetic', _Input()));
                      route.admit();
                      Navigator.of(context).push(
                        MaterialPageRoute<void>(
                          builder: (_) =>
                              PassphraseAccountScreen(controller: route),
                        ),
                      );
                    },
                    child: Text(
                      builtIn ? 'Passphrase fixture' : 'System fixture',
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
  await client.attach();
}
