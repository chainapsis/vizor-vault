import 'support/sheet_exit.dart';
import 'support/wallet_display_lookup_fake.dart';

import 'package:material_ui/material_ui.dart';

import 'dart:ui'
    show DisplayFeature, DisplayFeatureState, DisplayFeatureType, Tristate;

import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter/rendering.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/state/account_display_name_controller.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/settings/native/experimental_setting_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/settings/native/security_log_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/theme/theme.dart';
import 'package:vizor_vault/core/design/theme/vault_icons.dart';
import 'package:vizor_vault/core/design/widgets/vault_icon.dart';
import 'package:vizor_vault/core/design/widgets/task_components.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/account_avatar_fakes.dart';
import 'support/custody_fakes.dart';
import 'support/connection_state_fake.dart';

import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';

import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/vault_semantic_finders.dart';

import 'package:vizor_vault/core/design/widgets/grouped.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';
import 'package:vizor_vault/core/design/theme/tokens.dart';

class _Names implements AccountDisplayNameClient {
  @override
  Future<AccountDisplayName?> load() async =>
      AccountDisplayName.fromLocalInput('Main');
  @override
  Future<void> save(AccountDisplayName name) async {}
  @override
  Future<void> clear() async {}
}

MemoryVaultService? _displayVault;

Object _settingsNativeReply(MethodCall call) {
  if (call.method == 'walletSelectionSession') {
    return {'version': 1, 'session': '0100000000000000'};
  }
  if (call.method == 'selectedWalletDisplayIdentity') {
    final hidden =
        _displayVault?.sessions.current?.context.kind ==
        WalletContextKind.passphrase;
    return DisplayProjectionFixture(
      shortId: 'ABCD EF01',
      avatar: 2,
      name: hidden ? 'Valiant Pioneer' : 'Main',
    ).wire;
  }
  if (call.method == 'appVersion') {
    return {
      'version': 1,
      'name': '0.1.0',
      'build': '2026102109',
      'supportedNetworkUpgrade': 'NU6.3, NU7',
    };
  }
  throw MissingPluginException(call.method);
}

class _Verification implements ExperimentalSettingClient {
  _Verification(this.fail);
  int reads = 0;
  final bool fail;
  @override
  Future<ExperimentalPreference> read() async {
    reads++;
    if (fail) {
      throw const NativeFailure(
        'one_time_address_verification_setting_unavailable',
      );
    }
    return const ExperimentalPreference(enabled: false);
  }

  @override
  Future<ExperimentalPreference> set({required bool enabled}) async =>
      ExperimentalPreference(enabled: enabled);
}

class _HeldSecurityLog implements SecurityLogClient {
  final reply = Completer<List<SecurityLogEvent>>();
  @override
  Future<List<SecurityLogEvent>> read(String session) => reply.future;
  @override
  Future<void> recordSignal(String session, SecurityEventKind kind) async {}
}

class _RecordingSecurityLog implements SecurityLogClient {
  int reads = 0;
  @override
  Future<List<SecurityLogEvent>> read(String session) async {
    reads++;
    return [SecurityLogEvent(SecurityEventKind.created, 20000, 1)];
  }

  @override
  Future<void> recordSignal(String session, SecurityEventKind kind) async {}
}

const _groups = <String, List<(String, String, IconData?)>>{
  'Vault': [
    ('Passphrase account', VaultSemanticIds.passphraseEntry, VaultIcons.layers),
    ('Add another vault', VaultSemanticIds.settingsAddWallet, VaultIcons.add),
    ('Lock Vizor Vault', VaultSemanticIds.settingsLockWallet, VaultIcons.lock),
  ],
  'Security': [
    ('Unlock method', VaultSemanticIds.settingsUnlockMethod, VaultIcons.pin),
    ('Offline check', VaultSemanticIds.settingsProtection, VaultIcons.airplane),
  ],
  'Display': [('Theme', VaultSemanticIds.settingsTheme, VaultIcons.contrast)],
  'Experimental': [
    ('Testnet', VaultSemanticIds.settingsTestnet, VaultIcons.experimental),
  ],
  'About': [
    (
      'About & update guide',
      VaultSemanticIds.settingsOfflineUpdate,
      VaultIcons.info,
    ),
  ],
};

Finder _section(String title) => find
    .ancestor(of: find.text(title).last, matching: find.byType(Column))
    .first;

Future<GlobalKey> _mount(
  WidgetTester tester,
  CaptureViewport viewport, {
  bool fail = false,
  bool hidden = false,
  bool openSettings = true,
  ConnectionStateController? connections,
  TargetPlatform? platform,
  MemoryVaultService? vault,
  SecurityLogClient? securityLog,
  TextDirection? direction,
}) async {
  configureCaptureViewport(tester, viewport, safeArea: true);
  final signer = VaultController(CustodyObservationNative());
  vault ??= MemoryVaultService(
    state: VaultState.locked,
    profile: 'android-strongbox',
  );
  _displayVault = vault;
  final verification = _Verification(fail);
  final app = AppController(
    signer,
    connections: connections,
    securityLogService: securityLog,
    vaultService: vault,
    accountDisplayNameStore: _Names(),
    accountAvatarStore: MemoryAvatarStore(),
    // Share native selection facts so the original hidden-vault UI assertions still apply.
    passphraseService: PassphraseFake(sessions: vault.sessions)
      ..selected = hidden
          ? WalletContextKind.passphrase
          : WalletContextKind.base,
    oneTimeAddressVerificationService: verification,
  );
  addTearDown(() {
    app.dispose();
    signer.dispose();
  });
  await app.refreshInventory();
  if (openSettings) app.selectSection(AppSection.settings);
  final boundary = GlobalKey();
  await tester.pumpWidget(
    RepaintBoundary(
      key: boundary,
      child: MaterialApp(
        builder: direction == null
            ? null
            : (context, child) =>
                  Directionality(textDirection: direction, child: child!),
        debugShowCheckedModeBanner: false,
        theme: buildAppTheme(viewport.brightness, platform: platform),
        home: ProductShell(controller: app),
      ),
    ),
  );
  await tester.pumpAndSettle();
  expect(verification.reads, 0);
  return boundary;
}

Future<void> _show(WidgetTester tester, String label) async {
  await tester.scrollUntilVisible(
    find.text(label).last,
    180,
    scrollable: find.byType(Scrollable).first,
  );
  await tester.ensureVisible(find.text(label).last);
  await tester.pumpAndSettle();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  const channel = MethodChannel('com.keplr.vizor.vault/native');
  setUp(() {
    _displayVault = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
          channel,
          (call) async => _settingsNativeReply(call),
        );
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null),
  );

  for (final viewport in captureViewports.take(2)) {
    testWidgets(
      'Privacy Policy shows an offline QR below removal ${viewport.name}',
      (tester) async {
        final boundary = await _mount(tester, viewport);
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue();
        await _show(tester, 'Privacy Policy');
        final button = vaultControl(VaultSemanticIds.settingsPrivacyPolicy);
        expect(tester.getSize(button).height, greaterThanOrEqualTo(48));
        expect(
          tester.getRect(button).top,
          greaterThan(
            tester
                .getRect(vaultControl(VaultSemanticIds.retirementEntry))
                .bottom,
          ),
        );
        const qr = AssetImage('assets/marks/privacy-policy.png');
        expect(find.image(qr), findsNothing);
        await tester.runAsync(() => precacheImage(qr, tester.element(button)));
        // Observe the whole open/close interaction, after Settings has loaded.
        final calls = <String>[];
        final messenger = tester.binding.defaultBinaryMessenger;
        messenger.setMockMethodCallHandler(channel, (call) async {
          calls.add(call.method);
          return _settingsNativeReply(call);
        });
        messenger.setMockMethodCallHandler(SystemChannels.platform, (
          call,
        ) async {
          if (call.method != 'HapticFeedback.vibrate' &&
              call.method != 'SystemSound.play') {
            calls.add(call.method);
          }
          return null;
        });
        addTearDown(
          () =>
              messenger.setMockMethodCallHandler(SystemChannels.platform, null),
        );
        await tester.tap(button);
        await tester.pumpAndSettle();
        expect(find.image(qr), findsOneWidget);
        expect(find.text('vizor.cash/privacy-policy'), findsOneWidget);
        if (const bool.hasEnvironment('VAULT_CAPTURE_DIRECTORY')) {
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'settings-privacy-qr',
            viewport: viewport,
            primaryControls: const [VaultSemanticIds.actionClose],
            evidence: const {'publicFixture': true},
          );
        }
        await expectSheetExit(
          tester,
          find.image(qr),
          () => tester.tap(vaultControl(VaultSemanticIds.actionClose)),
        );
        await tester.pumpAndSettle();
        expect(calls, isEmpty);
        expect(find.image(qr), findsNothing);
      },
    );
  }

  testWidgets('PIN shuffle saves directly for all vaults', (tester) async {
    const channel = MethodChannel('com.keplr.vizor.vault/app_appearance');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    var value = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'bootstrapPublicState') {
        return {
          'version': 1,
          'theme': 'system',
          'pinShuffle': value,
          'setupComplete': false,
          'vaultKeyboard': value,
        };
      }
      if (call.method == 'pinShuffleWrite') {
        value = call.arguments['enabled'] as bool;
      }
      return {'version': 1, 'enabled': value};
    });
    await _mount(tester, captureViewports[1]);
    await _show(tester, 'Unlock method');
    await tester.tap(vaultControl(VaultSemanticIds.settingsUnlockMethod));
    await tester.pumpAndSettle();
    await _show(tester, 'Shuffle PIN keypad');
    final row = vaultControl(VaultSemanticIds.settingsPinShuffle);
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(value, isTrue);
    expect(
      tester.getSemantics(row).getSemanticsData().flagsCollection.isToggled,
      Tristate.isTrue,
    );
    await tester.tap(row);
    await tester.pumpAndSettle();
    expect(value, isFalse);
  });

  testWidgets(
    'Settings stays on one pane and keeps its scroll position on return',
    (tester) async {
      const hinge = Rect.fromLTWH(420, 0, 24, 800);
      tester.view.displayFeatures = const [
        DisplayFeature(
          bounds: hinge,
          type: DisplayFeatureType.hinge,
          state: DisplayFeatureState.postureHalfOpened,
        ),
      ];
      addTearDown(tester.view.resetDisplayFeatures);
      await _mount(tester, (
        name: 'fold',
        size: const Size(864, 800),
        textScale: 1.0,
        brightness: Brightness.light,
      ), openSettings: false);
      final entry = vaultControl(VaultSemanticIds.settingsEntry);
      final back = vaultControl(VaultSemanticIds.actionBack);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      final autoLock = vaultControl(VaultSemanticIds.settingsAutoLock);
      for (final target in [
        back,
        find.text('Settings'),
        vaultControl(VaultSemanticIds.settingsName),
        vaultControl(VaultSemanticIds.settingsConnectWallet),
        autoLock,
        vaultControl(VaultSemanticIds.retirementEntry),
      ]) {
        expect(tester.getRect(target).right, lessThanOrEqualTo(hinge.left));
      }
      expect(autoLock.hitTestable(), findsNothing);
      await Scrollable.ensureVisible(tester.element(autoLock), alignment: .5);
      await tester.pumpAndSettle();
      final position = tester.getRect(autoLock);
      await tester.tap(autoLock);
      await tester.pumpAndSettle();
      expect(
        find.text('Choose when this vault locks after you leave the app.'),
        findsOneWidget,
      );
      await tester.tap(vaultControl(VaultSemanticIds.actionClose));
      await tester.pumpAndSettle();
      expect(tester.getRect(autoLock), position);

      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(entry.hitTestable(), findsOneWidget);
      await tester.tap(entry);
      await tester.pumpAndSettle();
      expect(tester.getRect(autoLock), position);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(entry.hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'Security groups both authentication rows before the keyboard and log',
    (tester) async {
      await _mount(tester, captureViewports[1]);
      final rows = [
        for (final id in [
          VaultSemanticIds.settingsUnlockMethod,
          VaultSemanticIds.settingsSigning,
          VaultSemanticIds.settingsVaultKeyboard,
          VaultSemanticIds.settingsSecurityLog,
        ])
          tester.getRect(vaultControl(id)),
      ];
      for (var i = 1; i < rows.length; i++) {
        expect(rows[i].top, greaterThanOrEqualTo(rows[i - 1].bottom));
      }
    },
  );

  for (final unreadable in [false, true]) {
    testWidgets(
      'Vault keyboard switch saves without credential entry unreadable=$unreadable',
      (tester) async {
        const channel = MethodChannel('com.keplr.vizor.vault/app_appearance');
        bool? enabled = unreadable ? null : false;
        final writes = <bool>[];
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          channel,
          (call) async {
            if (call.method == 'bootstrapPublicState') {
              return {
                'version': 1,
                'theme': 'system',
                'pinShuffle': false,
                'setupComplete': false,
                'vaultKeyboard': enabled,
              };
            }
            if (call.method == 'vaultKeyboardWrite') {
              enabled = call.arguments['enabled'] as bool;
              writes.add(enabled!);
            }
            return {'version': 1, 'enabled': enabled};
          },
        );
        await _mount(tester, captureViewports[1]);
        await _show(tester, 'Vault keyboard');
        await tester.tap(vaultControl(VaultSemanticIds.settingsVaultKeyboard));
        await tester.pumpAndSettle();
        expect(writes, [!unreadable]);
        expect(find.text('Vault keyboard'), findsOneWidget);
        expect(
          find.text('Passwords, passphrases, and recovery phrases'),
          findsOneWidget,
        );
      },
    );
  }

  testWidgets('passcode change recovers an optional Settings Vault ID', (
    tester,
  ) async {
    var recovered = false;
    var captures = 0;
    var displayReads = 0;
    var summaryReads = 0;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'walletSelectionSession') captures++;
          if (call.method == 'selectedWalletDisplayIdentity') {
            displayReads++;
            if (!recovered) throw PlatformException(code: 'vault_inactive');
          }
          if (call.method == 'selectedWalletSummary') {
            summaryReads++;
            return {'version': 2, 'number': 1, 'count': 1};
          }
          return _settingsNativeReply(call);
        });
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    )..onChangePasscode = (_) async => PasscodeChangeOutcome.changed;
    await _mount(tester, captureViewports[1], vault: vault);
    expect(displayReads, 2);
    expect(find.text('Main'), findsOneWidget);
    expect(find.text('ABCD EF01'), findsNothing);
    expect(find.text('Name and picture'), findsOneWidget);
    recovered = true;
    captures = displayReads = summaryReads = 0;
    final app = tester
        .widget<ProductShell>(find.byType(ProductShell))
        .controller;
    await app.changeVaultCredential();
    await tester.pumpAndSettle();
    expect(
      {
        'selectionCaptures': captures,
        'displayReads': displayReads,
        'summaryReads': summaryReads,
        'idWidgets': find.text('ABCD EF01').evaluate().length,
        'fallbackWidgets': find.text('Name and picture').evaluate().length,
      },
      {
        'selectionCaptures': 2,
        'displayReads': 1,
        'summaryReads': 1,
        'idWidgets': 1,
        'fallbackWidgets': 0,
      },
    );
    expect(find.text('Main'), findsOneWidget);
  });

  for (final (platform, width, scale) in [
    for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) ...[
      (platform, 375, 1.0),
      (platform, 375, 2.0),
      (platform, 320, 2.0),
    ],
  ]) {
    final viewport = (
      name: '$width-${platform.name}-light',
      size: Size(width.toDouble(), 812),
      textScale: scale,
      brightness: Brightness.light,
    );
    for (final password in [false, true]) {
      testWidgets(
        'Settings shows confirmed unlock and signing labels ${viewport.name} $scale password=$password',
        (tester) async {
          final vault = MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          );
          final biometric = platform == TargetPlatform.iOS
              ? 'Face ID'
              : 'Fingerprint';
          void confirm(bool enabled) {
            vault.unlockSettings = VaultUnlockSettings(
              usesPassword: password,
              biometricName: biometric,
              biometricEnabled: enabled,
              biometricAvailable: true,
            );
            vault.signingSettings = VaultSigningSettings(
              usesPassword: password,
              biometricName: biometric,
              biometricEnabled: enabled,
              biometricAvailable: true,
              policy: enabled
                  ? VaultSigningPolicy.credentialThenBiometrics
                  : VaultSigningPolicy.credential,
            );
          }

          confirm(true);
          var nextEnabled = false;
          vault.onConfigureBiometrics = () async {
            confirm(nextEnabled);
          };
          final boundary = await _mount(
            tester,
            viewport,
            vault: vault,
            platform: platform,
          );
          final app = tester
              .widget<SettingsScreen>(find.byType(SettingsScreen))
              .controller;
          final credential = password ? 'Password' : 'PIN';
          if (const bool.fromEnvironment('VAULT_CAPTURE_UNLOCK_STEPS')) {
            await Scrollable.ensureVisible(
              tester.element(
                vaultControl(VaultSemanticIds.settingsUnlockMethod),
              ),
              alignment: .3,
            );
            await tester.pumpAndSettle();
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario:
                  'settings-unlock-${password ? 'password' : 'pin'}-$scale',
              viewport: viewport,
              primaryControls: [
                VaultSemanticIds.settingsUnlockMethod,
                VaultSemanticIds.settingsSigning,
              ],
              evidence: {'publicFixture': true, 'biometricEnabled': true},
            );
            if (const bool.fromEnvironment('VAULT_CAPTURE_ONLY')) {
              await tester.pumpWidget(const SizedBox.shrink());
              return;
            }
          }

          Future<void> expectLabels(String expected) async {
            for (final (id, label) in [
              (VaultSemanticIds.settingsUnlockMethod, 'Unlock method'),
              (VaultSemanticIds.settingsSigning, 'Ask before signing'),
            ]) {
              final row = vaultControl(id);
              await Scrollable.ensureVisible(
                tester.element(row),
                alignment: .5,
              );
              await tester.pumpAndSettle();
              expect(tester.getSemantics(row).label, '$label, $expected');
              final bounds = tester.getRect(row);
              Rect textBounds(String text) {
                final finder = find.descendant(
                  of: row,
                  matching: find.text(text),
                );
                expect(finder, findsOneWidget);
                expect(
                  tester
                      .renderObject<RenderParagraph>(finder)
                      .didExceedMaxLines,
                  isFalse,
                );
                final rect = tester.getRect(finder);
                expect(rect.intersect(bounds), rect);
                return rect;
              }

              final title = textBounds(label);
              final value = textBounds(expected);
              expect(title.overlaps(value), isFalse);
              if (width == 320 && scale == 2) {
                expect(value.top, greaterThanOrEqualTo(title.bottom));
                expect(value.left, closeTo(title.left, .1));
              }
              expect(tester.takeException(), isNull);
            }
          }

          await expectLabels('$credential, then $biometric');
          // The inner credential action keeps the credential-only label.
          await Scrollable.ensureVisible(
            tester.element(vaultControl(VaultSemanticIds.settingsUnlockMethod)),
            alignment: .5,
          );
          await tester.pumpAndSettle();
          await tester.tap(vaultControl(VaultSemanticIds.settingsUnlockMethod));
          await tester.pumpAndSettle();
          expect(
            find.text(password ? 'Change password' : 'Change PIN'),
            findsOneWidget,
          );
          await tester.tap(vaultControl(VaultSemanticIds.actionBack).last);
          await tester.pumpAndSettle();
          await tester.runAsync(app.configureVaultBiometrics);
          await tester.pumpAndSettle();
          await expectLabels(credential);
          nextEnabled = true;
          await tester.runAsync(app.configureVaultBiometrics);
          await tester.pumpAndSettle();
          await expectLabels('$credential, then $biometric');
          await tester.pumpWidget(const SizedBox.shrink());
        },
      );
    }
  }

  testWidgets('five occupied slots visibly disable Add another vault', (
    tester,
  ) async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          if (call.method == 'walletSelectionSession') {
            return {'version': 1, 'session': '0100000000000000'};
          }
          if (call.method == 'selectedWalletSummary') {
            return {'version': 2, 'number': 1, 'count': 5};
          }
          return _settingsNativeReply(call);
        });
    await _mount(tester, (
      name: 'full',
      size: const Size(375, 812),
      textScale: 1,
      brightness: Brightness.light,
    ));
    final semantics = tester.ensureSemantics();
    try {
      final row = vaultControl(VaultSemanticIds.settingsAddWallet);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(row).getSemanticsData().flagsCollection.isEnabled,
        Tristate.isFalse,
      );
      expect(
        find.ancestor(
          of: row,
          matching: find.byWidgetPredicate(
            (w) =>
                (w is AnimatedOpacity && w.opacity == .4) ||
                (w is Opacity && w.opacity == .4),
          ),
        ),
        findsOneWidget,
      );
      expect(find.text('5 of 5'), findsOneWidget);
    } finally {
      semantics.dispose();
    }
  });

  testWidgets('brief wallet work does not flash unavailable Settings dimming', (
    tester,
  ) async {
    final vault = MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    );
    final pending = Completer<void>();
    vault.onConfigureBiometrics = () => pending.future;
    await _mount(tester, (
      name: 'busy',
      size: const Size(375, 812),
      textScale: 1,
      brightness: Brightness.light,
    ), vault: vault);
    final app = tester
        .widget<SettingsScreen>(find.byType(SettingsScreen))
        .controller;
    final operation = app.configureVaultBiometrics();
    await tester.pump();
    expect(app.busy, isTrue);
    expect(
      find.descendant(
        of: find.byType(SettingsScreen),
        matching: find.byWidgetPredicate(
          (w) => w is AnimatedOpacity && w.opacity == .4,
        ),
      ),
      findsNothing,
    );
    pending.complete();
    await operation;
    await tester.pumpAndSettle();
    expect(app.busy, isFalse);
  });

  for (final hidden in [false, true]) {
    for (final online in [false, true]) {
      testWidgets(
        'every Settings row admits or dims hidden=$hidden online=$online',
        (tester) async {
          final service = ConnectionFake();
          if (online) {
            service.result = const ConnectionObservation(
              support: ConnectionSupport.observed,
              airplaneMode: ConnectionSetting.off,
              wifi: ConnectionSetting.on,
              bluetooth: ConnectionSetting.off,
              locationServices: ConnectionSetting.off,
              usbDebugging: UsbDebuggingSetting.unknown,
            );
          }
          final connections = ConnectionStateController(service)
            ..onLifecycle(AppLifecycleState.resumed);
          addTearDown(connections.dispose);
          await connections.refresh();
          final vault = MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          );
          final log = _RecordingSecurityLog();
          WalletSelectionController.observe('0100000000000000');
          final boundary = await _mount(
            tester,
            (
              name: 'gates',
              size: const Size(375, 812),
              textScale: 1,
              brightness: Brightness.light,
            ),
            hidden: hidden,
            connections: connections,
            vault: vault,
            securityLog: log,
            platform: TargetPlatform.android,
          );
          if (const bool.fromEnvironment('VAULT_CAPTURE_SETTINGS_GATES')) {
            for (final (section, id, alignment) in [
              ('vault', VaultSemanticIds.settingsConnectWallet, .3),
              ('security', VaultSemanticIds.settingsUnlockMethod, .3),
              ('experimental', VaultSemanticIds.retirementEntry, 1.0),
            ]) {
              await Scrollable.ensureVisible(
                tester.element(vaultControl(id)),
                alignment: alignment,
              );
              await tester.pumpAndSettle();
              await captureDesignSurface(
                tester,
                boundaryKey: boundary,
                scenario:
                    'settings-${hidden ? 'hidden' : 'base'}-${online ? 'online' : 'offline'}-$section',
                viewport: (
                  name: '375-android-light',
                  size: const Size(375, 812),
                  textScale: 1,
                  brightness: Brightness.light,
                ),
                primaryControls: [id],
                evidence: {
                  'publicFixture': true,
                  'hidden': hidden,
                  'online': online,
                  'provenance': 'Flutter host rendering; no OS secrets',
                },
              );
            }
            if (const bool.fromEnvironment('VAULT_CAPTURE_ONLY')) {
              await tester.pumpWidget(const SizedBox.shrink());
              return;
            }
          }
          final app = tester
              .widget<SettingsScreen>(find.byType(SettingsScreen))
              .controller;
          expect(app.hasPassphraseWallet, hidden);
          expect(
            vault.sessions.current?.context.kind,
            hidden ? WalletContextKind.passphrase : WalletContextKind.base,
          );
          expect(
            app.walletDisplayIdentity?.name,
            hidden ? 'Valiant Pioneer' : 'Main',
          );
          expect(
            find.descendant(
              of: vaultControl(VaultSemanticIds.settingsName),
              matching: find.text(hidden ? 'Valiant Pioneer' : 'Main'),
            ),
            findsOneWidget,
          );
          final reads = (
            vault.unlockSettingsReads,
            vault.signingSettingsReads,
            log.reads,
          );
          final semantics = tester.ensureSemantics();
          final blocked = <String>{
            if (online) ...[
              VaultSemanticIds.settingsConnectWallet,
              VaultSemanticIds.passphraseEntry,
            ],
          };
          const allRows = [
            VaultSemanticIds.settingsName,
            VaultSemanticIds.settingsConnectWallet,
            VaultSemanticIds.passphraseEntry,
            VaultSemanticIds.settingsAddWallet,
            VaultSemanticIds.settingsLockWallet,
            VaultSemanticIds.settingsUnlockMethod,
            VaultSemanticIds.settingsSigning,
            VaultSemanticIds.settingsSecurityLog,
            VaultSemanticIds.settingsProtection,
            VaultSemanticIds.settingsAutoLock,
            VaultSemanticIds.settingsTestnet,
            VaultSemanticIds.settingsOfflineUpdate,
            VaultSemanticIds.retirementEntry,
          ];
          try {
            for (final id in allRows) {
              final row = vaultControl(id);
              expect(row, findsOneWidget, reason: id);
              await tester.ensureVisible(row);
              await tester.pumpAndSettle();
              final data = tester.getSemantics(row).getSemanticsData();
              expect(
                data.flagsCollection.isEnabled,
                blocked.contains(id) ? Tristate.isFalse : Tristate.isTrue,
                reason: id,
              );
              if (blocked.contains(id)) {
                final dim = find.descendant(
                  of: row,
                  matching: find.byWidgetPredicate(
                    (w) =>
                        (w is AnimatedOpacity && w.opacity == .4) ||
                        (w is Opacity && w.opacity == .4),
                  ),
                );
                expect(dim, findsOneWidget, reason: '$id must look disabled');
              }
              if (hidden &&
                  !blocked.contains(id) &&
                  [
                    VaultSemanticIds.settingsName,
                    VaultSemanticIds.settingsUnlockMethod,
                    VaultSemanticIds.settingsSigning,
                    VaultSemanticIds.retirementEntry,
                    VaultSemanticIds.settingsTestnet,
                  ].contains(id)) {
                expect(data.hint, isEmpty);
                await tester.tap(row);
                await tester.pump();
                await tester.pump();
                await tester.pump(const Duration(milliseconds: 400));
                expect(
                  find.text('Not available in this vault'),
                  findsOneWidget,
                );
                expect(find.byType(BottomSheet), findsOneWidget);
                await tester.tap(find.text('Done'));
                await tester.pumpAndSettle();
                await tester.pump(const Duration(seconds: 5));
                await tester.pump(const Duration(milliseconds: 250));
              }
            }
            expect(find.textContaining('Restarts on Mainnet'), findsNothing);
            if (hidden) {
              expect(find.textContaining('Removes only'), findsNothing);
              expect(reads, (1, 0, 0));
              expect(await app.readVaultUnlockSettings(), vault.unlockSettings);
              expect(await app.readVaultSigningSettings(), isNull);
              // B reads its own in-memory log through the same session.
              expect(app.securityLogSession, isNotNull);
              app.openRetirement();
              expect(app.stage, AppStage.shell);
              expect(
                (
                  vault.unlockSettingsReads,
                  vault.signingSettingsReads,
                  log.reads,
                ),
                (reads.$1 + 1, reads.$2, reads.$3),
              );
              for (final id in [
                VaultSemanticIds.settingsUnlockMethod,
                VaultSemanticIds.settingsSigning,
                VaultSemanticIds.settingsSecurityLog,
              ]) {
                final data = tester
                    .getSemantics(vaultControl(id))
                    .getSemanticsData();
                expect(data.value, isEmpty);
                expect(data.label, isNot(contains('PIN')));
                expect(data.label, isNot(contains('event')));
              }
            }
            await tester.pumpWidget(const SizedBox.shrink());
          } finally {
            semantics.dispose();
          }
        },
      );
    }
  }

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    testWidgets(
      'Settings content stays in place on entry and child return: $platform',
      (tester) async {
        final unlock = Completer<VaultUnlockSettings>();
        final signing = Completer<VaultSigningSettings>();
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        );
        vault.onReadUnlockSettings = () => unlock.future;
        vault.onReadSigningSettings = () => signing.future;
        await _mount(
          tester,
          (
            name: 'settings-motion',
            size: const Size(375, 852),
            textScale: 1,
            brightness: Brightness.light,
          ),
          platform: platform,
          vault: vault,
          openSettings: false,
        );
        tester.platformDispatcher.accessibilityFeaturesTestValue =
            const FakeAccessibilityFeatures(disableAnimations: false);
        await tester.pump();

        const ids = [
          VaultSemanticIds.settingsConnectWallet,
          VaultSemanticIds.settingsUnlockMethod,
          VaultSemanticIds.settingsOfflineUpdate,
        ];
        double opacityOf(Finder control) {
          var opacity = 1.0;
          tester.element(control).visitAncestorElements((element) {
            if (element.widget case final Opacity fade) {
              opacity *= fade.opacity;
            } else if (element.widget case final FadeTransition fade) {
              opacity *= fade.opacity.value;
            }
            return true;
          });
          return opacity;
        }

        Future<void> expectStationaryContent({bool firstEntry = false}) async {
          await tester.pump();
          final positions = [
            for (final id in ids) tester.getTopLeft(vaultControl(id)),
          ];
          expect(
            opacityOf(vaultControl(ids.first)),
            firstEntry ? lessThan(1) : 1,
          );
          expect(opacityOf(vaultControl(VaultSemanticIds.actionBack)), 1);
          for (var frame = 0; frame < 56; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            for (final (index, id) in ids.indexed) {
              final position = tester.getTopLeft(vaultControl(id));
              expect(position.dx, closeTo(positions[index].dx, .01));
              expect(position.dy, closeTo(positions[index].dy, .01));
            }
          }
          expect(opacityOf(vaultControl(ids.first)), 1);
        }

        // Route motion is independent of the preceding local metadata read.
        unlock.complete(vault.unlockSettings);
        signing.complete(vault.signingSettings);
        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await expectStationaryContent(firstEntry: true);
        await tester.pumpAndSettle();
        for (final id in [
          VaultSemanticIds.settingsName,
          VaultSemanticIds.settingsUnlockMethod,
        ]) {
          await Scrollable.ensureVisible(
            tester.element(vaultControl(id)),
            alignment: .5,
          );
          await tester.pumpAndSettle();
          expect(vaultControl(id).hitTestable(), findsOneWidget);
          await tester.tap(vaultControl(id));
          await tester.pumpAndSettle();
          await tester.tap(vaultControl(VaultSemanticIds.actionBack));
          await expectStationaryContent();
        }
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final scale in [1.0, 2.0]) {
    for (final failRead in [false, true]) {
      testWidgets(
        'Settings first paint has settled metadata: scale=$scale fail=$failRead',
        (tester) async {
          final unlock = Completer<VaultUnlockSettings>();
          final signing = Completer<VaultSigningSettings>();
          final version = Completer<Object?>();
          final log = _HeldSecurityLog();
          final vault = MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          );
          vault.onReadUnlockSettings = () => unlock.future;
          vault.onReadSigningSettings = () => signing.future;
          vault.signingSettings = const VaultSigningSettings(
            usesPassword: false,
            biometricName: 'Face ID',
            biometricEnabled: true,
            biometricAvailable: true,
            policy: VaultSigningPolicy.credentialThenBiometrics,
          );
          WalletSelectionController.observe('0100000000000000');
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
              .setMockMethodCallHandler(channel, (call) async {
                if (call.method == 'appVersion') return version.future;
                if (call.method == 'selectedWalletSummary') {
                  return {'version': 2, 'number': 1, 'count': 1};
                }
                return _settingsNativeReply(call);
              });
          await _mount(
            tester,
            (
              name: 'metadata-$scale',
              size: Size(scale == 1 ? 375 : 320, 852),
              textScale: scale,
              brightness: Brightness.light,
            ),
            platform: TargetPlatform.iOS,
            vault: vault,
            securityLog: log,
            openSettings: false,
          );
          final app = tester
              .widget<ProductShell>(find.byType(ProductShell))
              .controller;
          await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
          for (var frame = 0; frame < 12; frame++) {
            if (frame == 3) {
              if (failRead) {
                unlock.completeError(const NativeFailure('vault_unavailable'));
              } else {
                unlock.complete(vault.unlockSettings);
              }
            }
            if (frame == 6) {
              if (failRead) {
                signing.completeError(const NativeFailure('vault_unavailable'));
              } else {
                signing.complete(vault.signingSettings);
              }
            }
            if (frame == 9) {
              version.complete(
                failRead
                    ? null
                    : {
                        'version': 1,
                        'name': '0.1.0',
                        'build': '20261204',
                        'supportedNetworkUpgrade': 'NU6.3, NU7',
                      },
              );
            }
            await tester.pump(const Duration(milliseconds: 16));
            expect(app.section, AppSection.home);
            expect(vaultControl(VaultSemanticIds.screenSettings), findsNothing);
          }
          if (failRead) {
            log.reply.completeError(const NativeFailure('vault_unavailable'));
          } else {
            log.reply.complete(const []);
          }
          await tester.pump();
          expect(app.section, AppSection.settings);
          await tester.pump();
          const ids = [
            VaultSemanticIds.settingsUnlockMethod,
            VaultSemanticIds.settingsSigning,
            VaultSemanticIds.settingsSecurityLog,
            VaultSemanticIds.settingsOfflineUpdate,
          ];
          final rects = [
            for (final id in ids) tester.getRect(vaultControl(id)),
          ];
          for (var frame = 0; frame < 94; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            for (final (i, id) in ids.indexed) {
              expect(tester.getRect(vaultControl(id)), rects[i]);
            }
          }
          final signingRow = vaultControl(VaultSemanticIds.settingsSigning);
          expect(
            find.descendant(
              of: signingRow,
              matching: find.text(
                failRead
                    ? ShellCopy.couldnTLoadTapToRetry
                    : 'PIN, then Face ID',
              ),
            ),
            findsOneWidget,
          );
          if (!failRead) {
            expect(find.text('v0.1.0'), findsOneWidget);
          }
          final about = vaultControl(VaultSemanticIds.settingsOfflineUpdate);
          await Scrollable.ensureVisible(tester.element(about), alignment: .5);
          await tester.pumpAndSettle();
          await tester.tap(about);
          await tester.pumpAndSettle();
          expect(
            vaultControl(VaultSemanticIds.screenOfflineUpdate),
            findsOneWidget,
          );
          await tester.tap(vaultControl(VaultSemanticIds.actionBack));
          await tester.pump();
          final returned = [
            for (final id in ids) tester.getRect(vaultControl(id)),
          ];
          for (var frame = 0; frame < 94; frame++) {
            await tester.pump(const Duration(milliseconds: 16));
            for (final (i, id) in ids.indexed) {
              expect(tester.getRect(vaultControl(id)), returned[i]);
            }
          }
          if (failRead) {
            vault.onReadUnlockSettings = () async => vault.unlockSettings;
            vault.onReadSigningSettings = () async => vault.signingSettings;
            final unlockRow = vaultControl(
              VaultSemanticIds.settingsUnlockMethod,
            );
            await Scrollable.ensureVisible(
              tester.element(unlockRow),
              alignment: .5,
            );
            await tester.pumpAndSettle();
            await tester.tap(unlockRow);
            await tester.pumpAndSettle();
            await tester.tap(vaultControl(VaultSemanticIds.actionBack));
            await tester.pumpAndSettle();
            await Scrollable.ensureVisible(
              tester.element(about),
              alignment: .5,
            );
            await tester.pumpAndSettle();
            await tester.tap(about);
            await tester.pumpAndSettle();
            await tester.tap(vaultControl(VaultSemanticIds.actionBack));
            await tester.pumpAndSettle();
            expect(
              find.descendant(
                of: signingRow,
                matching: find.text('PIN, then Face ID'),
              ),
              findsOneWidget,
            );
          }
          app.onLifecycle(AppLifecycleState.paused);
          expect(tester.takeException(), isNull);
        },
      );
    }
  }

  for (final interruption in ['cap', 'background', 'home']) {
    testWidgets(
      'Settings metadata wait is bounded and current: $interruption',
      (tester) async {
        final pending = Completer<VaultSigningSettings>();
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        );
        vault.onReadSigningSettings = () => pending.future;
        await _mount(
          tester,
          (
            name: 'metadata-bound',
            size: const Size(375, 852),
            textScale: 1,
            brightness: Brightness.light,
          ),
          vault: vault,
          openSettings: false,
        );
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        await tester.tap(vaultControl(VaultSemanticIds.settingsEntry));
        await tester.pump(const Duration(milliseconds: 299));
        expect(app.section, AppSection.home);
        if (interruption == 'background') {
          app.onLifecycle(AppLifecycleState.paused);
        }
        if (interruption == 'home') app.selectSection(AppSection.home);
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump();
        expect(
          app.section,
          interruption == 'cap' ? AppSection.settings : AppSection.home,
        );
        pending.complete(vault.signingSettings);
        await tester.pumpAndSettle();
        expect(
          app.section,
          interruption == 'cap' ? AppSection.settings : AppSection.home,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final (airplane, summary, heading) in [
    (ConnectionSetting.unknown, 'Check manually', 'Check this phone'),
    (ConnectionSetting.on, 'Offline', 'Connection settings checked'),
    (ConnectionSetting.off, 'Online', 'This phone is not offline'),
  ]) {
    testWidgets('Android offline summary matches airplane mode $airplane', (
      tester,
    ) async {
      final service = ConnectionFake()
        ..support = ConnectionSupport.observed
        ..result = ConnectionObservation(
          support: ConnectionSupport.observed,
          airplaneMode: airplane,
          wifi: ConnectionSetting.off,
          bluetooth: ConnectionSetting.off,
          locationServices: ConnectionSetting.off,
          usbDebugging: UsbDebuggingSetting.unknown,
        );
      final connections = ConnectionStateController(service)
        ..onLifecycle(AppLifecycleState.resumed);
      addTearDown(connections.dispose);
      await connections.refresh();
      await _mount(
        tester,
        captureViewports[1],
        connections: connections,
        platform: TargetPlatform.android,
      );
      final row = vaultControl(VaultSemanticIds.settingsProtection);
      await Scrollable.ensureVisible(tester.element(row), alignment: .5);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: row, matching: find.text(summary)),
        findsOneWidget,
      );
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.text(heading), findsOneWidget);
    });
  }

  for (final partial in [false, true]) {
    testWidgets(
      'manual Settings and Offline preserve the designed family: partial=$partial',
      (tester) async {
        final service = ConnectionFake()
          ..support = partial
              ? ConnectionSupport.observed
              : ConnectionSupport.iosPath
          ..result = partial
              ? const ConnectionObservation(
                  support: ConnectionSupport.observed,
                  airplaneMode: ConnectionSetting.unknown,
                  wifi: ConnectionSetting.on,
                  bluetooth: ConnectionSetting.unknown,
                  locationServices: ConnectionSetting.off,
                  usbDebugging: UsbDebuggingSetting.unknown,
                )
              : const ConnectionObservation.unknown(ConnectionSupport.iosPath);
        final connections = ConnectionStateController(service)
          ..onLifecycle(AppLifecycleState.resumed);
        addTearDown(connections.dispose);
        await connections.refresh();
        await _mount(
          tester,
          remainingScreenViewports.firstWhere((v) => v.name == '320-200-light'),
          connections: connections,
          platform: partial ? TargetPlatform.android : TargetPlatform.iOS,
        );
        final profile = vaultControl(VaultSemanticIds.settingsName);
        expect(
          find.descendant(of: profile, matching: find.text('ABCD EF01')),
          findsOneWidget,
        );
        expect(
          tester.widget<Semantics>(profile).properties.label,
          contains('Name and picture'),
        );
        expect(find.text('Add another vault'), findsOneWidget);
        expect(find.text('Lock Vizor Vault'), findsOneWidget);
        final app = tester
            .widget<ProductShell>(find.byType(ProductShell))
            .controller;
        final offline = vaultControl(VaultSemanticIds.settingsProtection);
        expect(
          find.descendant(
            of: offline,
            matching: find.text(partial ? 'Online' : 'Check manually'),
          ),
          findsOneWidget,
        );
        final label = tester.widget<Text>(
          find.descendant(of: offline, matching: find.text('Offline check')),
        );
        expect(
          label.style!.fontSize,
          tester.element(offline).type.callout.fontSize,
        );
        final blocked = app.homeConnectionBlocked;
        await Scrollable.ensureVisible(tester.element(offline), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(offline);
        await tester.pumpAndSettle();
        expect(find.text('Check manually'), findsNothing);
        expect(
          find.text('Vizor Vault checks'),
          partial ? findsOneWidget : findsNothing,
        );
        expect(
          tester
              .widgetList<StatusRow>(find.byType(StatusRow))
              .map((row) => (row.label, row.value)),
          partial
              ? equals([('Wi-Fi', 'On'), ('Location Services', 'Off')])
              : isEmpty,
        );
        if (partial) {
          expect(
            tester
                .widget<ConnectionSignalPanel>(
                  find.byType(ConnectionSignalPanel),
                )
                .signal,
            ConnectionSignal.active,
          );
        } else {
          expect(find.byType(ConnectionSignalPanel), findsNothing);
          expect(
            tester.getSize(
              find.byKey(const ValueKey('offline-check-manual-mark')),
            ),
            const Size.square(48),
          );
        }
        final rows = tester
            .widgetList<ConfirmRow>(find.byType(ConfirmRow))
            .toList();
        expect(
          rows.map((row) => row.label),
          partial
              ? ['Turn on Airplane Mode', 'Turn off Bluetooth']
              : [
                  'Check network connection',
                  'Turn on Airplane Mode',
                  'Turn off Wi-Fi',
                  'Turn off Bluetooth',
                  'Turn off Location Services',
                ],
        );
        for (final row in rows) {
          final control = find.widgetWithText(ConfirmRow, row.label);
          await tester.ensureVisible(control);
          await tester.pumpAndSettle();
          await tester.tap(control);
          await tester.pumpAndSettle();
          expect(tester.widget<ConfirmRow>(control).checked, isTrue);
        }
        expect(connections.observation.airplaneMode, ConnectionSetting.unknown);
        expect(app.homeConnectionBlocked, blocked);
        expect(app.ignoredOfflineRisk, isFalse);
        expect(
          find.text(partial ? 'This phone is not offline' : 'Check this phone'),
          findsOneWidget,
        );
        await tester.tap(find.text('Done'));
        await tester.pumpAndSettle();
        expect(app.homeConnectionBlocked, blocked);
        expect(app.ignoredOfflineRisk, isFalse);
        expect(service.opens, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final legacy in [false, true]) {
    for (final direction in TextDirection.values) {
      testWidgets(
        '375pt Settings keeps values and controls at the directional end: $direction legacy=$legacy',
        (tester) async {
          final connections = ConnectionStateController(ConnectionFake())
            ..onLifecycle(AppLifecycleState.resumed);
          addTearDown(connections.dispose);
          await connections.refresh();
          await _mount(
            tester,
            (
              name: '375-ios',
              size: const Size(375, 812),
              textScale: 1.0,
              brightness: Brightness.light,
            ),
            connections: connections,
            platform: TargetPlatform.iOS,
            direction: direction,
            fail: legacy,
          );
          for (final (id, label, value) in [
            (VaultSemanticIds.settingsUnlockMethod, 'Unlock method', 'PIN'),
            (
              VaultSemanticIds.settingsProtection,
              'Offline check',
              'Check manually',
            ),
          ]) {
            final row = vaultControl(id);
            await tester.ensureVisible(row);
            await tester.pumpAndSettle();
            final bounds = tester.getRect(row);
            final title = tester.getRect(
              find.descendant(of: row, matching: find.text(label)),
            );
            if (id == VaultSemanticIds.settingsUnlockMethod) {
              expect(
                find.descendant(of: row, matching: find.text(value)),
                findsOneWidget,
              );
              expect(
                find.descendant(
                  of: row,
                  matching: find.byIcon(VaultIcons.chevronRight),
                ),
                findsOneWidget,
              );
              continue;
            }
            final fact = tester.getRect(
              find.descendant(of: row, matching: find.text(value)),
            );
            final chevron = tester.getRect(
              find.descendant(
                of: row,
                matching: find.byIcon(VaultIcons.chevronRight),
              ),
            );
            final titleParagraph = tester.renderObject<RenderParagraph>(
              find.descendant(of: row, matching: find.text(label)),
            );
            final factParagraph = tester.renderObject<RenderParagraph>(
              find.descendant(of: row, matching: find.text(value)),
            );
            final minLabel = id == VaultSemanticIds.settingsUnlockMethod
                ? titleParagraph.getMaxIntrinsicWidth(double.infinity)
                : titleParagraph.getMinIntrinsicWidth(double.infinity);
            final naturalValue = factParagraph
                .getMaxIntrinsicWidth(double.infinity)
                .clamp(0.0, 132.0);
            final available = direction == TextDirection.ltr
                ? chevron.left - 6 - title.left
                : title.right - chevron.right - 6;
            if (fact.top >= title.bottom + 7.9) {
              expect(minLabel + 12 + naturalValue, greaterThan(available));
            } else {
              expect(title.center.dy, closeTo(fact.center.dy, 1));
              expect(
                direction == TextDirection.ltr ? fact.right : fact.left,
                closeTo(
                  direction == TextDirection.ltr
                      ? chevron.left - 6
                      : chevron.right + 6,
                  .01,
                ),
              );
            }
            expect(
              direction == TextDirection.ltr ? chevron.right : chevron.left,
              closeTo(
                direction == TextDirection.ltr
                    ? bounds.right - 18
                    : bounds.left + 18,
                .01,
              ),
            );
          }
          final testnet = vaultControl(VaultSemanticIds.settingsTestnet);
          await tester.ensureVisible(testnet);
          await tester.pumpAndSettle();
          final toggle = tester.getRect(
            find.descendant(of: testnet, matching: find.byType(Switch)),
          );
          final row = tester.getRect(testnet);
          if (direction == TextDirection.ltr) {
            expect(toggle.right, greaterThan(row.right - 30));
          } else {
            expect(toggle.left, lessThan(row.left + 30));
          }
          expect(tester.takeException(), isNull);
        },
      );
    }
  }
  for (final viewport in [
    ...remainingScreenViewports.where(
      (v) => v.name == '393-light' || v.name == '320-200-dark',
    ),
    (
      name: '375-ios',
      size: const Size(375, 812),
      textScale: 1.0,
      brightness: Brightness.light,
    ),
  ]) {
    testWidgets(
      'unlock loading and read failure preserve quiet metadata rows ${viewport.name}',
      (tester) async {
        final vault = MemoryVaultService(
          state: VaultState.locked,
          profile: 'android-strongbox',
        );
        final read = Completer<VaultUnlockSettings>();
        vault.onReadUnlockSettings = () => read.future;
        var mutations = 0;
        vault.onChangePasscode = (_) async {
          mutations++;
          return PasscodeChangeOutcome.changed;
        };
        vault.onConfigureBiometrics = () async {
          mutations++;
        };
        await _mount(
          tester,
          viewport,
          vault: vault,
          platform: viewport.name == '375-ios' ? TargetPlatform.iOS : null,
        );
        final unlock = vaultControl(VaultSemanticIds.settingsUnlockMethod);
        await Scrollable.ensureVisible(tester.element(unlock), alignment: .5);
        await tester.pumpAndSettle();
        await tester.tap(unlock);
        await tester.pumpAndSettle();
        final credential = vaultControl(
          VaultSemanticIds.settingsChangePasscode,
        );
        final biometric = vaultControl(VaultSemanticIds.settingsBiometrics);
        void expectUnknownCredential() {
          expect(
            find.descendant(
              of: credential,
              matching: find.text(ShellCopy.changePasscode),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: credential,
              matching: find.byIcon(VaultIcons.lock),
            ),
            findsOneWidget,
          );
          expect(
            find.descendant(
              of: credential,
              matching: find.byIcon(VaultIcons.chevronRight),
            ),
            findsNothing,
          );
          expect(
            tester.widget<Semantics>(credential).properties.enabled,
            isFalse,
          );
          final text = tester.widget<Text>(
            find.descendant(
              of: credential,
              matching: find.text(ShellCopy.changePasscode),
            ),
          );
          expect(
            text.style!.color,
            tester.element(credential).colors.inkSecondary,
          );
          expect(
            text.style!.fontSize,
            tester.element(credential).type.callout.fontSize,
          );
        }

        expectUnknownCredential();
        expect(
          find.descendant(
            of: biometric,
            matching: find.text(ShellCopy.loading),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: biometric,
            matching: find.byIcon(VaultIcons.chevronRight),
          ),
          findsNothing,
        );
        read.completeError(const NativeFailure('vault_unavailable'));
        await tester.pumpAndSettle();
        expectUnknownCredential();
        expect(
          find.descendant(
            of: biometric,
            matching: find.text(ShellCopy.couldnTLoadTapToRetry),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: biometric,
            matching: find.byIcon(VaultIcons.chevronRight),
          ),
          findsOneWidget,
        );
        final retry = Completer<VaultUnlockSettings>();
        vault.onReadUnlockSettings = () => retry.future;
        final reads = vault.unlockSettingsReads;
        await tester.ensureVisible(biometric);
        await tester.tap(biometric);
        await tester.pumpAndSettle();
        expect(vault.unlockSettingsReads, reads + 1);
        expect(
          find.descendant(
            of: biometric,
            matching: find.text(ShellCopy.loading),
          ),
          findsOneWidget,
        );
        expect(
          find.descendant(
            of: biometric,
            matching: find.byIcon(VaultIcons.chevronRight),
          ),
          findsNothing,
        );
        expect(tester.widget<Semantics>(biometric).properties.enabled, isFalse);
        retry.complete(vault.unlockSettings);
        await tester.pumpAndSettle();
        final bounds = tester.getRect(credential);
        final chevron = tester.getRect(
          find.descendant(
            of: credential,
            matching: find.byIcon(VaultIcons.chevronRight),
          ),
        );
        expect(chevron.right, closeTo(bounds.right - 18, .01));
        expect(tester.widget<Semantics>(credential).properties.enabled, isTrue);
        expect(mutations, 0);
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('enlarged passphrase label keeps complete words', (tester) async {
    final connections = ConnectionStateController(ConnectionFake())
      ..onLifecycle(AppLifecycleState.resumed);
    addTearDown(connections.dispose);
    await connections.refresh();
    await _mount(
      tester,
      captureViewports.firstWhere((v) => v.name == '320-200-light'),
      connections: connections,
      platform: TargetPlatform.android,
    );
    final phrase = tester.renderObject<RenderParagraph>(
      find.text('Passphrase account'),
    );
    const phraseLabel = 'Passphrase account';
    final phraseStart = phraseLabel.indexOf('Passphrase');
    expect(
      phrase.getBoxesForSelection(
        TextSelection(
          baseOffset: phraseStart,
          extentOffset: phraseStart + "passphrase".length,
        ),
      ),
      hasLength(1),
    );
    expect(tester.takeException(), isNull);
  });

  test(
    'Settings value, description and destructive role pairs meet 4.5 to 1',
    () {
      double ratio(Color ink, Color ground) {
        final a = ink.computeLuminance(), b = ground.computeLuminance();
        return ((a > b ? a : b) + .05) / ((a < b ? a : b) + .05);
      }

      for (final brightness in Brightness.values) {
        final theme = buildAppTheme(brightness);
        final dark = brightness == Brightness.dark;
        for (final ink in [
          theme.colorScheme.onSurface,
          dark ? VaultColors.dark.inkSecondary : VaultColors.light.inkSecondary,
          dark ? VaultColors.dark.dangerInk : VaultColors.light.dangerInk,
        ]) {
          expect(
            ratio(ink, theme.colorScheme.surface),
            greaterThanOrEqualTo(4.5),
          );
        }
      }
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'pressed Settings danger and Offline text remain readable $brightness',
      (tester) async {
        final connections = ConnectionStateController(ConnectionFake());
        addTearDown(connections.dispose);
        connections.onLifecycle(AppLifecycleState.resumed);
        await connections.refresh();
        final viewport = remainingScreenViewports.firstWhere(
          (v) => v.name == '393-${brightness.name}',
        );
        final boundary = await _mount(
          tester,
          viewport,
          connections: connections,
        );
        for (final (label, id, value) in [
          ('Offline check', VaultSemanticIds.settingsProtection, 'Offline'),
          (
            'Remove this vault',
            VaultSemanticIds.retirementEntry,
            'Remove this vault',
          ),
        ]) {
          await _show(tester, label);
          final control = vaultControl(id);
          final finger = await tester.startGesture(tester.getCenter(control));
          await tester.pump();
          for (final elapsed in [
            Duration.zero,
            const Duration(milliseconds: 120),
          ]) {
            await tester.pump(elapsed);
            final text = tester.widget<Text>(
              find.descendant(of: control, matching: find.text(value)),
            );
            final colors = tester.element(control).colors;
            final bg = elapsed == Duration.zero
                ? colors.surface
                : colors.surfaceSunken;
            final a = text.style!.color!.computeLuminance(),
                b = bg.computeLuminance();
            expect(
              ((a > b ? a : b) + .05) / ((a < b ? a : b) + .05),
              greaterThanOrEqualTo(4.5),
            );
          }
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario:
                'foundation-settings-${id == VaultSemanticIds.retirementEntry ? 'remove' : 'offline'}-pressed',
            viewport: viewport,
            primaryControls: const [],
          );
          await finger.cancel();
          await tester.pumpAndSettle();
          expect(find.text('Settings'), findsOneWidget);
        }
      },
    );
  }

  testWidgets(
    'Settings groups and rows follow the prototype order, role and glyph',
    (tester) async {
      final connections = ConnectionStateController(ConnectionFake())
        ..onLifecycle(AppLifecycleState.resumed);
      addTearDown(connections.dispose);
      await connections.refresh();
      await _mount(
        tester,
        captureViewports[1],
        connections: connections,
        platform: TargetPlatform.android,
      );
      final profile = vaultControl(VaultSemanticIds.settingsName);
      expect(profile, findsOneWidget);
      for (final retired in ['Account', 'Appearance', 'Protection']) {
        expect(find.text(retired), findsNothing);
      }
      double previousBottom = tester.getRect(profile).bottom;
      for (final entry in _groups.entries) {
        final section = _section(entry.key);
        final plate = find.descendant(
          of: section,
          matching: find.byType(ClipRSuperellipse),
        );
        expect(plate, findsOneWidget);
        final heading = find.text(entry.key);
        expect(
          tester.getRect(heading).top,
          greaterThanOrEqualTo(previousBottom),
        );
        expect(
          tester.getRect(plate).top,
          greaterThan(tester.getRect(heading).bottom),
        );
        expect(
          tester.widget<ClipRSuperellipse>(plate).clipBehavior,
          Clip.antiAlias,
        );
        var bottom = tester.getTopLeft(plate).dy;
        for (final (label, id, glyph) in entry.value) {
          final control = find.descendant(
            of: plate,
            matching: vaultControl(id),
          );
          expect(control, findsOneWidget);
          expect(
            find.descendant(of: control, matching: find.text(label)),
            findsOneWidget,
          );
          final rowLabel = find.descendant(
            of: control,
            matching: find.text(label),
          );
          expect(
            tester.widget<Text>(rowLabel).style!.fontSize,
            tester.element(rowLabel).type.callout.fontSize,
          );
          expect(tester.getTopLeft(control).dy, greaterThanOrEqualTo(bottom));
          bottom = tester.getBottomLeft(control).dy;
          if (glyph != null) {
            expect(
              find.descendant(of: control, matching: find.byIcon(glyph)),
              findsOneWidget,
            );
          }
        }
        previousBottom = tester.getBottomLeft(plate).dy;
        expect(
          tester.widget<Text>(heading).style!.fontSize,
          tester.element(heading).type.callout.fontSize,
        );
        expect(
          find.ancestor(
            of: heading,
            matching: find.byWidgetPredicate(
              (widget) =>
                  widget is Semantics && widget.properties.header == true,
            ),
          ),
          findsOneWidget,
        );
      }
      await _show(tester, 'Remove this vault');
      final remove = vaultControl(VaultSemanticIds.retirementEntry);
      expect(
        find.descendant(of: remove, matching: find.byIcon(VaultIcons.delete)),
        findsOneWidget,
      );
      final label = tester.widget<Text>(
        find.descendant(of: remove, matching: find.text('Remove this vault')),
      );
      expect(label.style!.color, tester.element(remove).colors.danger);
      expect(remove.hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets(
    'manual Settings summary keeps the designed family and unknown observations',
    (tester) async {
      const observation = ConnectionObservation(
        support: ConnectionSupport.observed,
        airplaneMode: ConnectionSetting.unknown,
        wifi: ConnectionSetting.unknown,
        bluetooth: ConnectionSetting.unknown,
        locationServices: ConnectionSetting.unknown,
        usbDebugging: UsbDebuggingSetting.unknown,
      );
      final connections = ConnectionStateController(
        ConnectionFake()..result = observation,
      )..onLifecycle(AppLifecycleState.resumed);
      addTearDown(connections.dispose);
      await connections.refresh();
      await _mount(
        tester,
        captureViewports[1],
        connections: connections,
        platform: TargetPlatform.android,
      );
      expect(find.text('Add more vaults'), findsNothing);
      expect(find.text('Add another vault'), findsOneWidget);
      expect(find.text('Lock Vizor Vault'), findsOneWidget);
      final label = find.text('Passphrase account');
      expect(
        tester.widget<Text>(label).style!.fontSize,
        tester.element(label).type.callout.fontSize,
      );
      final offline = vaultControl(VaultSemanticIds.settingsProtection);
      await Scrollable.ensureVisible(tester.element(offline), alignment: .5);
      await tester.pumpAndSettle();
      expect(
        find.descendant(of: offline, matching: find.text('Check manually')),
        findsOneWidget,
      );
      expect(
        find.descendant(of: offline, matching: find.text('Offline')),
        findsNothing,
      );
      expect(
        find.descendant(of: offline, matching: find.text('Online')),
        findsNothing,
      );
      expect(connections.observation.airplaneMode, ConnectionSetting.unknown);
      expect(connections.observation.wifi, ConnectionSetting.unknown);
      expect(connections.observation.bluetooth, ConnectionSetting.unknown);
      expect(
        connections.observation.locationServices,
        ConnectionSetting.unknown,
      );
      expect(tester.takeException(), isNull);
    },
  );

  for (final brightness in Brightness.values) {
    testWidgets(
      'Settings value wraps below its label in primary ink $brightness',
      (tester) async {
        configureCaptureViewport(tester, (
          name: 'row',
          size: const Size(320, 740),
          textScale: 2,
          brightness: brightness,
        ));
        final theme = buildAppTheme(brightness);
        await tester.pumpWidget(
          MaterialApp(
            theme: theme,
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(36),
                child: VaultListRow(
                  settingsStyle: true,
                  label: 'Supported network upgrade',
                  value: 'NU6.3, NU7',
                  leading: const VaultIcon(VaultGlyph.retry),
                  showChevron: true,
                ),
              ),
            ),
          ),
        );
        final label = tester.getRect(find.text('Supported network upgrade'));
        final value = tester.getRect(find.text('NU6.3, NU7'));
        expect(value.top, greaterThanOrEqualTo(label.bottom));
        expect(value.left, closeTo(label.left, .01));
        for (final text in ['Supported network upgrade', 'NU6.3, NU7']) {
          final widget = tester.widget<Text>(find.text(text));
          expect(widget.style!.color, theme.colorScheme.onSurface);
          expect(widget.style!.fontSize, 16);
          expect(widget.style!.fontWeight, FontWeight.w500);
          expect(widget.maxLines, isNull);
          expect(widget.overflow, isNull);
        }
        expect(
          tester.getSize(find.byType(VaultIcon).first),
          const Size.square(20),
        );
        final chevron = tester.widget<VaultIcon>(find.byType(VaultIcon).last);
        expect(chevron.glyph, VaultGlyph.chevronForward);
        expect(chevron.size, 20);
        expect(tester.takeException(), isNull);
      },
    );
  }

  for (final (size, scale, name) in [
    (const Size(393, 852), 1.0, '393'),
    (const Size(375, 812), 1.05, '375-105'),
    (const Size(320, 740), 2.0, '320-200'),
  ]) {
    for (final brightness in Brightness.values) {
      final viewport = (
        name: '$name-${brightness.name}',
        size: size,
        textScale: scale,
        brightness: brightness,
      );
      testWidgets(
        'Settings combined profile routes and cancel ${viewport.name}',
        (tester) async {
          final boundary = await _mount(tester, viewport);
          Future<void> capture(String position) => captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'settings-profile-$position',
            viewport: viewport,
            primaryControls: const [],
            evidence: {'fixture': 'public synthetic presentation'},
          );
          final profile = vaultControl(VaultSemanticIds.settingsName);
          final input = vaultControl(VaultSemanticIds.settingsNameInput);
          final picture = vaultControl(
            VaultSemanticIds.settingsProfileImageOption('01'),
          );
          await tester.ensureVisible(profile);
          await tester.tap(profile);
          await tester.pumpAndSettle();
          expect(input, findsOneWidget);
          await capture('name');
          await tester.tap(vaultControl(VaultSemanticIds.actionBack));
          await tester.pumpAndSettle();
          expect(input, findsNothing);
          await tester.tap(profile);
          await tester.pumpAndSettle();
          await tester.ensureVisible(picture);
          expect(picture.hitTestable(), findsOneWidget);
          expect(
            vaultControl(VaultSemanticIds.settingsNameSave),
            findsOneWidget,
          );
          await capture('photo');
          await tester.tap(vaultControl(VaultSemanticIds.actionBack));
          await tester.pumpAndSettle();
          expect(picture, findsNothing);
          expect(profile.hitTestable(), findsOneWidget);
        },
      );
      for (final state in ['normal', 'unchecked', 'passphrase']) {
        testWidgets('Settings cards $state ${viewport.name}', (tester) async {
          final boundary = await _mount(
            tester,
            viewport,
            fail: state == 'unchecked',
            hidden: state == 'passphrase',
          );
          Future<void> capture(String position) => captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'settings-$state-$position',
            viewport: viewport,
            primaryControls: const ['Settings'],
            evidence: {'fixture': 'public synthetic presentation'},
          );
          await capture('top');
          for (final title
              in state == 'passphrase'
                  ? ['Vault']
                  : ['Security', 'Experimental']) {
            await _show(tester, title);
            await capture(title.toLowerCase());
            if (title == 'Experimental') {
              expect(
                vaultControl(VaultSemanticIds.settingsTestnet),
                findsOneWidget,
              );
              expect(
                vaultControl(
                  VaultSemanticIds.settingsOneTimeAddressVerification,
                ),
                findsNothing,
              );
              expect(find.text('Check setting again'), findsNothing);
            }
            if (state == 'passphrase') {
              final passphrase = vaultControl(VaultSemanticIds.passphraseEntry);
              await Scrollable.ensureVisible(
                tester.element(passphrase),
                alignment: .5,
              );
              await tester.pumpAndSettle();
              expect(
                find.text('Passphrase account').hitTestable(),
                findsOneWidget,
              );
              expect(find.text('Close now'), findsNothing);
            }
          }
          await _show(
            tester,
            state == 'passphrase' ? 'About' : 'Remove this vault',
          );
          final position = tester
              .state<ScrollableState>(find.byType(Scrollable).first)
              .position;
          position.jumpTo(position.maxScrollExtent);
          await tester.pumpAndSettle();
          await capture('bottom');
        });
      }
    }
  }
}
