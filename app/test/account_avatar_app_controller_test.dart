import 'support/account_display_native_fake.dart';
import 'support/vault_semantic_finders.dart';

import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'dart:async';

import 'package:flutter/services.dart';

import 'support/wallet_display_lookup_fake.dart';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/wallet/screens/account_avatar_picker.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_name_screen.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/account_name_fakes.dart' show EditorStore;
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late MemoryAvatarStore avatars;
  late PassphraseFake passphrase;
  late VaultController signer;
  late AppController app;
  setUp(() {
    avatars = MemoryAvatarStore()..stored = AccountAvatar.profile06;
    passphrase = PassphraseFake();
    signer = VaultController(CustodyObservationNative());
    installAccountDisplayNativeFake(
      name: () => passphrase.selected == WalletContextKind.passphrase
          ? 'Valiant Pioneer'
          : 'Moonlit Envoy',
    );
    app = AppController(
      signer,
      vaultService: MemoryVaultService(
        // Both fake operations publish the app's single native session stream.
        sessions: passphrase.sessions,
        state: VaultState.locked,
        profile: RecoveryProfile.androidStrongBox.wireId,
      ),
      networkService: RemovalNetworkService(),
      passphraseService: passphrase,
      accountDisplayNameStore: EditorStore(),
      accountAvatarStore: avatars,
    );
  });
  tearDown(() {
    app.dispose();
    signer.dispose();
  });
  test(
    'verified base reads the avatar independently of name and custody',
    () async {
      await app.refreshInventory();
      await Future<void>.delayed(Duration.zero);
      expect(app.accountAvatar, AccountAvatar.profile06);
      expect(app.accountNames.value, AccountDisplayName.defaultAccount0);
      expect(app.custodyFault, isNull);
      expect(app.busy, isFalse);
    },
  );
  test(
    'hidden context uses native avatar and never reads base avatar store',
    () async {
      passphrase.selected = WalletContextKind.passphrase;
      await app.refreshInventory();
      await Future<void>.delayed(Duration.zero);
      expect(avatars.loads, 0);
      expect(app.accountAvatar, AccountAvatar.profile02);
      expect(app.canEditAccountAvatar, isFalse);
    },
  );
  test(
    'background invalidates a late base read before hidden refresh',
    () async {
      final pending = Completer<AccountAvatar?>();
      avatars.onLoad = () => pending.future;
      await app.refreshInventory();
      app.onLifecycle(AppLifecycleState.paused);
      pending.complete(AccountAvatar.profile06);
      await Future<void>.delayed(Duration.zero);
      expect(app.accountAvatar, isNull);
      expect(app.accountAvatars.available, isFalse);
    },
  );
  test(
    'display metadata failure never blocks wallet inventory or signing entry',
    () async {
      avatars.onLoad = () async =>
          throw StateError('Synthetic metadata read failure');
      await app.refreshInventory();
      await Future<void>.delayed(Duration.zero);
      expect(app.hasLockedVault, isTrue);
      expect(app.hasViewingContext, isTrue);
      expect(app.custodyFault, isNull);
      expect(app.stage, AppStage.shell);
      expect(app.accountAvatar, isNull);
      expect(app.canEditAccountAvatar, isTrue);
    },
  );
  testWidgets(
    'Home and Settings render each own image with the same profile entry',
    (t) async {
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        channel,
        (call) async => switch (call.method) {
          'walletSelectionSession' => {
            'version': 1,
            'session': '0100000000000000',
          },
          'selectedWalletSummary' => {'version': 2, 'number': 1, 'count': 1},
          'selectedWalletDisplayIdentity' => DisplayProjectionFixture(
            name: passphrase.selected == WalletContextKind.passphrase
                ? 'Calm Owl'
                : 'Bright Fox',
            shortId: passphrase.selected == WalletContextKind.passphrase
                ? '6A6D D350'
                : 'A3B6 9B12',
            avatar: passphrase.selected == WalletContextKind.passphrase ? 2 : 6,
          ).wire,
          _ => throw MissingPluginException(),
        },
      );
      addTearDown(
        () => t.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          null,
        ),
      );
      await t.runAsync(() => app.refreshInventory());
      await t.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ListenableBuilder(
            listenable: app,
            builder: (c, _) => ProductShell(controller: app),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(
        t
            .widgetList<AccountAvatarImage>(find.byType(AccountAvatarImage))
            .every((w) => w.avatar == AccountAvatar.profile06),
        isTrue,
      );
      app.selectSection(AppSection.settings);
      await t.pumpAndSettle();
      final profile = vaultControl(VaultSemanticIds.settingsName);
      expect(t.widget<Semantics>(profile).properties.enabled, isTrue);
      passphrase.selected = WalletContextKind.passphrase;
      await t.runAsync(() => app.refreshInventory());
      await t.pumpAndSettle();
      expect(
        t
            .widgetList<AccountAvatarImage>(find.byType(AccountAvatarImage))
            .every((w) => w.avatar == AccountAvatar.profile02),
        isTrue,
      );
      expect(t.widget<Semantics>(profile).properties.enabled, isTrue);
      expect(app.homeWalletName, 'Calm Owl');
      expect(app.accountDisplayName.customLabel, 'Calm Owl');
      expect(app.signingAccountLabel, 'Calm Owl');
      expect(find.text('Calm Owl'), findsWidgets);
      expect(find.text('Vault 1'), findsNothing);
      expect(find.text('6A6D D350'), findsWidgets);
      expect(
        find.descendant(of: profile, matching: find.byType(AccountAvatarImage)),
        findsOneWidget,
      );
      expect(find.text('Profile 06'), findsNothing);
      final reads = avatars.loads;
      await t.ensureVisible(profile);
      await t.tap(profile);
      await t.pumpAndSettle();
      expect(find.text('Not available in this vault'), findsOneWidget);
      expect(find.byType(WalletNamePage), findsNothing);
      expect(avatars.loads, reads);
      await t.tap(find.text('Done'));
      await t.pumpAndSettle();
      passphrase.selected = WalletContextKind.unavailable;
      await t.runAsync(() => app.refreshInventory());
      await t.pumpAndSettle();
      expect(t.widget<Semantics>(profile).properties.enabled, isFalse);
      expect(app.accountAvatar, isNull);
      expect(avatars.loads, reads);
    },
  );
}
