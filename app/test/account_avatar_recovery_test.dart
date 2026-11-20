import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/presentation_preferences_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/account_avatar_picker.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/copy/screen_copy.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/task_components.dart';
import 'package:vault/ui/vault_controller.dart';

import 'account_name_editor_test.dart' show EditorStore;
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/uiux_round1_capture.dart';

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
          accountAvatarStore: PlatformAccountAvatarStore(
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
        await t.ensureVisible(
          find.byKey(const ValueKey('account-avatar-setting')),
        );
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('account-avatar-setting')));
        await t.pump();
        await t.pumpAndSettle();
        expect(find.byType(AccountAvatarPicker), findsOneWidget);
        expect(writes, 0);

        Future<void> snapshot(String state) async {
          if (!_capture) return;
          await captureDesignSurface(
            t,
            boundaryKey: boundary,
            scenario: 'avatar-${error ?? 'none'}-$state',
            viewport: view,
            primaryControls: const ['Save', 'Cancel'],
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
          expect(find.byKey(const ValueKey('avatar-save')), findsNothing);
          expect(find.text('Close'), findsWidgets);
          await t.ensureVisible(find.text('Close').last);
          await t.pumpAndSettle();
          expect(find.text('Close').last.hitTestable(), findsOneWidget);
          await snapshot('actions');
          readError = null;
          await t.ensureVisible(find.text('Try again'));
          await t.pumpAndSettle();
          await t.tap(find.text('Try again'));
          await t.pump();
          await t.pumpAndSettle();
          expect(app.accountAvatars.available, isTrue);
        } else if (error != null) {
          expect(
            find.text(ScreenCopy.replaceUnavailableProfileMetadata),
            findsOneWidget,
          );
          expect(app.accountAvatars.available, isFalse);
          expect(app.accountAvatars.replacementRequired, isTrue);
        }
        expect(
          t
              .widget<VaultButton>(find.byKey(const ValueKey('avatar-save')))
              .onPressed,
          isNull,
        );
        for (final semantics in t.widgetList<Semantics>(
          find.byType(Semantics),
        )) {
          if (semantics.properties.label?.startsWith('Profile ') == true) {
            // A readable store without a saved choice shows the first image
            // everywhere, so the sheet marks it; an unreadable store marks none.
            expect(
              semantics.properties.selected,
              app.accountAvatars.available &&
                  semantics.properties.label == AccountAvatar.profile01.label,
            );
          }
        }
        await t.ensureVisible(find.byKey(const ValueKey('avatar-choice-15')));
        await t.tap(find.byKey(const ValueKey('avatar-choice-15')));
        await t.pump();
        await t.ensureVisible(find.byKey(const ValueKey('avatar-save')));
        await t.pumpAndSettle();
        await t.tap(find.byKey(const ValueKey('avatar-save')));
        await t.pump();
        await t.pumpAndSettle();
        if (failWrites) {
          expect(find.text(ScreenCopy.profileImageSaveFailed), findsOneWidget);
          expect(app.accountAvatar, isNull);
          expect(app.accountAvatars.available, isFalse);
          expect(saved, isNull);
          await t.ensureVisible(find.byKey(const ValueKey('avatar-cancel')));
          expect(
            find.byKey(const ValueKey('avatar-cancel')).hitTestable(),
            findsOneWidget,
          );
          await snapshot('save-error');
          failWrites = false;
          await t.ensureVisible(find.byKey(const ValueKey('avatar-save')));
          await t.tap(find.byKey(const ValueKey('avatar-save')));
          await t.pump();
          await t.pumpAndSettle();
        }
        expect(find.byType(AccountAvatarPicker), findsNothing);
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
