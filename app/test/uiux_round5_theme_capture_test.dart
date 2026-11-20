import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vault/data/account_display_name.dart';
import 'package:vault/data/account_avatar.dart';
import 'package:vault/data/app_appearance.dart';
import 'package:vault/data/qr_auto_close_service.dart';
import 'package:vault/data/recovery_service.dart';
import 'package:vault/data/signer_network.dart';
import 'package:vault/data/vault_service.dart';
import 'package:vault/ui/app_appearance_controller.dart';
import 'package:vault/ui/app_controller.dart';
import 'package:vault/ui/app_theme.dart';
import 'package:vault/ui/product_shell.dart';
import 'package:vault/ui/vault_controller.dart';
import 'package:vault/ui/vault_semantic_ids.dart';

import 'support/vault_semantic_finders.dart';
import 'support/custody_fakes.dart';
import 'support/account_avatar_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/uiux_round1_capture.dart';

class _Appearance implements AppAppearanceStore {
  _Appearance(this.value);
  AppAppearance value;
  @override
  Future<AppAppearance> read() async => value;
  @override
  Future<void> write(AppAppearance value) async => this.value = value;
}

class _Names implements AccountDisplayNameStore {
  @override
  Future<AccountDisplayName?> load() async =>
      AccountDisplayName.defaultAccount0;
  @override
  Future<void> save(AccountDisplayName value) async {}
  @override
  Future<void> clear() async {}
}

class _Qr implements QrAutoCloseService {
  @override
  Future<QrAutoClosePreference> read() async => const QrAutoClosePreference(
    enabled: false,
    revision: 1,
    retryRequired: false,
  );
  @override
  Future<void> cancel(String id) async {}
  @override
  Future<QrAutoCloseResult> set(
    String id, {
    required bool enabled,
    required int expectedRevision,
  }) => throw UnimplementedError();
}

void _validateCaptureDestination(String directory, String source) {
  if (!directory.startsWith('/') ||
      !RegExp(r'^[0-9a-f]{40}$').hasMatch(source)) {
    throw StateError(
      'Explicit absolute capture directory and exact source revision are required',
    );
  }
  final head = Process.runSync('git', ['rev-parse', 'HEAD']);
  final clean = Process.runSync('git', ['diff', '--quiet', 'HEAD', '--']);
  if (head.exitCode != 0 ||
      head.stdout.toString().trim() != source ||
      clean.exitCode != 0) {
    throw StateError('Capture source must match the clean current checkout');
  }
  final target = Directory(directory);
  if (target.existsSync() && target.listSync().isNotEmpty) {
    throw StateError(
      'Capture output must be empty to preserve previous evidence',
    );
  }
}

void main() {
  const enabled = bool.fromEnvironment('UIUX_ROUND5_CAPTURE');
  const exact390SheetOnly = bool.fromEnvironment(
    'UIUX_ROUND5_CAPTURE_EXACT_390_SHEET',
  );
  const views = exact390SheetOnly
      ? <CaptureViewport>[
          (
            name: '390x844-light',
            size: Size(390, 844),
            textScale: 1,
            brightness: Brightness.light,
          ),
          (
            name: '390x844-dark',
            size: Size(390, 844),
            textScale: 1,
            brightness: Brightness.dark,
          ),
        ]
      : <CaptureViewport>[
          (
            name: '375x812-light',
            size: Size(375, 812),
            textScale: 1,
            brightness: Brightness.light,
          ),
          (
            name: '375x812-dark',
            size: Size(375, 812),
            textScale: 1,
            brightness: Brightness.dark,
          ),
          (
            name: '320x568-200-light',
            size: Size(320, 568),
            textScale: 2,
            brightness: Brightness.light,
          ),
          (
            name: '320x568-200-dark',
            size: Size(320, 568),
            textScale: 2,
            brightness: Brightness.dark,
          ),
        ];
  if (!enabled) {
    test(
      'R5 theme changed captures are opt-in',
      () {},
      skip: 'Use UIUX_ROUND5_CAPTURE=true',
    );
    return;
  }
  setUpAll(() async {
    _validateCaptureDestination(
      const String.fromEnvironment('VAULT_CAPTURE_DIRECTORY'),
      const String.fromEnvironment('VAULT_CAPTURE_SOURCE_REVISION'),
    );
    await loadCaptureFonts();
  });
  for (final view in views) {
    testWidgets('R5 explicit theme against opposite OS ${view.name}', (
      tester,
    ) async {
      configureCaptureViewport(
        tester,
        view,
        safeArea: true,
        devicePixelRatio: 3,
      );
      final os = view.brightness == Brightness.light
          ? Brightness.dark
          : Brightness.light;
      tester.platformDispatcher.platformBrightnessTestValue = os;
      final epoch = signerNetworkState.epoch + 1;
      const channel = MethodChannel('com.keplr.vizor.vault/native');
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'networkState') {
          return {'version': 1, 'network': 1, 'epoch': epoch};
        }
        if (call.method == 'appVersion') {
          return {
            'version': 1,
            'name': 'R5 host',
            'build': 'appearance',
            'supportedNetworkUpgrade': 'public upgrade',
          };
        }
        throw MissingPluginException(call.method);
      });
      addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
      await verifyNativeSignerNetwork();
      final appearance = AppAppearanceController(
        _Appearance(
          view.brightness == Brightness.light
              ? AppAppearance.light
              : AppAppearance.dark,
        ),
      );
      await appearance.load();
      final signer = VaultController(CustodyObservationNative());
      final app = AppController(
        signer,
        qrAutoCloseService: _Qr(),
        accountDisplayNameStore: _Names(),
        accountAvatarStore: MemoryAvatarStore()
          ..stored = AccountAvatar.profile03,
        passphraseService: PassphraseFake(),
        vaultService: MemoryVaultService(
          state: VaultState.locked,
          profile: RecoveryProfile.androidStrongBox.wireId,
        ),
        initialStage: AppStage.shell,
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
        appearance.dispose();
      });
      await app.refreshInventory();
      await app.runCapabilityProbe();
      await app.refreshAccountName();
      app.selectSection(AppSection.settings);
      final boundary = GlobalKey();
      await tester.pumpWidget(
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
                  builder: (context, _) => ProductShell(controller: app),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        Theme.of(tester.element(find.byType(Scaffold).first)).brightness,
        view.brightness,
      );
      Future<String> captureFrame(String id) async {
        await captureDesignSurface(
          tester,
          boundaryKey: boundary,
          scenario: id,
          viewport: view,
          primaryControls: const ['Theme'],
          devicePixelRatio: 3,
          evidence: {
            'osBrightness': os.name,
            'selectedAppearance': appearance.value.name,
            'nativeRuntime': false,
          },
        );
        return '$id-${view.name}.png';
      }

      Future<void> capture(String id) async {
        final isSheet = find.byType(BottomSheet).evaluate().isNotEmpty;
        if (isSheet) {
          await captureCatalogDetailsSheets(
            tester,
            screenId: id,
            viewportSize: view.size,
            devicePixelRatio: 3,
            snapshot: captureFrame,
          );
        } else {
          final states =
              tester
                  .stateList<ScrollableState>(find.byType(Scrollable))
                  .map((s) => s.position)
                  .toList()
                ..sort(
                  (a, b) => b.maxScrollExtent.compareTo(a.maxScrollExtent),
                );
          final position = states.firstOrNull;
          final originalOffset = position?.pixels ?? 0;
          final max = position?.maxScrollExtent ?? 0;
          final stride = (position?.viewportDimension ?? view.size.height) * .7;
          final offsets = <double>[0];
          for (var x = stride; stride > 0 && x < max; x += stride) {
            offsets.add(x);
          }
          if (max > .5) offsets.add(max);
          for (var i = 0; i < offsets.length; i++) {
            position?.jumpTo(offsets[i]);
            await tester.pumpAndSettle();
            await captureFrame('$id-s${i + 1}');
          }
          position?.jumpTo(originalOffset);
          await tester.pumpAndSettle();
        }
      }

      if (!exact390SheetOnly) await capture('settings-appearance');
      // Keep the original label's scroll geometry while locating its row by ID.
      final themeLabel = find
          .descendant(
            of: vaultControl(VaultSemanticIds.settingsTheme),
            matching: find.byType(Text),
          )
          .first;
      await tester.scrollUntilVisible(
        vaultControl(VaultSemanticIds.settingsTheme),
        160,
      );
      await tester.ensureVisible(themeLabel);
      await tester.pumpAndSettle();
      await tester.tap(vaultControl(VaultSemanticIds.settingsTheme));
      await tester.pumpAndSettle();
      if (exact390SheetOnly) {
        await captureFrame('settings-theme-sheet');
      } else {
        await capture('settings-theme-sheet');
      }
      expect(find.text('System'), findsOneWidget);
      expect(find.text('Light').evaluate().isNotEmpty, isTrue);
      expect(find.text('Dark').evaluate().isNotEmpty, isTrue);
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      if (exact390SheetOnly) {
        await tester.pumpWidget(const SizedBox.shrink());
        return;
      }
      await tester.scrollUntilVisible(
        find.text('Remove wallet from this phone'),
        180,
      );
      await tester.pumpAndSettle();
      await captureDesignSurface(
        tester,
        boundaryKey: boundary,
        scenario: 'settings-appearance-bottom',
        viewport: view,
        primaryControls: const ['Remove wallet from this phone'],
        devicePixelRatio: 3,
        evidence: {
          'osBrightness': os.name,
          'selectedAppearance': appearance.value.name,
          'nativeRuntime': false,
        },
      );
      await tester.pumpWidget(const SizedBox.shrink());
    });
  }
}
