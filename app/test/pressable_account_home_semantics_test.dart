import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:vizor_vault/app/app_controller.dart';
import 'package:vizor_vault/app/storage/vault_problem.dart';
import 'package:vizor_vault/features/wallet/native/passphrase_client.dart';
import 'package:vizor_vault/features/wallet/widgets/passphrase_wallet_badge.dart';
import 'package:vizor_vault/app/product_shell.dart';
import 'package:vizor_vault/core/design/theme/app_theme.dart';
import 'package:vizor_vault/core/design/widgets/slide_to_approve.dart';
import 'package:vizor_vault/core/design/widgets/vault_button.dart';
import 'package:vizor_vault/core/native/native_client.dart';
import 'package:vizor_vault/core/native/presentation_preferences_client.dart';
import 'package:vizor_vault/core/qr/qr_lifetime.dart';
import 'package:vizor_vault/core/wallet/signer_network_client.dart';
import 'package:vizor_vault/features/account/native/account_client.dart';
import 'package:vizor_vault/features/recovery/native/phrase_view_client.dart';
import 'package:vizor_vault/features/account/screens/account_screen.dart';
import 'package:vizor_vault/features/account/screens/receive_address_screen.dart';
import 'package:vizor_vault/features/address_check/screens/address_screen.dart';
import 'package:vizor_vault/features/address_check/state/address_controller.dart';
import 'package:vizor_vault/features/connectivity/native/connection_state_client.dart';
import 'package:vizor_vault/features/connectivity/state/connection_state_controller.dart';
import 'package:vizor_vault/features/connectivity/widgets/connection_signal_panel.dart';
import 'package:vizor_vault/core/design/accessibility/vault_semantic_ids.dart';

import 'account_service_test.dart' show fixture;
import 'retirement_controller_test.dart' show RetirementRig;
import 'support/address_fakes.dart';
import 'support/button_semantics_audit.dart';
import 'support/connection_state_fake.dart';
import 'support/design_capture.dart';
import 'support/request_fakes.dart';
import 'support/vault_semantic_finders.dart';

class _Presentation implements QrPresentationClient {
  @override
  Future<void> begin(String id, {bool boostBrightness = true}) async {}
  @override
  Future<void> end(String id) async {}
}

class _ConnectionClient extends ConnectionFake {
  Future<ConnectionObservation>? pendingPath;

  @override
  Stream<ConnectionObservation> watchPath(int generation) =>
      pendingPath?.asStream() ?? super.watchPath(generation);
}

AccountDisplay _receive() => AccountDisplay.fromReceiveAddress({
  'ok': true,
  'kind': 'receiveAddress',
  'network': kSignerNetwork,
  'address': '${kSignerNetwork == 'mainnet' ? 'u1' : 'utest1'}${'q' * 76}',
  'frame': {'size': 21, 'modules': '1' * 441},
}, lifetime: const UntimedQrLifetime());

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(loadCaptureFonts);
  for (final brightness in Brightness.values) {
    for (final scene in [
      'home',
      'hidden-home',
      'unavailable-home',
      'online-sheet',
      'online-sheet-checking',
      'account-consent',
      'account-display',
      'account-failure',
      'receive',
      'receive-failure',
      'phrase-retry',
      'phrase-handoff',
      'device-guide',
      'exposure-guide',
      'retirement',
    ]) {
      testWidgets('$scene controls remain separate in ${brightness.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, (
          name: '375-${brightness.name}',
          size: const Size(375, 812),
          textScale: 1,
          brightness: brightness,
        ), safeArea: true);
        tester.binding.handleAppLifecycleStateChanged(
          AppLifecycleState.resumed,
        );

        final observation = scene.startsWith('online-sheet')
            ? const ConnectionObservation.networkPath(
                NetworkConnectionStatus.detected,
                {ConnectionInterface.wifi},
                ConnectionSetting.off,
              )
            : quietConnections;
        final connectionClient = _ConnectionClient()
          ..support = observation.support
          ..result = observation;
        final connections = ConnectionStateController(connectionClient);
        final rig = RetirementRig(connections: connections);
        Completer<PhraseOutcome>? phraseOutcome;
        connections.onLifecycle(AppLifecycleState.resumed);
        final presentation = _Presentation();
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await rig.dispose();
          connections.dispose();
        });
        if (scene == 'unavailable-home') {
          rig.passphrase.selected = WalletContextKind.unavailable;
        } else if (scene == 'hidden-home') {
          rig.passphrase.selected = WalletContextKind.passphrase;
        }
        await rig.app.refreshInventory();
        await connections.refresh();
        Widget page = ProductShell(
          controller: rig.app,
          connectionState: connections,
        );
        if (scene.startsWith('account-')) {
          rig.account.onReveal = () async {
            if (scene == 'account-failure') {
              throw const NativeFailure('vault_unavailable');
            }
            return AccountDisplay.fromNative(
              fixture(),
              lifetime: const UntimedQrLifetime(),
            );
          };
          rig.app.openAccountReveal();
          if (scene != 'account-consent') {
            rig.app.acknowledgeAccount(true);
            await rig.app.revealAccount();
          }
          page = ListenableBuilder(
            listenable: rig.app,
            builder: (_, _) => AccountScreen(
              controller: rig.app,
              presentationService: presentation,
            ),
          );
        } else if (scene.startsWith('receive')) {
          rig.account.onReceiveAddressReveal = () async {
            if (scene == 'receive-failure') {
              throw const NativeFailure('vault_unavailable');
            }
            return _receive();
          };
          rig.app.openReceiveAddress();
          page = ListenableBuilder(
            listenable: rig.app,
            builder: (_, _) => ReceiveAddressScreen(
              controller: rig.app,
              presentationService: presentation,
            ),
          );
        } else if (scene.startsWith('phrase')) {
          if (scene == 'phrase-handoff') {
            final pending = Completer<PhraseOutcome>();
            phraseOutcome = pending;
            rig.phrase.onLaunch = () => pending.future;
            rig.phrase.onCancel = () async {
              if (!pending.isCompleted) {
                pending.complete(PhraseOutcome.cancelled);
              }
            };
          } else {
            rig.phrase.onLaunch = () =>
                Future.error(const NativeFailure('vault_unavailable'));
          }
          rig.app.selectSection(AppSection.settings);
          rig.app.openPhraseView();
        } else if (scene.endsWith('guide')) {
          await rig.fault();
          rig.app.openRecoveryGuide(
            topic: scene == 'device-guide'
                ? RecoveryTopic.deviceFault
                : RecoveryTopic.phraseExposure,
          );
        } else if (scene == 'retirement') {
          rig.app.openRetirement();
        }
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness, platform: TargetPlatform.android),
            builder: (_, child) => RepaintBoundary(
              key: const ValueKey('button-semantics-capture'),
              child: child!,
            ),
            home: page,
          ),
        );
        await tester.pumpAndSettle();
        if (scene.startsWith('phrase')) {
          expect(rig.app.stage, AppStage.phraseView);
          expect(rig.phrase.launches, hasLength(1));
          expect(
            vaultControl(VaultSemanticIds.phraseClose).hitTestable(),
            findsOneWidget,
          );
          expect(rig.app.phraseBusy, scene == 'phrase-handoff');
          expect(
            find.byType(SlideToApprove),
            scene == 'phrase-handoff' ? findsNothing : findsOneWidget,
          );
        }
        if (scene.startsWith('online-sheet')) {
          ConnectionSignalPanel.debugDisableMotion = true;
          addTearDown(() => ConnectionSignalPanel.debugDisableMotion = false);
          if (find.byType(ConnectionSignalPanel).evaluate().isEmpty) {
            await tester.tap(
              vaultControl(VaultSemanticIds.homeConnectionWarning),
            );
            await tester.pumpAndSettle();
          }
        }
        Completer<ConnectionObservation>? pendingCheck;
        try {
          if (scene == 'online-sheet-checking') {
            pendingCheck = Completer<ConnectionObservation>();
            connectionClient.pendingPath = pendingCheck.future;
            await tester.tap(
              find.byWidgetPredicate(
                (widget) =>
                    widget is VaultButton && widget.label == 'Check again',
              ),
            );
            await tester.pump();
            expect(
              find.byWidgetPredicate(
                (widget) =>
                    widget is VaultButton &&
                    widget.label == 'Checking…' &&
                    widget.onPressed == null,
              ),
              findsOneWidget,
            );
          }
          if (scene == 'home' || scene == 'hidden-home') {
            expect(find.text('Close now').hitTestable(), findsNothing);
            expect(
              find.byType(PassphraseWalletBadge).hitTestable(),
              scene == 'hidden-home' ? findsOneWidget : findsNothing,
            );
          }
          await expectIndependentControls(
            tester,
            screen: '$scene/${brightness.name}',
          );
        } finally {
          pendingCheck?.complete(observation);
          if (phraseOutcome != null && !phraseOutcome.isCompleted) {
            await tester.tap(vaultControl(VaultSemanticIds.phraseClose));
            await tester.pumpAndSettle();
            expect(rig.phrase.cancellations, [rig.phrase.launches.single]);
            expect(rig.app.stage, AppStage.shell);
          }
          await tester.pumpAndSettle();
        }
        expect(tester.takeException(), isNull);
      });
    }
    for (final verdict in ['owned_external', 'unknown']) {
      testWidgets('address result $verdict controls in ${brightness.name}', (
        tester,
      ) async {
        configureCaptureViewport(tester, (
          name: '375-${brightness.name}',
          size: const Size(375, 812),
          textScale: 1,
          brightness: brightness,
        ), safeArea: true);

        final service = RecordingAddressService()
          ..onVerify = (id, handle) async => addressResult(
            id,
            handle,
            name: verdict == 'owned_external' ? 'rotated_external' : 'unknown',
          );
        final controller = AddressController(
          service,
          camera: RequestCamera(),
          waitForHiddenFrame: Future<void>.value,
        );
        addTearDown(() async {
          await tester.pumpWidget(const SizedBox.shrink());
          await controller.close();
          controller.dispose();
          await service.privacy.close();
        });
        await controller.start();
        final id = controller.operationId!, handle = controller.scanHandle!;
        controller.acceptCameraResult(id, handle, {
          'ok': true,
          'handle': handle,
          'status': 'addressAccepted',
        });
        await tester.pumpWidget(
          MaterialApp(
            theme: buildAppTheme(brightness),
            home: AddressScreen(
              controller: controller,
              walletName: 'Public fixture',
              onExit: controller.close,
            ),
          ),
        );
        await tester.pumpAndSettle();
        await expectIndependentControls(
          tester,
          screen: 'address-result/$verdict/${brightness.name}',
        );
      });
    }
  }
}
