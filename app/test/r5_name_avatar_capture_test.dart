import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/passphrase_service.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'account_name_editor_test.dart' show EditorStore;
import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/uiux_round1_capture.dart';

const enabled = bool.fromEnvironment('R5_PROFILE_CAPTURE');
const views = <CaptureViewport>[
  (
    name: 'light',
    size: Size(390, 844),
    textScale: 1,
    brightness: Brightness.light,
  ),
  (
    name: 'dark',
    size: Size(390, 844),
    textScale: 1,
    brightness: Brightness.dark,
  ),
  (
    name: 'dense_light',
    size: Size(320, 740),
    textScale: 2,
    brightness: Brightness.light,
  ),
  (
    name: 'dense_dark',
    size: Size(320, 740),
    textScale: 2,
    brightness: Brightness.dark,
  ),
];
final records = <Map<String, Object?>>[];
bool captureDestinationReady = false;
final output = Directory(
  const String.fromEnvironment('PROFILE_CAPTURE_DIRECTORY'),
);

final class _CaptureAppearance implements AppAppearanceStore {
  _CaptureAppearance(this.value);
  AppAppearance value;
  bool fails = false;
  Completer<void>? pending;
  @override
  Future<AppAppearance> read() async => value;
  @override
  Future<void> write(AppAppearance next) async {
    await pending?.future;
    if (fails) throw StateError('Synthetic theme ACK failure');
    value = next;
  }
}

final class _CatalogQrSetting implements QrAutoCloseService {
  @override
  Future<QrAutoClosePreference> read() async => const QrAutoClosePreference(
    enabled: false,
    revision: 1,
    retryRequired: false,
  );
  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) => Future.error(UnsupportedError('Capture never changes QR policy'));
  @override
  Future<void> cancel(String id) async {}
}

void _validateCaptureDestination(String directory, String source) {
  if (!directory.startsWith('/') ||
      (source != 'working-tree' &&
          !RegExp(r'^[0-9a-f]{40}$').hasMatch(source))) {
    throw StateError(
      'Explicit absolute capture directory and a revision or working-tree marker are required',
    );
  }
  if (source != 'working-tree') {
    final head = Process.runSync('git', ['rev-parse', 'HEAD']);
    final clean = Process.runSync('git', ['diff', '--quiet', 'HEAD', '--']);
    if (head.exitCode != 0 ||
        head.stdout.toString().trim() != source ||
        clean.exitCode != 0) {
      throw StateError('Capture source must match the clean current checkout');
    }
  }
  final target = Directory(directory);
  if (target.existsSync() && target.listSync().isNotEmpty) {
    throw StateError(
      'Capture output must be empty to preserve previous evidence',
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    if (enabled) {
      _validateCaptureDestination(
        const String.fromEnvironment('PROFILE_CAPTURE_DIRECTORY'),
        const String.fromEnvironment('VAULT_CAPTURE_SOURCE_REVISION'),
      );
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'networkState') {
          return {
            'version': 1,
            'network': 1,
            'epoch': signerNetworkState.epoch + 1,
          };
        }
        throw MissingPluginException();
      });
      await verifyNativeSignerNetwork();
      messenger.setMockMethodCallHandler(channel, null);
      await loadCaptureFonts();
      output.createSync(recursive: true);
      captureDestinationReady = true;
    }
  });
  tearDownAll(() {
    if (enabled && captureDestinationReady) {
      File('${output.path}/manifest.json').writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({
          'schema': 'vizor-vault.profile-capture-records.v1',
          'scope': 'combined Home and Settings Theme/name/avatar changed surfaces only',
          'source': const String.fromEnvironment(
            'VAULT_CAPTURE_SOURCE_REVISION',
            defaultValue: 'working-tree',
          ),
          'synthetic_only': true,
          'native_visual': 'NOT_RUN',
          'substitutes': 'Memory avatar/name/inventory/passphrase and appearance ACK; QR preference OFF fixture; native version unavailable.',
          'fixture_selected_network': 'mainnet via host networkState admission',
          'note': 'Host inset simulation only; no OS keyboard, native channel or device rendering.',
          'viewports': [
            {
              for (final v in views)
                v.name: {
                  'width': v.size.width,
                  'height': v.size.height,
                  'scale': v.textScale,
                  'dpr': 3,
                },
            },
          ],
          'entries': records,
        }),
      );
    }
  });
  for (final view in views) {
    testWidgets('profile changed surfaces ${view.name}', (t) async {
      configureCaptureViewport(t, view, safeArea: true, devicePixelRatio: 3);
      final names = EditorStore()
        ..stored = AccountDisplayName.fromLocalInput('Personal');
      final avatars = MemoryAvatarStore()..stored = AccountAvatar.profile06;
      final passphrase = PassphraseFake();
      final signer = VaultController(CustodyObservationNative());
      final app = AppController(
        signer,
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        ),
        networkService: RemovalNetworkService(),
        qrAutoCloseService: _CatalogQrSetting(),
        passphraseService: passphrase,
        accountDisplayNameStore: names,
        accountAvatarStore: avatars,
      );
      addTearDown(app.dispose);
      addTearDown(signer.dispose);
      Future<void> refreshVerified() async {
        var done = false;
        Object? failure;
        unawaited(
          app.refreshInventory().then(
            (_) {
              done = true;
            },
            onError: (Object e) {
              done = true;
              failure = e;
            },
          ),
        );
        for (var frame = 0; frame < 100 && !done; frame++) {
          await t.pump(const Duration(milliseconds: 16));
        }
        expect(
          done,
          isTrue,
          reason: 'Host controller inventory must settle within bounded frames',
        );
        expect(failure, isNull);
      }

      await refreshVerified();
      final appearanceStore = _CaptureAppearance(
        view.brightness == Brightness.light
            ? AppAppearance.light
            : AppAppearance.dark,
      );
      final appearance = AppAppearanceController(appearanceStore);
      await appearance.load();
      addTearDown(appearance.dispose);
      t.platformDispatcher.platformBrightnessTestValue =
          view.brightness == Brightness.light
          ? Brightness.dark
          : Brightness.light;
      final boundary = GlobalKey();
      await t.pumpWidget(
        RepaintBoundary(
          key: boundary,
          child: ListenableBuilder(
            listenable: appearance,
            builder: (context, _) => AppAppearanceScope(
              controller: appearance,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(Brightness.light),
                darkTheme: buildAppTheme(Brightness.dark),
                themeMode: appearance.themeMode,
                home: ListenableBuilder(
                  listenable: app,
                  builder: (c, _) => ProductShell(controller: app),
                ),
              ),
            ),
          ),
        ),
      );
      await t.pumpAndSettle();
      expect(
        Theme.of(t.element(find.byType(Scaffold).first)).brightness,
        view.brightness,
      );
      Future<void> settleCapture() async {
        if (appearance.busy) {
          await t.pump(const Duration(milliseconds: 16));
        } else {
          await t.pumpAndSettle();
        }
      }

      Future<void> snapshot(
        String id,
        String state, {
        bool sheet = false,
        double keyboard = 0,
      }) async {
        const selected = String.fromEnvironment('PROFILE_CAPTURE_CASES');
        if (selected.isNotEmpty &&
            !selected.split(',').contains('$id:$state')) {
          return;
        }
        final insets = sheet ? const [34.0, 48.0] : const [34.0];
        for (final bottom in insets) {
          t.view.viewPadding = FakeViewPadding(top: 47 * 3, bottom: bottom * 3);
          t.view.padding = FakeViewPadding(
            top: 47 * 3,
            bottom: keyboard > 0 ? 0 : bottom * 3,
          );
          t.view.viewInsets = FakeViewPadding(bottom: keyboard * 3);
          await settleCapture();
          await precacheVisibleImages(t);
          final scrolls =
              (sheet
                      ? find.descendant(
                          of: find.byType(BottomSheet),
                          matching: find.byType(Scrollable),
                        )
                      : find.byType(Scrollable))
                  .evaluate()
                  .map((e) => (e as StatefulElement).state)
                  .whereType<ScrollableState>()
                  .map((s) => s.position)
                  .where(
                    (s) =>
                        axisDirectionToAxis(s.axisDirection) == Axis.vertical,
                  )
                  .toList()
                ..sort(
                  (a, b) => b.maxScrollExtent.compareTo(a.maxScrollExtent),
                );
          final position = scrolls.firstOrNull;
          final max = position?.maxScrollExtent ?? 0;
          final stride = math.max(
            16.0,
            (position?.viewportDimension ?? view.size.height) * .75,
          );
          final offsets = <double>[0];
          for (var x = stride; x < max; x += stride) {
            offsets.add(x);
          }
          if (max > .5) offsets.add(max);
          final files = <String>[];
          for (var i = 0; i < offsets.length; i++) {
            position?.jumpTo(offsets[i]);
            await settleCapture();
            expect(t.takeException(), isNull);
            if (sheet && i == offsets.length - 1) {
              final footer = find.byKey(
                ValueKey(
                  id == 'settings-avatar-picker'
                      ? 'avatar-cancel'
                      : 'account-name-cancel',
                ),
              );
              if (footer.evaluate().isNotEmpty) {
                expect(footer.hitTestable(), findsOneWidget);
                expect(
                  t.getBottomRight(footer).dy,
                  lessThanOrEqualTo(
                    view.size.height - math.max(bottom, keyboard) + 1,
                  ),
                  reason:
                      'Last action must stay fully above safe/keyboard inset',
                );
              }
            }
            final name =
                '$id-$state-${view.name}-b${bottom.toInt()}-s${i + 1}.png';
            final renderer =
                boundary.currentContext!.findRenderObject()!
                    as RenderRepaintBoundary;
            await t.runAsync(() async {
              final image = await renderer.toImage(pixelRatio: 3);
              final bytes = await image.toByteData(
                format: ui.ImageByteFormat.png,
              );
              image.dispose();
              File('${output.path}/$name')
                  .writeAsBytesSync(bytes!.buffer.asUint8List());
            });
            files.add(name);
          }
          records.add({
            'flow': id == 'home-ready' ? 'Home' : 'Settings',
            'screen_id': id,
            'state': state,
            'viewport': view.name,
            'bottom_view_padding': bottom,
            'keyboard_inset': keyboard,
            'full_extent': true,
            'offsets': offsets,
            'files': files,
            'fake_native': true,
            'selected_appearance': appearance.value.name,
            'rendered_brightness': Theme.of(
              t.element(find.byType(Scaffold).first),
            ).brightness.name,
            'name_saves': names.saves,
            'avatar_saves': avatars.saves,
          });
          position?.jumpTo(0);
        }
        t.view.viewInsets = const FakeViewPadding();
        t.view.padding = const FakeViewPadding(top: 141, bottom: 102);
        t.view.viewPadding = const FakeViewPadding(top: 141, bottom: 102);
        await t.pump();
      }

      Future<void> openRow(String label, String identifier) async {
        await Scrollable.ensureVisible(
          t.element(vaultControl(identifier)),
          alignment: .5,
        );
        await t.pump();
        await t.tap(vaultControl(identifier));
        await t.pumpAndSettle();
        expect(find.byType(BottomSheet), findsOneWidget);
      }

      Future<void> closeSheet() async {
        final close =
            [
                  VaultSemanticIds.actionClose,
                  VaultSemanticIds.settingsNameCancel,
                  VaultSemanticIds.settingsProfileImageCancel,
                ]
                .map(vaultControl)
                .firstWhere((finder) => finder.evaluate().isNotEmpty);
        await t.tap(close.last);
        await t.pumpAndSettle();
      }

      await snapshot('home-ready', 'selected-06');
      app.selectSection(AppSection.settings);
      await t.pumpAndSettle();
      await snapshot('settings', 'selected-06');
      await openRow('Theme', VaultSemanticIds.settingsTheme);
      await snapshot('settings-theme-sheet', 'open', sheet: true);
      appearanceStore.pending = Completer<void>();
      appearanceStore.fails = true;
      await t.ensureVisible(find.text('System'));
      await t.tap(vaultControl(VaultSemanticIds.settingsThemeSystem));
      await t.pump();
      await snapshot('settings-theme-sheet', 'saving', sheet: true);
      appearanceStore.pending!.complete();
      await t.pumpAndSettle();
      await snapshot('settings-theme-sheet', 'save-error', sheet: true);
      appearanceStore.pending = null;
      appearanceStore.fails = false;
      t.platformDispatcher.platformBrightnessTestValue = view.brightness;
      await t.ensureVisible(find.text('System'));
      await t.tap(vaultControl(VaultSemanticIds.settingsThemeSystem));
      await t.pumpAndSettle();
      expect(appearance.value, AppAppearance.system);
      expect(
        Theme.of(t.element(find.byType(Scaffold).first)).brightness,
        view.brightness,
      );
      await snapshot('settings', 'theme-system-saved');
      expect(app.stage, AppStage.shell);
      expect(app.section, AppSection.settings);
      expect(find.byType(BottomSheet), findsNothing);
      expect(vaultControl(VaultSemanticIds.settingsName), findsOneWidget);

      await openRow('Name', VaultSemanticIds.settingsName);
      await snapshot('settings-name-edit', 'open', sheet: true);
      await t.enterText(find.byType(TextField), 'Travel wallet');
      await snapshot(
        'settings-name-edit',
        'draft-keyboard',
        sheet: true,
        keyboard: 260,
      );
      names.onSave = (_) async =>
          throw StateError('Synthetic native ACK failure');
      await t.ensureVisible(find.byKey(const ValueKey('account-name-save')));
      await t.tap(find.byKey(const ValueKey('account-name-save')));
      await t.pumpAndSettle();
      await snapshot('settings-name-edit', 'save-error', sheet: true);
      final namePending = Completer<void>();
      names.onSave = (_) => namePending.future;
      await t.ensureVisible(find.byKey(const ValueKey('account-name-save')));
      await t.tap(find.byKey(const ValueKey('account-name-save')));
      await t.pump();
      await snapshot('settings-name-edit', 'saving', sheet: true);
      namePending.complete();
      await t.pump();
      await t.pumpAndSettle();
      await t.pump();
      await t.pumpAndSettle();
      await openRow('Name', VaultSemanticIds.settingsName);
      await snapshot('settings-name-edit', 'reopened-saved', sheet: true);
      await closeSheet();
      await openRow('Profile image', VaultSemanticIds.settingsProfileImage);
      await snapshot('settings-avatar-picker', 'open-06', sheet: true);
      for (final avatar in AccountAvatar.values) {
        final choice = find.byKey(ValueKey('avatar-choice-${avatar.id}'));
        await t.ensureVisible(choice);
        await t.pump();
        await t.tap(choice);
        await snapshot(
          'settings-avatar-picker',
          'draft-${avatar.id}',
          sheet: true,
        );
      }
      avatars.onSave = (_) async =>
          throw StateError('Synthetic native ACK failure');
      await t.ensureVisible(find.byKey(const ValueKey('avatar-save')));
      await t.tap(find.byKey(const ValueKey('avatar-save')));
      await t.pumpAndSettle();
      await snapshot('settings-avatar-picker', 'save-error', sheet: true);
      final pending = Completer<void>();
      avatars.onSave = (_) => pending.future;
      await t.ensureVisible(find.byKey(const ValueKey('avatar-save')));
      await t.tap(find.byKey(const ValueKey('avatar-save')));
      await t.pump();
      await snapshot('settings-avatar-picker', 'saving', sheet: true);
      pending.complete();
      await t.pumpAndSettle();
      passphrase.selected = WalletContextKind.passphrase;
      await refreshVerified();
      await t.pumpAndSettle();
      await snapshot('settings', 'hidden-disabled');
      app.selectSection(AppSection.home);
      await t.pumpAndSettle();
      await snapshot('home-ready', 'hidden-default');
      passphrase.selected = WalletContextKind.base;
      avatars.onLoad = () async =>
          throw StateError('Synthetic metadata read failure');
      await refreshVerified();
      app.selectSection(AppSection.settings);
      await t.pumpAndSettle();
      await snapshot('settings', 'read-error');
      await openRow('Profile image', VaultSemanticIds.settingsProfileImage);
      await snapshot('settings-avatar-picker', 'read-error', sheet: true);
      await t.tap(vaultControl(VaultSemanticIds.actionPageClose));
      await t.pumpAndSettle();
      passphrase.selected = WalletContextKind.unavailable;
      await refreshVerified();
      await t.pumpAndSettle();
      await snapshot('settings', 'context-unavailable');
      await t.pumpWidget(const SizedBox.shrink());
    }, skip: !enabled);
  }
}
