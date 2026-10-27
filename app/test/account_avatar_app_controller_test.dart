import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/account_avatar_picker.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_controller.dart';

import 'account_name_editor_test.dart' show EditorStore;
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
    app = AppController(
      signer,
      vaultService: MemoryVaultService(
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
    'hidden context uses default and never reads base avatar store',
    () async {
      passphrase.selected = WalletContextKind.passphrase;
      await app.refreshInventory();
      await Future<void>.delayed(Duration.zero);
      expect(avatars.loads, 0);
      expect(app.accountAvatar, isNull);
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
    'Home and Settings render selected image and hidden disables its entry',
    (t) async {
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
      final row = t.widget<HazeSettingsRow>(
        find.byKey(const ValueKey('account-avatar-setting')),
      );
      expect(row.onTap, isNotNull);
      passphrase.selected = WalletContextKind.passphrase;
      await t.runAsync(() => app.refreshInventory());
      await t.pumpAndSettle();
      expect(
        t
            .widgetList<AccountAvatarImage>(find.byType(AccountAvatarImage))
            .every((w) => w.avatar == null),
        isTrue,
      );
      expect(
        t
            .widget<HazeSettingsRow>(
              find.byKey(const ValueKey('account-avatar-setting')),
            )
            .onTap,
        isNull,
      );
      expect(find.text('Profile 06'), findsNothing);
      final reads = avatars.loads;
      passphrase.selected = WalletContextKind.unavailable;
      await t.runAsync(() => app.refreshInventory());
      await t.pumpAndSettle();
      final unavailable = t.widget<HazeSettingsRow>(
        find.byKey(const ValueKey('account-avatar-setting')),
      );
      expect(unavailable.value, 'Unavailable');
      expect(unavailable.onTap, isNull);
      expect(avatars.loads, reads);
    },
  );
}
