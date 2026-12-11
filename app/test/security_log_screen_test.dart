import 'package:flutter/services.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';

import 'dart:async';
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
  setUpAll(loadCaptureFonts);
  setUp(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(PlatformCapabilityClient.channel, (
          call,
        ) async {
          if (call.method == 'walletSelectionSession') {
            return {'version': 1, 'session': WalletSelectionController.latest};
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
    final app = AppController(
      signer,
      vaultService: vault ??= MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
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
      expect(
        find.text('Vizor Vault keeps the last 20 events.'),
        findsOneWidget,
      );
      expect(
        find.text('Local events only. No amounts or addresses stored.'),
        findsOneWidget,
      );
      log.events = [
        SecurityLogEvent(SecurityEventKind.signed, DateTime.utc(2026, 12, 1)),
      ];
      await mount(tester, SettingsScreen(controller: app));
      expect(find.text('1 event'), findsNothing);
      await tester.ensureVisible(find.text('Security log'));
      await tester.tap(find.text('Security log'));
      await tester.pumpAndSettle();
      expect(find.byType(SecurityLogEntry), findsOneWidget);
      expect(find.text('Signed request'), findsOneWidget);
      expect(
        find.text('Vizor Vault keeps the last 20 events.'),
        findsOneWidget,
      );
    },
  );
  testWidgets(
    'twenty entries preserve native insertion order and render no private request data',
    (tester) async {
      final log = RecordingSecurityLog()
        ..events = List.generate(
          20,
          (i) => SecurityLogEvent(
            i == 0 ? SecurityEventKind.wifi : SecurityEventKind.signed,
            DateTime.fromMillisecondsSinceEpoch(100 + i, isUtc: true),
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
        tester.getRect(find.text('Vizor Vault keeps the last 20 events.')).top,
        greaterThan(tester.getRect(find.byType(SecurityLogEntry).last).bottom),
      );
      expect(
        tester
            .widgetList<SecurityLogEntry>(find.byType(SecurityLogEntry))
            .first
            .event
            .kind,
        SecurityEventKind.wifi,
      );
      expect(find.textContaining('ZEC'), findsNothing);
      expect(tester.takeException(), isNull);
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
      SecurityLogEvent(SecurityEventKind.signed, DateTime.utc(2026)),
    ]);
    await tester.pumpAndSettle();
    expect(find.text('Signed request'), findsNothing);
    expect(find.text('Security log'), findsNothing);
  });
  testWidgets(
    'extra-word Settings keeps an ordinary log row and neutral action without base events',
    (tester) async {
      final log = _ReadTrackingSecurityLog()
        ..events = [
          SecurityLogEvent(SecurityEventKind.signed, DateTime.utc(2026)),
        ];
      final app = await opened(log: log, hidden: true);
      expect(app.securityLogSession, isNull);
      await mount(tester, SettingsScreen(controller: app));
      final semantics = tester.ensureSemantics();
      try {
        final row = vaultControl(VaultSemanticIds.settingsSecurityLog);
        await tester.ensureVisible(row);
        await tester.pumpAndSettle();
        expect(find.text('Security log'), findsOneWidget);
        expect(
          tester.getSemantics(row).getSemanticsData().flagsCollection.isEnabled,
          Tristate.isTrue,
        );
        expect(
          find.descendant(
            of: row,
            matching: find.byWidgetPredicate(
              (widget) =>
                  (widget is Opacity && widget.opacity == .4) ||
                  (widget is AnimatedOpacity && widget.opacity == .4),
            ),
          ),
          findsNothing,
        );
        expect(log.reads, isEmpty);
        await tester.tap(row);
        await tester.pumpAndSettle();
        expect(find.text('Not available in this vault'), findsOneWidget);
        expect(
          find.text("This option can't be used in the current vault."),
          findsOneWidget,
        );
        expect(find.text('Done'), findsOneWidget);
        expect(find.byType(SecurityLogScreen), findsNothing);
        expect(app.section, AppSection.settings);
        expect(app.securityLogSession, isNull);
        expect(log.reads, isEmpty);
        expect(find.text('1 event'), findsNothing);
        expect(find.text('Signed request'), findsNothing);
        expect(tester.getSemantics(row).getSemanticsData().value, isEmpty);
      } finally {
        semantics.dispose();
      }
    },
  );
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
        ..events = [
          SecurityLogEvent(
            SecurityEventKind.created,
            DateTime.utc(2026, 12, 1),
          ),
        ];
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
          SecurityLogEvent(
            SecurityEventKind.settings,
            DateTime.utc(2026, 12, 1),
          ),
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
