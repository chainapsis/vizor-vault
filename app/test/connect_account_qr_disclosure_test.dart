import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/widgets/step_scaffold.dart' show Dock;

import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/product_shell.dart' show ProductShell;

import 'retirement_controller_test.dart' show RetirementRig;
import 'support/design_capture.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    await loadCaptureFonts();
    const channel = MethodChannel('com.keplr.vizor.vault/native');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => {'version': 1, 'network': 1, 'epoch': 3},
    );
    await verifyNativeSignerNetwork();
    messenger.setMockMethodCallHandler(channel, null);
  });
  testWidgets(
    'only the public Connect guide survives a transient interruption',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(() async {
        await tester.pumpWidget(const SizedBox.shrink());
        await rig.dispose();
      });
      final app = rig.app;
      await app.refreshInventory();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.light),
          home: ProductShell(controller: app),
        ),
      );
      app.openAccountReveal();
      await tester.pumpAndSettle();
      final show = vaultControl(VaultSemanticIds.accountExportApprove);
      expect(show.hitTestable(), findsOneWidget);
      app.onLifecycle(AppLifecycleState.inactive);
      await tester.pump(const Duration(milliseconds: 500));
      app.onLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(app.stage, AppStage.accountReveal);
      expect(show.hitTestable(), findsOneWidget);
      expect(rig.account.reveals, isEmpty);
      app.onLifecycle(AppLifecycleState.inactive);
      app.onLifecycle(AppLifecycleState.hidden);
      app.onLifecycle(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(app.stage, AppStage.shell);
      expect(show, findsNothing);
    },
  );

  for (final platform in [TargetPlatform.iOS, TargetPlatform.android]) {
    for (final brightness in Brightness.values) {
      for (final (size, scale, profile) in [
        (const Size(320, 740), 2.0, '320-200'),
        (const Size(393, 852), 53 / 17, '393-axxxl'),
      ]) {
        final viewport = (
          name: '$profile-${platform.name}-${brightness.name}',
          size: size,
          textScale: scale,
          brightness: brightness,
        );
        testWidgets('Connect failure stays readable ${viewport.name}', (
          tester,
        ) async {
          configureCaptureViewport(tester, viewport, safeArea: true);
          final semantics = tester.ensureSemantics();
          try {
            final rig = RetirementRig();
            addTearDown(rig.dispose);
            rig.account.onReveal = () async =>
                throw const NativeFailure('vault_unavailable');
            await rig.app.refreshInventory();
            rig.app.openAccountReveal();
            rig.app.acknowledgeAccount(true);
            await rig.app.revealAccount();
            final message = rig.app.accountMessage;
            expect(message, isNotNull);
            expect(rig.account.reveals, hasLength(1));
            final boundary = GlobalKey();
            await tester.pumpWidget(
              RepaintBoundary(
                key: boundary,
                child: MaterialApp(
                  debugShowCheckedModeBanner: false,
                  theme: buildAppTheme(brightness, platform: platform),
                  home: AccountScreen(controller: rig.app),
                ),
              ),
            );
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);
            final title = find.text('Connect Vizor Wallet');
            final dock = find.byType(Dock);
            final notice = find.text(
              'The account could not be revealed. Try again while this app is active.',
            );
            expect(notice, findsOneWidget);
            expect(
              find.ancestor(of: notice, matching: find.byType(Scrollable)),
              findsOneWidget,
            );
            expect(find.descendant(of: dock, matching: notice), findsNothing);
            expect(
              tester.getRect(title).bottom,
              lessThanOrEqualTo(tester.getRect(dock).top),
            );
            final show = vaultControl(VaultSemanticIds.accountExportApprove);
            expect(show.hitTestable(), findsOneWidget);
            expect(tester.getSemantics(show).label, 'Show QR');
            await tester.ensureVisible(notice);
            await tester.pumpAndSettle();
            expect(rig.app.accountMessage, same(message));
            expect(rig.account.reveals, hasLength(1));
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'connect-failure-large-text',
              viewport: viewport,
              primaryControls: const ['Show QR'],
              evidence: const {
                'fixture': 'public account reveal unavailable reply',
                'nativeAuthenticationExecuted': false,
              },
            );
          } finally {
            semantics.dispose();
          }
        });
      }
    }
  }
  testWidgets('Connect ends with the scan and shows no vault date', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(393, 852);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final rig = RetirementRig();
    addTearDown(rig.dispose);
    await rig.app.refreshInventory();
    rig.app.openAccountReveal();
    await tester.pumpWidget(
      MaterialApp(
        theme: buildAppTheme(Brightness.light),
        home: AccountScreen(controller: rig.app),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('Connect Vizor Wallet'), findsOneWidget);
    expect(
      find.text('Go to Import account › Connect Vizor Vault.'),
      findsOneWidget,
    );
    expect(
      tester
          .getTopLeft(
            find.text(
              'Choose what to include in the QR. Tap Show QR, then confirm.',
            ),
          )
          .dy,
      lessThan(tester.getTopLeft(find.text('Scan the QR.')).dy),
    );
    expect(find.textContaining('November 2026'), findsNothing);
    expect(find.textContaining('wallet started'), findsNothing);
    expect(
      vaultControl(VaultSemanticIds.accountExportApprove).hitTestable(),
      findsOneWidget,
    );
    expect(find.byType(SlideToApprove), findsNothing);
    expect(
      find.text(
        "Vizor Wallet will see this vault's balance, activity and messages. It can't spend without Vizor Vault.",
      ),
      findsOneWidget,
    );
    expect(rig.account.reveals, isEmpty);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
    'the button preserves admission and prevents duplicate native disclosure',
    (tester) async {
      final rig = RetirementRig();
      addTearDown(rig.dispose);
      final pending = Completer<AccountDisplay>();
      rig.account.onReveal = () => pending.future;
      await rig.app.refreshInventory();
      rig.app.openAccountReveal();
      await tester.pumpWidget(
        MaterialApp(
          theme: buildAppTheme(Brightness.dark),
          home: ListenableBuilder(
            listenable: rig.app,
            builder: (_, _) => AccountScreen(controller: rig.app),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final show = vaultControl(VaultSemanticIds.accountExportShieldedOnly);
      final button = vaultControlAncestor<VaultButton>(
        VaultSemanticIds.accountExportApprove,
      );
      await tester.ensureVisible(show);
      await tester.tap(show);
      await tester.pumpAndSettle();
      expect(rig.account.reveals, isEmpty);
      await tester.tap(vaultControl(VaultSemanticIds.accountExportApprove));
      await tester.pump();
      expect(rig.account.reveals, hasLength(1));
      expect(tester.widget<VaultButton>(button).onPressed, isNull);
      pending.completeError(const NativeFailure('vault_denied'));
      await tester.pumpAndSettle();
      expect(rig.account.reveals, hasLength(1));
      expect(rig.app.accountDisplay, isNull);
      expect(rig.app.accountMessage, isNull);
      expect(tester.widget<VaultButton>(button).onPressed, isNotNull);
      expect(tester.takeException(), isNull);
    },
  );
}
