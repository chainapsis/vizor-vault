import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';

import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';

import 'support/account_avatar_fakes.dart';
import 'support/design_capture.dart';
import 'support/account_display_native_fake.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';

/// Stored base profile; the native fake below projects it like Rust does.
final class ProfileStore implements AccountProfileClient {
  AccountDisplayName? stored;
  String? avatarId;

  @override
  Future<AccountDisplayName?> load() async => stored;

  @override
  Future<void> save(AccountDisplayName name) async => stored = name;

  @override
  Future<void> clear() async => stored = null;

  @override
  Future<void> saveProfile(
    AccountDisplayName name, {
    required String avatarId,
  }) async {
    stored = name.isDefault ? null : name;
    this.avatarId = avatarId;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUpAll(() async {
    await loadCaptureFonts();
    await loadIosCaptureFonts(useSdkTestFont: true);
  });
  late ProfileStore names;
  late MemoryAvatarStore avatars;
  late PassphraseFake passphrase;
  late VaultController signer;
  late AppController app;
  Completer<void>? projectionGate;
  var projectionReads = 0;

  setUp(() {
    names = ProfileStore()..stored = AccountDisplayName.fromLocalInput('Alice');
    avatars = MemoryAvatarStore()..stored = AccountAvatar.profile06;
    passphrase = PassphraseFake();
    signer = VaultController(CustodyObservationNative());
    projectionGate = null;
    projectionReads = 0;
    // Mirrors Rust selected_display_identity: the stored base name, else the
    // persona name. The avatar is derived from the account, not the store.
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'selectedWalletDisplayIdentity') {
        projectionReads++;
        await projectionGate?.future;
      }
      return accountDisplayNativeReply(
            call,
            name: passphrase.selected == WalletContextKind.passphrase
                ? 'Valiant Pioneer'
                : names.stored?.customLabel ?? defaultAccountDisplayName,
          ) ??
          (throw MissingPluginException(call.method));
    });
    app = AppController(
      signer,
      vaultService: MemoryVaultService(
        sessions: passphrase.sessions,
        state: VaultState.locked,
        profile: RecoveryProfile.androidStrongBox.wireId,
      ),
      networkService: RemovalNetworkService(),
      passphraseService: passphrase,
      accountDisplayNameStore: names,
      accountAvatarStore: avatars,
    );
  });
  tearDown(() {
    app.dispose();
    signer.dispose();
    messenger.setMockMethodCallHandler(channel, null);
  });

  Future<void> settle() async {
    for (var i = 0; i < 8; i++) {
      await Future<void>.delayed(Duration.zero);
    }
  }

  Future<void> start() async {
    await app.refreshInventory();
    await settle();
    expect(app.homeWalletName, 'Alice');
    // The cached projection was read while the stored name was Alice.
    expect(app.walletDisplayIdentity?.name, 'Alice');
  }

  test(
    'clearing the base name refreshes the cached display identity',
    () async {
      await start();
      await app.accountNames.saveLocalInput('');
      await settle();
      expect(names.stored, isNull);
      expect(app.homeWalletName, defaultAccountDisplayName);
      expect(app.accountDisplayName.customLabel, defaultAccountDisplayName);
      expect(app.signingAccountLabel, defaultAccountDisplayName);
      expect(app.homeAccessUnavailable, isFalse);
    },
  );

  test('clearing never paints the old name or a blank Home while the read is pending', () async {
    await start();
    final reads = projectionReads;
    projectionGate = Completer<void>();
    final clearing = app.accountNames.saveLocalInput('');
    await settle();
    expect(projectionReads, greaterThan(reads));
    expect(app.homeAccessUnavailable, isFalse);
    expect(app.homeWalletName, isNot(isEmpty));
    projectionGate!.complete();
    await clearing;
    await settle();
    expect(app.homeWalletName, defaultAccountDisplayName);
    expect(app.homeAccessUnavailable, isFalse);
  });

  test('clearing the name with a new picture refreshes the identity', () async {
    await start();
    final edit = app.accountNames.beginEdit();
    await app.accountNames.saveLocalProfile(
      '',
      edit: edit,
      avatarId: AccountAvatar.profile02.id,
    );
    await settle();
    expect(app.homeWalletName, defaultAccountDisplayName);
    expect(app.signingAccountLabel, defaultAccountDisplayName);
  });

  test(
    'renaming keeps the new custom name on Home and in Signing with',
    () async {
      await start();
      await app.accountNames.saveLocalInput('Bob');
      await settle();
      expect(app.homeWalletName, 'Bob');
      expect(app.signingAccountLabel, 'Bob');
    },
  );

  test(
    'a picture-only write paints the new picture with the same name',
    () async {
      // Not stale: the native projection avatar is derived from the account,
      // and the stored picture paints through the avatar controller.
      await start();
      final reads = projectionReads;
      await app.accountAvatars.beginEdit()(AccountAvatar.profile02);
      await settle();
      expect(avatars.stored, AccountAvatar.profile02);
      expect(app.homeAvatar, AccountAvatar.profile02);
      expect(app.accountAvatar, AccountAvatar.profile02);
      expect(app.homeWalletName, 'Alice');
      expect(app.signingAccountLabel, 'Alice');
      expect(projectionReads, reads);
    },
  );

  test(
    'a failed identity read after a write never keeps the old name',
    () async {
      await start();
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'selectedWalletDisplayIdentity') {
          throw PlatformException(code: 'vault_inactive');
        }
        return accountDisplayNativeReply(call, name: 'unused') ??
            (throw MissingPluginException(call.method));
      });
      await app.accountNames.saveLocalInput('');
      await settle();
      expect(app.homeWalletName, isNot('Alice'));
      expect(app.signingAccountLabel, isNot('Alice'));
    },
  );

  test('hidden context is not refreshed by a base profile write', () async {
    passphrase.selected = WalletContextKind.passphrase;
    await app.refreshInventory();
    await settle();
    expect(app.homeWalletName, 'Valiant Pioneer');
  });

  testWidgets('Home shows the persona name after the custom name is cleared', (
    tester,
  ) async {
    const viewport = (
      name: '390-light',
      size: Size(390, 844),
      textScale: 1.0,
      brightness: Brightness.light,
    );
    configureCaptureViewport(tester, viewport, safeArea: true);
    final boundary = GlobalKey();
    await tester.runAsync(() async {
      await app.refreshInventory();
      await settle();
    });
    await tester.pumpWidget(
      RepaintBoundary(
        key: boundary,
        child: MaterialApp(
          debugShowCheckedModeBanner: false,
          theme: buildAppTheme(Brightness.light),
          home: ListenableBuilder(
            listenable: app,
            builder: (context, _) => ProductShell(controller: app),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Alice'), findsWidgets);
    await tester.runAsync(() async {
      await app.accountNames.saveLocalInput('');
      await settle();
    });
    await tester.pumpAndSettle();
    // Capture first so the same test records the pre-fix surface.
    await captureDesignSurface(
      tester,
      boundaryKey: boundary,
      scenario: 'home-after-clearing-name',
      viewport: viewport,
      primaryControls: const ['Scan'],
    );
    expect(find.text('Alice'), findsNothing);
    expect(find.text(defaultAccountDisplayName), findsWidgets);
  });
}
