import 'support/wallet_display_lookup_fake.dart';

import 'package:flutter/services.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';

import 'dart:async';
import 'dart:ui' as ui;
import 'dart:ui' show Tristate;

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/features/settings/screens/settings_screen.dart';
import 'package:vizor_vault/features/settings/screens/security_log_screen.dart';
import 'package:vizor_vault/features/settings/native/security_log_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/visual_capture_helpers.dart';
import 'support/vault_semantic_finders.dart';
import 'security_log_test.dart' show RecordingSecurityLog;

class _ReadTrackingSecurityLog extends RecordingSecurityLog {
  final reads = <String>[];

  @override
  Future<List<SecurityLogEvent>> read(String session) {
    reads.add(session);
    return super.read(session);
  }
}

void main() {
  MemoryVaultService? displayVault;
  setUpAll(loadCaptureFonts);
  setUp(() {
    displayVault = null;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformCapabilityClient.channel, (
          call,
        ) async {
          if (call.method == 'walletSelectionSession') {
            return {'version': 1, 'session': WalletSelectionController.latest};
          }
          if (call.method == 'selectedWalletDisplayIdentity') {
            final hidden =
                displayVault!.sessions.current?.context.kind ==
                WalletContextKind.passphrase;
            return DisplayProjectionFixture(
              shortId: 'ABCD EF01',
              avatar: 2,
              name: hidden ? 'Valiant Pioneer' : 'Moonlit Envoy',
            ).wire;
          }
          throw MissingPluginException(call.method);
        });
  });
  tearDown(
    () => TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformCapabilityClient.channel, null),
  );
  WalletSelectionController.observe('0100000000000000');
  Future<AppController> opened({
    required RecordingSecurityLog log,
    bool hidden = false,
    MemoryVaultService? vault,
  }) async {
    final signer = VaultController(CustodyObservationNative());
    vault ??= MemoryVaultService(
      state: VaultState.locked,
      profile: 'android-strongbox',
    );
    displayVault = vault;
    final app = AppController(
      signer,
      vaultService: vault,
      // Hidden selection uses the same native owner as the vault fixture.
      passphraseService: PassphraseFake(sessions: vault.sessions)
        ..selected = hidden
            ? WalletContextKind.passphrase
            : WalletContextKind.base,
      securityLogService: log,
    );
    addTearDown(() {
      app.dispose();
      signer.dispose();
    });
    await app.refreshInventory();
    expect(app.hasPassphraseWallet, hidden);
    app.selectSection(AppSection.settings);
    return app;
  }

  Future<void> mount(
    WidgetTester tester,
    Widget page, {
    bool pending = false,
  }) async {
    await tester.pumpWidget(
      MaterialApp(theme: buildAppTheme(Brightness.light), home: page),
    );
    if (pending) {
      await tester.pump(const Duration(milliseconds: 400));
    } else {
      await tester.pumpAndSettle();
    }
  }

  testWidgets(
    'split Security log scrolls in one pane and returns to Settings',
    (tester) async {
      configureCaptureViewport(tester, const (
        name: 'duo',
        size: Size(1114, 720),
        textScale: 1.0,
        brightness: Brightness.light,
      ), safeArea: true);
      tester.view.displayFeatures = const [
        ui.DisplayFeature(
          bounds: Rect.fromLTWH(540, 0, 34, 720),
          type: ui.DisplayFeatureType.hinge,
          state: ui.DisplayFeatureState.postureHalfOpened,
        ),
      ];
      addTearDown(tester.view.resetDisplayFeatures);
      final log = _ReadTrackingSecurityLog()
        ..events = List.generate(
          20,
          (index) =>
              SecurityLogEvent(SecurityEventKind.signed, 20000 - index, 1),
        );
      final app = await opened(log: log);
      await mount(tester, SettingsScreen(controller: app));
      final row = vaultControl(VaultSemanticIds.settingsSecurityLog);
      await tester.ensureVisible(row);
      await tester.pumpAndSettle();
      await tester.tap(row);
      await tester.pumpAndSettle();

      final entries = find.byType(SecurityLogEntry);
      final back = vaultControl(VaultSemanticIds.actionBack);
      final footer = find.text('Recent events for this vault.');
      expect(entries, findsNWidgets(20));
      expect(footer.hitTestable(), findsNothing);
      for (final target in [
        find.text('Security log'),
        back,
        entries.first,
        entries.last,
        footer,
      ]) {
        final rect = tester.getRect(target);
        expect(rect.left, greaterThanOrEqualTo(0));
        expect(rect.right, lessThanOrEqualTo(540));
      }
      final start = tester.getCenter(entries.at(4));
      for (var swipe = 0; swipe < 3; swipe++) {
        await tester.dragFrom(start, const Offset(0, -360));
        await tester.pumpAndSettle();
      }
      expect(footer.hitTestable(), findsOneWidget);
      expect(entries.first.hitTestable(), findsNothing);
      expect(log.reads, [app.securityLogSession]);
      await tester.tap(back);
      await tester.pumpAndSettle();
      expect(find.byType(SecurityLogScreen), findsNothing);
      expect(row.hitTestable(), findsOneWidget);
    },
  );

  testWidgets(
    'empty timeline and selected-vault log use the native list without a Settings count',
    (tester) async {
      final log = RecordingSecurityLog();
      final app = await opened(log: log);
      await mount(
        tester,
        SecurityLogScreen(
          controller: app,
          session: app.securityLogSession!,
          epoch: app.walletPresentationEpoch,
          client: log,
        ),
      );
      expect(
        tester.widget<Text>(find.text('Security log')).style!.fontSize,
        17,
      );
      expect(find.text('No events yet.'), findsOneWidget);
      expect(find.text('Recent events for this vault.'), findsOneWidget);
      expect(
        find.text('Local events only. No amounts or addresses stored.'),
        findsOneWidget,
      );
      log.events = [SecurityLogEvent(SecurityEventKind.signed, 20000, 1)];
      await mount(tester, SettingsScreen(controller: app));
      expect(find.text('1 event'), findsNothing);
      await tester.ensureVisible(find.text('Security log'));
      await tester.tap(find.text('Security log'));
      await tester.pumpAndSettle();
      expect(find.byType(SecurityLogEntry), findsOneWidget);
      expect(find.text('Signed request'), findsOneWidget);
      expect(find.text('Recent events for this vault.'), findsOneWidget);
    },
  );
  testWidgets(
    'twenty entries preserve native insertion order and render no private request data',
    (tester) async {
      final log = RecordingSecurityLog()
        ..events = List.generate(
          20,
          (i) => SecurityLogEvent(
            i == 0 ? SecurityEventKind.network : SecurityEventKind.signed,
            20000 - i,
            1,
          ),
        );
      final app = await opened(log: log);
      await mount(
        tester,
        SecurityLogScreen(
          controller: app,
          session: app.securityLogSession!,
          epoch: app.walletPresentationEpoch,
          client: log,
        ),
      );
      expect(find.byType(SecurityLogEntry), findsNWidgets(20));
      expect(
        tester
            .getRect(
              find.text('Local events only. No amounts or addresses stored.'),
            )
            .bottom,
        lessThan(tester.getRect(find.byType(SecurityLogEntry).first).top),
      );
      expect(
        tester.getRect(find.text('Recent events for this vault.')).top,
        greaterThan(tester.getRect(find.byType(SecurityLogEntry).last).bottom),
      );
      expect(
        tester
            .widgetList<SecurityLogEntry>(find.byType(SecurityLogEntry))
            .first
            .event
            .kind,
        SecurityEventKind.network,
      );
      expect(find.textContaining('ZEC'), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
  testWidgets(
    'passphrase-account rows are hidden when its context closes without Lock',
    (tester) async {
      final log = RecordingSecurityLog()
        ..events = [SecurityLogEvent(SecurityEventKind.signed, 20000, 1)];
      final signer = VaultController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      );
      final passphrase = PassphraseFake(sessions: vault.sessions)
        ..selected = WalletContextKind.passphrase;
      displayVault = vault;
      final app = AppController(
        signer,
        vaultService: vault,
        passphraseService: passphrase,
        securityLogService: log,
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      app.selectSection(AppSection.settings);
      expect(app.hasPassphraseWallet, isTrue);
      final session = app.securityLogSession!;
      final epoch = app.walletPresentationEpoch;
      await mount(
        tester,
        SecurityLogScreen(
          controller: app,
          session: session,
          epoch: epoch,
          client: log,
        ),
      );
      expect(find.byType(SecurityLogEntry), findsOneWidget);
      // Background closes the passphrase-account context; the standard selection survives the
      // auto-lock grace with the same session and presentation epoch.
      passphrase.selected = WalletContextKind.base;
      await tester.pumpAndSettle();
      expect(app.hasPassphraseWallet, isFalse);
      expect(app.securityLogSession, session);
      expect(app.walletPresentationEpoch, epoch);
      expect(find.byType(SecurityLogEntry), findsNothing);
      expect(find.text('Signed request'), findsNothing);
      // Reopening the passphrase-account vault is a new context: the old rows never return.
      passphrase.selected = WalletContextKind.passphrase;
      await tester.pumpAndSettle();
      expect(find.byType(SecurityLogEntry), findsNothing);
    },
  );
  testWidgets(
    'a log opened over Settings leaves when its vault context changes',
    (tester) async {
      final log = RecordingSecurityLog()
        ..events = [SecurityLogEvent(SecurityEventKind.signed, 20000, 1)];
      final signer = VaultController(CustodyObservationNative());
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      );
      final passphrase = PassphraseFake(sessions: vault.sessions)
        ..selected = WalletContextKind.passphrase;
      displayVault = vault;
      final app = AppController(
        signer,
        vaultService: vault,
        passphraseService: passphrase,
        securityLogService: log,
      );
      addTearDown(() {
        app.dispose();
        signer.dispose();
      });
      await app.refreshInventory();
      app.selectSection(AppSection.settings);
      expect(app.hasPassphraseWallet, isTrue);
      await mount(tester, SettingsScreen(controller: app));
      await tester.ensureVisible(find.text('Security log'));
      await tester.tap(find.text('Security log'));
      await tester.pumpAndSettle();
      expect(find.byType(SecurityLogScreen), findsOneWidget);
      passphrase.selected = WalletContextKind.base;
      await tester.pumpAndSettle();
      expect(find.byType(SecurityLogScreen), findsNothing);
      expect(find.byType(SettingsScreen), findsOneWidget);
    },
  );
  testWidgets('a brief inactive state keeps the rows of the same open vault', (
    tester,
  ) async {
    final log = _ReadTrackingSecurityLog()
      ..events = [SecurityLogEvent(SecurityEventKind.signed, 20000, 1)];
    final app = await opened(log: log);
    await mount(
      tester,
      SecurityLogScreen(
        controller: app,
        session: app.securityLogSession!,
        epoch: app.walletPresentationEpoch,
        client: log,
      ),
    );
    expect(find.byType(SecurityLogEntry), findsOneWidget);
    // Control Center, a system dialog or the app-switch gesture.
    app.setActive(false);
    await tester.pump();
    expect(find.byType(SecurityLogEntry), findsNothing);
    app.setActive(true);
    await tester.pumpAndSettle();
    expect(find.byType(SecurityLogEntry), findsOneWidget);
    expect(find.text('Signed request'), findsOneWidget);
  });
  for (final failed in [false, true]) {
    testWidgets(
      'an initial read completed while inactive retries on return (failed: $failed)',
      (tester) async {
        final pending = Completer<List<SecurityLogEvent>>();
        final log = _ReadTrackingSecurityLog()..pendingRead = pending;
        final app = await opened(log: log);
        await mount(
          tester,
          SecurityLogScreen(
            controller: app,
            session: app.securityLogSession!,
            epoch: app.walletPresentationEpoch,
            client: log,
          ),
          pending: true,
        );
        expect(find.text('Loading events…'), findsOneWidget);
        app.setActive(false);
        await tester.pump();
        log.pendingRead = null;
        log.events = [SecurityLogEvent(SecurityEventKind.signed, 20000, 1)];
        if (failed) {
          pending.completeError(const NativeFailure('vault_inactive'));
        } else {
          pending.complete(log.events);
        }
        await tester.pump();
        app.setActive(true);
        await tester.pumpAndSettle();
        expect(log.reads, hasLength(2));
        expect(find.text('Loading events…'), findsNothing);
        expect(find.text('Signed request'), findsOneWidget);
      },
    );
  }

  testWidgets(
    'returning while the original read is pending does not overlap reads',
    (tester) async {
      final pending = Completer<List<SecurityLogEvent>>();
      final log = _ReadTrackingSecurityLog()..pendingRead = pending;
      final app = await opened(log: log);
      await mount(
        tester,
        SecurityLogScreen(
          controller: app,
          session: app.securityLogSession!,
          epoch: app.walletPresentationEpoch,
          client: log,
        ),
        pending: true,
      );
      app.setActive(false);
      await tester.pump();
      app.setActive(true);
      await tester.pump();
      expect(log.reads, hasLength(1));
      pending.complete([SecurityLogEvent(SecurityEventKind.signed, 20000, 1)]);
      await tester.pumpAndSettle();
      expect(find.text('Signed request'), findsOneWidget);
      expect(log.reads, hasLength(1));
    },
  );

  testWidgets('lock hides a loaded log and rejects late reads', (tester) async {
    final log = RecordingSecurityLog()
      ..pendingRead = Completer<List<SecurityLogEvent>>();
    final app = await opened(log: log);
    await mount(
      tester,
      SecurityLogScreen(
        controller: app,
        session: app.securityLogSession!,
        epoch: app.walletPresentationEpoch,
        client: log,
      ),
      pending: true,
    );
    app.onLifecycle(AppLifecycleState.paused);
    await tester.pump();
    log.pendingRead!.complete([
      SecurityLogEvent(SecurityEventKind.signed, 20000, 1),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Signed request'), findsNothing);
    expect(find.text('Security log'), findsNothing);
  });
  testWidgets(
    'passphrase-account Settings opens the same Security log screen with its own events',
    (tester) async {
      final log = _ReadTrackingSecurityLog()
        ..events = [SecurityLogEvent(SecurityEventKind.signed, 20000, 1)];
      final app = await opened(log: log, hidden: true);
      expect(app.hasPassphraseWallet, isTrue);
      expect(app.walletDisplayIdentity?.name, 'Valiant Pioneer');
      expect(app.securityLogSession, isNotNull);
      await mount(tester, SettingsScreen(controller: app));
      final semantics = tester.ensureSemantics();
      try {
        final row = vaultControl(VaultSemanticIds.settingsSecurityLog);
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        expect(
          tester.getSemantics(row).getSemanticsData().flagsCollection.isEnabled,
          Tristate.isTrue,
        );
        expect(log.reads, isEmpty);
        expect(tester.getSemantics(row).getSemanticsData().value, isEmpty);
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(find.text('Not available in this vault'), findsNothing);
        expect(find.byType(SecurityLogScreen), findsOneWidget);
        expect(log.reads, [app.securityLogSession]);
        expect(find.text('Signed request'), findsOneWidget);
        expect(find.text('Recent events for this vault.'), findsOneWidget);
      } finally {
        semantics.dispose();
      }
    },
  );
  testWidgets('rows show the date only, with a count from two', (tester) async {
    final now = DateTime.now();
    final today =
        DateTime.utc(now.year, now.month, now.day).millisecondsSinceEpoch ~/
        Duration.millisecondsPerDay;
    final log = RecordingSecurityLog()
      ..events = [
        SecurityLogEvent(SecurityEventKind.failedUnlock, today, 255),
        SecurityLogEvent(SecurityEventKind.network, today, 254),
        SecurityLogEvent(SecurityEventKind.signed, today - 1, 2),
        SecurityLogEvent(SecurityEventKind.phraseViewed, 20000, 1),
      ];
    final app = await opened(log: log);
    await mount(
      tester,
      SecurityLogScreen(
        controller: app,
        session: app.securityLogSession!,
        epoch: app.walletPresentationEpoch,
        client: log,
      ),
    );
    expect(find.text('Today · 255+ times'), findsOneWidget);
    expect(find.text('Today · 254 times'), findsOneWidget);
    expect(find.text('Yesterday · 2 times'), findsOneWidget);
    expect(find.text('Oct 4'), findsOneWidget);
    expect(find.text('Wrong PIN or password entered'), findsOneWidget);
    expect(find.text('Recovery phrase viewed'), findsOneWidget);
    expect(find.textContaining(':'), findsNothing);
    final semantics = tester.ensureSemantics();
    try {
      expect(
        find.bySemanticsLabel(
          RegExp(r'Wrong PIN or password entered.*255\+ times', dotAll: true),
        ),
        findsOneWidget,
      );
    } finally {
      semantics.dispose();
    }
    expect(SecurityLogEntry.countSuffix(1), '');
    expect(SecurityLogEntry.countSuffix(2), ' · 2 times');
    expect(SecurityLogEntry.countSuffix(254), ' · 254 times');
    expect(SecurityLogEntry.countSuffix(255), ' · 255+ times');
  });
  testWidgets(
    'credential rotation opens current-session events without a Settings count',
    (tester) async {
      var session = '0100000000000000';
      Completer<Map<String, Object?>>? pending;
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(PlatformCapabilityClient.channel, (
            call,
          ) async {
            if (call.method == 'walletSelectionSession') {
              return pending?.future ?? {'version': 1, 'session': session};
            }
            if (call.method == 'selectedWalletSummary') {
              return {'version': 2, 'number': 1, 'count': 1};
            }
            throw MissingPluginException(call.method);
          });
      final log = _ReadTrackingSecurityLog()
        ..expectedSession = session
        ..events = [SecurityLogEvent(SecurityEventKind.created, 20000, 1)];
      final vault = MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      );
      final app = await opened(log: log, vault: vault);
      await mount(tester, SettingsScreen(controller: app));
      expect(find.text('1 event'), findsNothing);
      expect(log.reads, isEmpty);
      final row = vaultControl(VaultSemanticIds.settingsSecurityLog);
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(find.byType(SecurityLogEntry), findsOneWidget);
      expect(log.reads, [session]);
      await tester.tap(vaultControl(VaultSemanticIds.actionBack));
      await tester.pumpAndSettle();
      vault.onChangePasscode = (_) async {
        session = '0200000000000000';
        log.expectedSession = session;
        log.events = [
          ...log.events,
          SecurityLogEvent(SecurityEventKind.settings, 20000, 1),
        ];
        pending = Completer<Map<String, Object?>>();
        return PasscodeChangeOutcome.changed;
      };
      await app.changeVaultCredential();
      await tester.pumpAndSettle();
      expect(find.text('2 events'), findsNothing);
      expect(log.reads, ['0100000000000000']);
      pending!.complete({'version': 1, 'session': session});
      await tester.pumpAndSettle();
      expect(find.text('2 events'), findsNothing);
      await tester.ensureVisible(row);
      await tester.tap(row);
      await tester.pumpAndSettle();
      expect(log.reads, ['0100000000000000', '0200000000000000']);
      expect(find.byType(SecurityLogEntry), findsNWidgets(2));
    },
  );
}
