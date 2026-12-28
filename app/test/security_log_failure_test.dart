import 'dart:async';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/copy/shell_copy.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/widgets/vault_window_layout.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/wallet_selection_controller.dart';
import 'package:vizor_vault/features/settings/native/security_log_client.dart';
import 'package:vizor_vault/features/settings/screens/settings_screen.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';

import 'support/custody_fakes.dart';
import 'support/passphrase_fakes.dart';
import 'support/visual_capture_helpers.dart';
import 'support/vault_semantic_finders.dart';

final class FailingLog implements SecurityLogClient {
  bool failRead = false;
  int reads = 0;
  @override
  Future<List<SecurityLogEvent>> read(String session) async {
    reads++;
    if (failRead) throw const NativeFailure('vault_unavailable');
    return [];
  }

  @override
  Future<void> recordSignal(String session, SecurityEventKind kind) async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  var failCapture = false;
  var captureCalls = 0;
  Completer<Object?>? pendingCapture;
  setUp(() {
    failCapture = false;
    captureCalls = 0;
    pendingCapture = null;
    WalletSelectionController.observe('0100000000000000');
    messenger.setMockMethodCallHandler(PlatformCapabilityClient.channel, (
      call,
    ) async {
      if (call.method == 'walletSelectionSession') {
        captureCalls++;
        if (pendingCapture != null) return pendingCapture!.future;
        if (failCapture) throw PlatformException(code: 'vault_unavailable');
        return {'version': 1, 'session': WalletSelectionController.latest};
      }
      throw MissingPluginException(call.method);
    });
  });
  tearDown(
    () => messenger.setMockMethodCallHandler(
      PlatformCapabilityClient.channel,
      null,
    ),
  );

  Future<AppController> mount(WidgetTester tester, FailingLog log) async {
    final signer = VaultController(CustodyObservationNative());
    final app = AppController(
      signer,
      vaultService: MemoryVaultService(
        state: VaultState.locked,
        profile: 'android-strongbox',
      ),
      passphraseService: PassphraseFake(),
      securityLogService: log,
    );
    addTearDown(app.dispose);
    addTearDown(signer.dispose);
    await app.refreshInventory();
    app.selectSection(AppSection.settings);
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: SettingsScreen(controller: app),
      ),
    );
    await tester.pumpAndSettle();
    return app;
  }

  Future<void> tapLog(WidgetTester tester) async {
    final row = vaultControl(VaultSemanticIds.settingsSecurityLog);
    await Scrollable.ensureVisible(tester.element(row), alignment: .5);
    await tester.pumpAndSettle();
    expect(row.hitTestable(), findsOneWidget);
    final reads = captureCalls;
    await tester.tap(row.hitTestable());
    if (pendingCapture != null) await tester.tap(row.hitTestable());
    await tester.pump();
    expect(captureCalls, reads + 1);
  }

  testWidgets('opening failure keeps the log error and existing retry', (
    tester,
  ) async {
    await mount(tester, FailingLog());
    failCapture = true;
    await tapLog(tester);
    await tester.pumpAndSettle();
    expect(find.text('Security log couldn’t be loaded'), findsOneWidget);
    expect(find.text('Not available in this vault'), findsNothing);
    expect(find.text('Try again'), findsOneWidget);
    final reads = captureCalls;
    failCapture = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(captureCalls, reads + 1);
    expect(find.text('No events yet.'), findsOneWidget);
    expect(find.text('Security log couldn’t be loaded'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('log error closes to Settings and retries the same scoped read', (
    tester,
  ) async {
    final log = FailingLog();
    await mount(tester, log);
    log.failRead = true;
    await tapLog(tester);
    await tester.pumpAndSettle();
    expect(find.text('Security log couldn’t be loaded'), findsOneWidget);
    expect(find.text('Recent events for this vault.'), findsNothing);
    expect(
      find.text('Local events only. No amounts or addresses stored.'),
      findsOneWidget,
    );
    await tester.tap(vaultControl(VaultSemanticIds.actionPageClose));
    await tester.pumpAndSettle();
    expect(find.byType(SettingsScreen), findsOneWidget);
    expect(find.text('Security log couldn’t be loaded'), findsNothing);

    await tapLog(tester);
    await tester.pumpAndSettle();
    log.failRead = false;
    await tester.tap(find.text('Try again'));
    await tester.pumpAndSettle();
    expect(find.text('Security log couldn’t be loaded'), findsNothing);
    expect(find.text('No events yet.'), findsOneWidget);
    expect(find.text('Recent events for this vault.'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
    'Settings has no eager log preview and opening shows read errors',
    (tester) async {
      final log = FailingLog()..failRead = true;
      await mount(tester, log);
      expect(log.reads, 0);
      await tester.ensureVisible(find.text('Security log'));
      expect(
        find.descendant(
          of: vaultControl(VaultSemanticIds.settingsSecurityLog),
          matching: find.text(ShellCopy.couldnTLoadTapToRetry),
        ),
        findsNothing,
      );
      await tapLog(tester);
      await tester.pumpAndSettle();
      expect(log.reads, 1);
      expect(find.text('Security log couldn’t be loaded'), findsOneWidget);
      expect(find.text('Try again'), findsOneWidget);
      expect(tester.takeException(), isNull);
    },
  );

  testWidgets('opening errors stay on the existing Security log error screen', (
    tester,
  ) async {
    await mount(tester, FailingLog());
    failCapture = true;
    await tapLog(tester);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: vaultControl(VaultSemanticIds.settingsSecurityLog),
        matching: find.text(ShellCopy.couldnTLoadTapToRetry),
      ),
      findsNothing,
    );
    expect(find.text('Security log couldn’t be loaded'), findsOneWidget);
    expect(find.text('Try again'), findsOneWidget);
    expect(find.text('Not available in this vault'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  for (final openingFailure in [false, true]) {
    testWidgets(
      'split log ${openingFailure ? 'open' : 'read'} error stays in one frame through close and retry',
      (tester) async {
        configureCaptureViewport(tester, const (
          name: 'fold',
          size: Size(864, 800),
          textScale: 1.0,
          brightness: Brightness.light,
        ), safeArea: true);
        tester.view.displayFeatures = const [
          ui.DisplayFeature(
            bounds: Rect.fromLTWH(420, 0, 24, 800),
            type: ui.DisplayFeatureType.hinge,
            state: ui.DisplayFeatureState.postureHalfOpened,
          ),
        ];
        addTearDown(tester.view.resetDisplayFeatures);
        final log = FailingLog()..failRead = !openingFailure;
        await mount(tester, log);
        failCapture = openingFailure;
        await tapLog(tester);
        await tester.pumpAndSettle();
        final retry = find.text('Try again');
        final close = vaultControl(VaultSemanticIds.actionPageClose);
        final row = vaultControl(VaultSemanticIds.settingsSecurityLog);
        expect(log.reads, openingFailure ? 0 : 1);
        expect(find.byType(VaultTaskFrame), findsOneWidget);
        for (final target in [
          find.text('Security log couldn’t be loaded'),
          find.text('Local events only. No amounts or addresses stored.'),
          retry,
          close,
        ]) {
          final rect = tester.getRect(target);
          expect(rect.left, greaterThanOrEqualTo(0));
          expect(rect.right, lessThanOrEqualTo(420));
        }
        await tester.tap(close);
        await tester.pumpAndSettle();
        expect(row.hitTestable(), findsOneWidget);
        await tapLog(tester);
        await tester.pumpAndSettle();
        final previousCalls = captureCalls;
        final previousReads = log.reads;
        failCapture = false;
        log.failRead = false;
        await tester.tap(retry);
        await tester.pumpAndSettle();
        expect(captureCalls, previousCalls + (openingFailure ? 1 : 0));
        expect(log.reads, previousReads + 1);
        expect(find.byType(VaultTaskFrame), findsOneWidget);
        expect(find.text('No events yet.'), findsOneWidget);
        await tester.binding.handlePopRoute();
        await tester.pumpAndSettle();
        expect(row.hitTestable(), findsOneWidget);
      },
    );

    testWidgets(
      'Security log retry clears the ${openingFailure ? 'open' : 'read'} failure',
      (tester) async {
        final log = FailingLog()..failRead = !openingFailure;
        await mount(tester, log);
        final row = vaultControl(VaultSemanticIds.settingsSecurityLog);
        failCapture = openingFailure;
        await tapLog(tester);
        await tester.pumpAndSettle();
        expect(find.text('Security log couldn’t be loaded'), findsOneWidget);
        expect(find.text('Try again'), findsOneWidget);
        log.failRead = false;
        failCapture = false;
        await tester.tap(find.text('Try again'));
        await tester.pumpAndSettle();
        expect(find.text('No events yet.'), findsOneWidget);
        await tester.tap(vaultControl(VaultSemanticIds.actionBack));
        await tester.pumpAndSettle();
        expect(
          find.descendant(of: row, matching: find.text('0 events')),
          findsNothing,
        );
        expect(
          find.descendant(
            of: row,
            matching: find.text(ShellCopy.couldnTLoadTapToRetry),
          ),
          findsNothing,
        );
        expect(tester.takeException(), isNull);
      },
    );
  }

  testWidgets('late Security log open failure cannot publish after Lock', (
    tester,
  ) async {
    final app = await mount(tester, FailingLog());
    final pending = Completer<Object?>();
    pendingCapture = pending;
    final row = vaultControl(VaultSemanticIds.settingsSecurityLog);
    await tapLog(tester);
    await tester.pump();
    app.onLifecycle(AppLifecycleState.paused);
    pending.completeError(PlatformException(code: 'vault_unavailable'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: row,
        matching: find.text(ShellCopy.couldnTLoadTapToRetry),
      ),
      findsNothing,
    );
    expect(find.text('Security log couldn’t be loaded'), findsNothing);
    expect(find.text('Try again'), findsNothing);
    expect(tester.takeException(), isNull);
  });
}
