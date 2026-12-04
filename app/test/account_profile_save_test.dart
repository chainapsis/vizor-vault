import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/setup/native/recovery_client.dart';
import 'package:vizor_vault/features/wallet/native/account_avatar_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/features/wallet/screens/wallet_name_screen.dart';

import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/vault_semantic_finders.dart';

// Mirrors the native metadata contract: one durable write advances selection,
// and a second write with the editor's old session must be rejected.
class _MetadataNative {
  _MetadataNative(this.generation);
  int generation;
  String name = 'Original vault';
  String avatar = '06';
  final writes = <MethodCall>[];

  String get session => List.generate(
    8,
    (i) => ((generation >> (8 * i)) & 255).toRadixString(16).padLeft(2, '0'),
  ).join();

  Future<Object?> handle(MethodCall call) async {
    if (call.method == 'vaultPresentationRead') return _reply();
    if (call.method == 'vaultAvatarRead') {
      return {'version': 2, 'network': 0, 'avatar': avatar, 'session': session};
    }
    if (call.method != 'vaultPresentationWrite' &&
        call.method != 'vaultAvatarWrite') {
      return null;
    }
    writes.add(call);
    final args = call.arguments! as Map<Object?, Object?>;
    if (args['session'] != session) {
      throw PlatformException(code: 'vault_cancelled');
    }
    if (call.method == 'vaultPresentationWrite') name = args['name']! as String;
    if (args.containsKey('avatar')) avatar = args['avatar']! as String;
    generation++;
    return call.method == 'vaultAvatarWrite'
        ? {'version': 2, 'network': 0, 'avatar': avatar, 'session': session}
        : _reply(includeAvatar: args.containsKey('avatar'));
  }

  Map<String, Object> _reply({bool includeAvatar = false}) => {
    'version': 2,
    'network': 0,
    'accountName': name,
    'session': session,
    if (includeAvatar) 'avatar': avatar,
  };
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var generation = 100;

  Future<void> pumpFrames(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pump();
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final mode in ['combined', 'stale', 'name only', 'picture only']) {
      testWidgets(
        'profile Save $mode preserves selection and destination on $platform',
        (tester) async {
          tester.view.physicalSize = const Size(375, 812);
          tester.view.devicePixelRatio = 1;
          addTearDown(tester.view.reset);
          final native = _MetadataNative(generation += 10);
          messenger.setMockMethodCallHandler(channel, native.handle);
          addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
          final signer = VaultController(CustodyObservationNative());
          final app = AppController(
            signer,
            vaultService: MemoryVaultService(
              state: VaultState.locked,
              profile: RecoveryProfile.androidStrongBox.wireId,
            ),
            networkService: RemovalNetworkService(),
            passphraseService: PassphraseFake(),
            accountDisplayNameStore: PlatformAccountDisplayNameClient(
              expectedNetwork: PresentationNetwork.mainnet,
            ),
            accountAvatarStore: PlatformAccountAvatarClient(
              expectedNetwork: PresentationNetwork.mainnet,
            ),
          );
          addTearDown(() async {
            await tester.pumpWidget(const SizedBox.shrink());
            app.dispose();
            signer.dispose();
          });
          await app.refreshInventory();
          await tester.pumpWidget(
            MaterialApp(
              theme: buildAppTheme(Brightness.light, platform: platform),
              home: ListenableBuilder(
                listenable: app,
                builder: (_, _) => ProductShell(controller: app),
              ),
            ),
          );
          await pumpFrames(tester);
          app.selectSection(AppSection.settings);
          await pumpFrames(tester);
          final profile = vaultControl(VaultSemanticIds.settingsName);
          await tester.ensureVisible(profile);
          await tester.tap(profile);
          await pumpFrames(tester);
          if (mode != 'name only') {
            final picture = vaultControl(
              VaultSemanticIds.settingsProfileImageOption('02'),
            );
            await tester.ensureVisible(picture);
            await tester.tap(picture);
            await pumpFrames(tester);
          }
          final input = vaultControlDescendant<TextField>(
            VaultSemanticIds.settingsNameInput,
          );
          if (mode != 'picture only') {
            await tester.enterText(input, 'Capture vault');
          }
          tester.view.viewInsets = const FakeViewPadding(bottom: 300);
          await pumpFrames(tester);
          final editedSession = native.session;
          if (mode == 'stale') {
            // Even a newer globally observed session cannot retarget this editor.
            native.generation++;
            WalletSelectionController.observe(native.session);
          }
          await tester.tap(vaultControl(VaultSemanticIds.settingsNameSave));
          await pumpFrames(tester);

          expect(native.writes, hasLength(1));
          final args = native.writes.single.arguments! as Map;
          expect(args['session'], editedSession);
          if (mode == 'stale') {
            expect(native.name, 'Original vault');
            expect(native.avatar, '06');
            expect(find.byType(WalletNamePage), findsOneWidget);
            expect(
              find.text('Name or picture could not be saved.'),
              findsOneWidget,
            );
            expect(tester.takeException(), isNull);
            return;
          }
          expect(
            native.name,
            mode == 'picture only' ? 'Original vault' : 'Capture vault',
          );
          expect(native.avatar, mode == 'name only' ? '06' : '02');
          expect(
            native.writes.single.method,
            mode == 'picture only'
                ? 'vaultAvatarWrite'
                : 'vaultPresentationWrite',
          );
          expect(args.containsKey('avatar'), mode != 'name only');
          expect(
            app.accountAvatar,
            mode == 'name only'
                ? AccountAvatar.profile06
                : AccountAvatar.profile02,
          );
          expect(find.byType(WalletNamePage), findsNothing);
          expect(app.section, AppSection.settings);
          expect(find.text('Settings'), findsOneWidget);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
}
