import 'package:vizor_vault/features/wallet/screens/wallet_name_screen.dart';

import 'support/vault_semantic_finders.dart';

import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/copy/screen_copy.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';

import 'support/account_name_fakes.dart' show EditorStore;
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/visual_capture_helpers.dart';

const _capture = bool.fromEnvironment('AVATAR_RECOVERY_CAPTURE');
const _source = String.fromEnvironment('VAULT_CAPTURE_SOURCE_REVISION');
const _directory = String.fromEnvironment('VAULT_CAPTURE_DIRECTORY');
const _views = <CaptureViewport>[
  (
    name: '390-light',
    size: Size(390, 844),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: '390-dark',
    size: Size(390, 844),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: '320-large',
    size: Size(320, 568),
    textScale: 2,
    brightness: Brightness.light,
  ),
];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  WalletSelectionController.observe('0100000000000000');
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  setUpAll(() async {
    if (!_capture) return;
    final head = Process.runSync('git', ['rev-parse', 'HEAD']);
    expect(head.stdout.toString().trim(), _source);
    expect(Process.runSync('git', ['diff', '--quiet', 'HEAD']).exitCode, 0);
    expect(_directory.startsWith('/'), isTrue);
    expect(Directory(_directory).existsSync(), isFalse);
    await loadCaptureFonts();
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  for (final view in _views) {
    for (final error in <String?>[
      null,
      'vault_storage',
      'transport_failure',
      'vault_busy',
    ]) {
      testWidgets('avatar recovery ${error ?? 'none'} ${view.name}', (t) async {
        configureCaptureViewport(t, view, safeArea: true, devicePixelRatio: 3);
        var readError = error;
        var failWrites = error == 'vault_storage';
        String? saved;
        var writes = 0;
        final calls = <String>[];
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          if (call.method == 'vaultAvatarRead') {
            if (readError != null) throw PlatformException(code: readError);
            // Both native codecs publish null for absent/unlisted catalog IDs.
            return {
              'version': 2,
              'network': 0,
              'avatar': saved,
              'session': '0100000000000000',
            };
          }
          if (call.method == 'vaultAvatarWrite') {
            writes++;
            if (failWrites) throw PlatformException(code: 'vault_storage');
            saved = (call.arguments as Map)['avatar'] as String;
            return {
              'version': 2,
              'network': 0,
              'avatar': saved,
              'session': '0100000000000000',
            };
          }
          if (call.method == 'appVersion') {
            return {
              'version': 1,
              'name': 'Public fixture',
              'build': 'avatar',
              'supportedNetworkUpgrade': 'public upgrade',
            };
          }
          if (call.method == 'qrAutoCloseRead') {
            return {
              'version': 1,
              'enabled': false,
              'revision': 1,
              'retryRequired': false,
            };
          }
          throw MissingPluginException(call.method);
        });
        final names = EditorStore()
          ..stored = AccountDisplayName.fromLocalInput('Public account');
        final signer = VaultController(CustodyObservationNative());
        final app = AppController(
          signer,
          vaultService: MemoryVaultService(
            state: VaultState.locked,
            profile: RecoveryProfile.androidStrongBox.wireId,
          ),
          networkService: RemovalNetworkService(),
          passphraseService: PassphraseFake(),
          accountDisplayNameStore: names,
          accountAvatarStore: PlatformAccountAvatarClient(
            expectedNetwork: PresentationNetwork.mainnet,
          ),
        );
        addTearDown(app.dispose);
        addTearDown(signer.dispose);
        // MethodChannel mocks finish in the widget test's fake-async zone.
        // Pump their pending replies instead of awaiting them in runAsync.
        var ready = false;
        final opening = app.refreshInventory().then((_) => ready = true);
        for (var frame = 0; frame < 100 && !ready; frame++) {
          await t.pump(const Duration(milliseconds: 16));
        }
        expect(ready, isTrue);
        await opening;
        app.selectSection(AppSection.settings);
        final boundary = GlobalKey();
        await t.pumpWidget(
          RepaintBoundary(
            key: boundary,
            child: MaterialApp(
              debugShowCheckedModeBanner: false,
              theme: buildAppTheme(view.brightness),
              home: ListenableBuilder(
                listenable: app,
                builder: (_, _) => ProductShell(controller: app),
              ),
            ),
          ),
        );
        await t.pumpAndSettle();
        expect(app.accountAvatars.available, error == null);
        expect(app.custodyFault, isNull);
        await t.ensureVisible(vaultControl(VaultSemanticIds.settingsName));
        await t.pumpAndSettle();
        await t.tap(vaultControl(VaultSemanticIds.settingsName));
        await t.pump();
        await t.pumpAndSettle();
        expect(find.byType(WalletNamePage), findsOneWidget);
        expect(writes, 0);

        Future<void> snapshot(String state) async {
          if (!_capture) return;
          await captureDesignSurface(
            t,
            boundaryKey: boundary,
            scenario: 'avatar-${error ?? 'none'}-$state',
            viewport: view,
            primaryControls: [
              app.accountAvatars.available ||
                      app.accountAvatars.replacementRequired
                  ? 'Save'
                  : 'Try again',
            ],
            devicePixelRatio: 3,
            evidence: {
              'source': _source,
              'nativeRuntime': false,
              'channelReadError': error,
              'writes': writes,
            },
          );
        }

        await snapshot('opened');
        if (error == 'vault_busy') {
          expect(find.text(ScreenCopy.profileImageReadFailed), findsOneWidget);
          expect(find.text('Save'), findsNothing);
          expect(find.text('Try again'), findsOneWidget);
          expect(
            find.descendant(
              of: vaultControl(VaultSemanticIds.settingsNameSave),
              matching: find.text('Try again'),
            ),
            findsOneWidget,
          );
          final firstPicture = vaultControl(
            VaultSemanticIds.settingsProfileImageOption('01'),
          );
          expect(t.widget<Semantics>(firstPicture).properties.enabled, isFalse);
          expect(
            vaultControl(VaultSemanticIds.actionBack).hitTestable(),
            findsOneWidget,
          );
          await snapshot('actions');
          readError = null;
          await t.ensureVisible(find.text('Try again'));
          await t.pumpAndSettle();
          await t.tap(find.text('Try again'));
          await t.pump();
          await t.pumpAndSettle();
          expect(app.accountAvatars.available, isTrue);
          expect(find.text('Try again'), findsNothing);
          expect(find.text('Save'), findsOneWidget);
        } else if (error != null) {
          expect(
            find.text(ScreenCopy.replaceUnavailableProfileMetadata),
            findsOneWidget,
          );
          expect(app.accountAvatars.available, isFalse);
          expect(app.accountAvatars.replacementRequired, isTrue);
        }
        expect(
          writes,
          0,
          reason: 'An unchanged profile never writes an avatar',
        );
        for (final semantics in t.widgetList<Semantics>(
          find.byType(Semantics),
        )) {
          if (semantics.properties.label?.startsWith('Picture ') == true) {
            // A readable store without a saved choice shows the first image
            // everywhere, so the sheet marks it; an unreadable store marks none.
            expect(
              semantics.properties.selected,
              app.accountAvatars.available &&
                  semantics.properties.label == 'Picture 1',
            );
          }
        }
        await t.ensureVisible(
          vaultControl(VaultSemanticIds.settingsProfileImageOption('15')),
        );
        await t.tap(
          vaultControl(VaultSemanticIds.settingsProfileImageOption('15')),
        );
        await t.pump();
        await t.ensureVisible(vaultControl(VaultSemanticIds.settingsNameSave));
        await t.pumpAndSettle();
        await t.tap(vaultControl(VaultSemanticIds.settingsNameSave));
        await t.pump();
        await t.pumpAndSettle();
        if (failWrites) {
          expect(find.text(ScreenCopy.profileImageSaveFailed), findsOneWidget);
          expect(app.accountAvatar, isNull);
          expect(app.accountAvatars.available, isFalse);
          expect(saved, isNull);
          await t.ensureVisible(vaultControl(VaultSemanticIds.actionBack));
          expect(
            vaultControl(VaultSemanticIds.actionBack).hitTestable(),
            findsOneWidget,
          );
          await snapshot('save-error');
          failWrites = false;
          await t.ensureVisible(
            vaultControl(VaultSemanticIds.settingsNameSave),
          );
          await t.tap(vaultControl(VaultSemanticIds.settingsNameSave));
          await t.pump();
          await t.pumpAndSettle();
        }
        expect(find.byType(WalletNamePage), findsNothing);
        expect(saved, '15');
        expect(writes, error == 'vault_storage' ? 2 : 1);
        expect(app.accountAvatar, AccountAvatar.profile15);
        expect(app.accountAvatars.available, isTrue);
        expect(app.accountNames.value.customLabel, 'Public account');
        expect(names.saves, 0);
        expect(app.hasLockedVault, isTrue);
        expect(app.custodyFault, isNull);
        expect(
          calls.where((name) => name == 'vaultInspect' || name == 'vaultSign'),
          isEmpty,
        );
        await snapshot('saved');
        expect(t.takeException(), isNull);
      });
    }
  }
}
