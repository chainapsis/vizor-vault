import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/scanning/native/unified_scan_client.dart';
import 'package:vizor_vault/features/wallet/native/vault_client.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/core/copy/app_messages.dart';
import 'package:vizor_vault/features/home/widgets/home_presentation.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/app/vault_controller.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'support/account_name_fakes.dart' show EditorStore;
import 'support/account_avatar_fakes.dart';
import 'support/connection_state_fake.dart';
import 'support/custody_fakes.dart';
import 'support/design_capture.dart';
import 'support/passphrase_fakes.dart';
import 'support/request_fakes.dart';
import 'support/retirement_fakes.dart';
import 'support/unified_scan_fakes.dart';
import 'support/vault_semantic_finders.dart';

void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final brightness in Brightness.values) {
    for (final (size, scale, profile) in [
      if (const bool.fromEnvironment('VAULT_CAPTURE_393'))
        (const Size(393, 852), 1.0, '393'),
      (const Size(375, 812), 1.0, '375'),
      (const Size(390, 844), 1.0, '390'),
      (const Size(430, 932), 1.0, '430'),
      (const Size(320, 740), 2.0, '320-200'),
    ]) {
      final viewport = (
        name: '$profile-${brightness.name}',
        size: size,
        textScale: scale,
        brightness: brightness,
      );
      for (final scene in [
        'clean',
        'recovery',
        'exposure',
        'scan-failure',
        'unavailable',
        'busy',
        'protection',
      ]) {
        testWidgets('Home attention $scene ${viewport.name}', (tester) async {
          binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
          configureCaptureViewport(tester, viewport, safeArea: true);
          final signer = VaultController(CustodyObservationNative());
          final vault = MemoryVaultService(
            state: VaultState.locked,
            profile: 'android-strongbox',
          );
          final passphrase = PassphraseFake();
          if (scene == 'unavailable') {
            passphrase.selected = WalletContextKind.unavailable;
          }
          final unified = RecordingUnifiedScanService();
          final app = AppController(
            signer,
            vaultService: vault,

            passphraseService: passphrase..sessions = vault.sessions,
            networkService: RemovalNetworkService(),
            accountDisplayNameStore: EditorStore(),
            accountAvatarStore: MemoryAvatarStore(),
            unifiedScanService: unified,
            unifiedCameraService: RequestCamera(),
            waitForHiddenFrame: () async {},
          );
          final connections = ConnectionStateController(ConnectionFake())
            ..onLifecycle(AppLifecycleState.resumed);
          addTearDown(() async {
            connections.dispose();
            app.dispose();
            signer.dispose();
            await unified.dispose();
          });
          await app.refreshInventory();
          if (scene == 'recovery') {
            app.recoveryMessage = AppMessage.phraseInterrupted;
          }
          if (scene == 'exposure') {
            app.recoveryMessage = AppMessage.phraseScreenshotExposure;
          }
          if (scene == 'scan-failure') {
            await app.openUnifiedScan();
            final s = unified.session;
            unified.eventsController.add(
              UnifiedScanEvent.fromNative({
                'version': 1,
                'id': s.id,
                'handle': s.handle,
                'generation': s.generation,
                'phase': 'error',
                'result': {'code': 'unsupported_request'},
              }),
            );
            for (var i = 0; i < 10; i++) {
              await tester.pump();
            }
            expect(app.stage, AppStage.shell);
          }
          if (scene == 'protection') app.selectSection(AppSection.settings);
          final boundary = GlobalKey();
          await tester.pumpWidget(
            RepaintBoundary(
              key: boundary,
              child: MaterialApp(
                debugShowCheckedModeBanner: false,
                theme: buildAppTheme(brightness),
                home: ProductShell(
                  controller: app,
                  connectionState: connections,
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          if (scene == 'protection') {
            final details = vaultControl(VaultSemanticIds.settingsProtection);
            await Scrollable.ensureVisible(
              tester.element(details),
              alignment: .5,
            );
            await tester.pumpAndSettle();
            await tester.tap(details);
            await tester.pumpAndSettle();
          }
          Future<void>? refresh;
          Completer<VaultInventory>? pending;
          if (scene == 'busy') {
            pending = Completer<VaultInventory>();
            vault.onInventory = () => pending!.future;
            refresh = app.refreshInventory();
            await tester.pump();
            final busy = find.byKey(const ValueKey('home-scan-busy'));
            expect(busy, findsOneWidget);
            expect(
              vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
              findsNothing,
            );
            await tester.tapAt(tester.getCenter(busy));
            expect(app.stage, AppStage.shell);
            expect(app.inventoryBusy, isTrue);
            expect(unified.starts, isEmpty);
            await tester.pump(const Duration(milliseconds: 350));
            expect(busy, findsOneWidget);
            expect(
              vaultControl(VaultSemanticIds.actionScanRequest),
              findsNothing,
            );
          }
          final hasSheet = [
            'recovery',
            'exposure',
            'scan-failure',
          ].contains(scene);
          expect(
            find.byType(BottomSheet),
            hasSheet ? findsOneWidget : findsNothing,
          );
          if (scene == 'unavailable') {
            expect(
              vaultControl(VaultSemanticIds.actionScanRequest),
              findsNothing,
            );
            final card = tester.getRect(find.byType(HomeAccessPanel));
            expect(
              card.contains(
                tester
                    .getRect(
                      find.bySemanticsIdentifier(
                        VaultSemanticIds.settingsRecheck,
                      ),
                    )
                    .center,
              ),
              isTrue,
            );
            expect(
              find
                  .bySemanticsIdentifier(VaultSemanticIds.settingsEntry)
                  .hitTestable(),
              findsOneWidget,
            );
          }
          await captureDesignSurface(
            tester,
            boundaryKey: boundary,
            scenario: 'home-$scene',
            viewport: viewport,
            primaryControls: hasSheet
                ? ['Close']
                : scene == 'unavailable'
                ? ['Check wallet']
                : scene == 'protection'
                ? ['Done']
                : scene == 'busy'
                ? []
                : ['Scan request'],
            evidence: {
              'publicFixturesOnly': true,
              'processScopedAttention': true,
              'persistentNoticeStore': false,
            },
          );
          if (scene == 'protection') {
            expect(find.text('Connection settings checked'), findsOneWidget);
            final done = find.text('Done');
            expect(done.hitTestable(), findsOneWidget);
            await tester.tap(done);
            await tester.pumpAndSettle();
            expect(app.section, AppSection.settings);
          }
          if (scene == 'scan-failure' || scene == 'exposure') {
            final action = find.text(
              scene == 'scan-failure'
                  ? 'Details for support'
                  : 'Secret passphrase may be exposed',
            );
            await tester.ensureVisible(action);
            await tester.pumpAndSettle();
            expect(action.hitTestable(), findsOneWidget);
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'home-$scene-action',
              viewport: viewport,
              primaryControls: [
                'Close',
                scene == 'scan-failure'
                    ? 'Details for support'
                    : 'Secret passphrase may be exposed',
              ],
            );
          }
          if (scene == 'scan-failure') {
            await tester.tap(find.text('Details for support'));
            await tester.pumpAndSettle();
            expect(find.text('Code: unsupported_request'), findsOneWidget);
            await captureDesignSurface(
              tester,
              boundaryKey: boundary,
              scenario: 'home-scan-support',
              viewport: viewport,
              primaryControls: ['Close'],
            );
          }
          if (pending != null) {
            vault.onInventory = null;
            pending.complete(await vault.inventory());
            await refresh;
            await tester.pump();
            await tester.pump(const Duration(milliseconds: 350));
            expect(find.byKey(const ValueKey('home-scan-busy')), findsNothing);
            expect(
              vaultControl(VaultSemanticIds.actionScanRequest).hitTestable(),
              findsOneWidget,
            );
            expect(
              tester
                  .widget<VaultButton>(
                    vaultControlAncestor<VaultButton>(
                      VaultSemanticIds.actionScanRequest,
                    ),
                  )
                  .onPressed,
              isNotNull,
            );
          }
          expect(tester.takeException(), isNull);
          await tester.pumpWidget(const SizedBox.shrink());
          await tester.pump();
        });
      }
    }
  }
}
